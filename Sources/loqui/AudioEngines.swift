import AVFoundation
import Foundation
import Synchronization

/// Stopping, letting go of and listening to audio engines without the main
/// thread ever waiting on one.
///
/// Stopping or releasing an AVAudioEngine waits for the engine's own queue,
/// and that queue waits for whoever is told of the engine's configuration
/// changes. On 2026-12-05 a dictation ended just as a Bluetooth headset
/// switched out of its microphone mode: the engine's queue was waiting for
/// the main thread to hear about the change, while the main thread was
/// releasing the engine and waiting for that queue. Loqui froze for good.
/// So engines are stopped and released on a queue of their own, and changes
/// are heard on the engine's queue and passed to the main thread without
/// making it wait.
enum AudioEngines {
    private static let retiring = DispatchQueue(label: "loqui.audio-engine-retire")

    /// Stops `engine` and lets it go on the retiring queue, leaving `engine`
    /// nil, then calls `stopped` there. The caller's reference moves into the
    /// hand-off, so the last one is always released there, never on the
    /// caller's thread.
    static func retire<Engine: AnyObject>(_ engine: inout Engine?, _ stop: @escaping @Sendable (Engine) -> Void,
                                          stopped: (@Sendable () -> Void)? = nil) {
        let handOff = HandOff<Engine>()
        swap(&handOff.engine, &engine)
        retiring.async {
            if let engine = handOff.engine { stop(engine) }
            handOff.engine = nil
            stopped?()
        }
    }

    /// Calls `changed` on the main actor after each configuration change of
    /// `engine` (only that engine). The engine's queue never waits for it.
    static func onChange(of engine: AnyObject, in center: NotificationCenter = .default,
                         _ changed: @escaping @MainActor () -> Void) -> NSObjectProtocol {
        center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in
            Task { @MainActor in changed() }
        }
    }

    private final class HandOff<Engine: AnyObject>: @unchecked Sendable {
        var engine: Engine?
    }
}

/// The microphone side of one dictation: an engine with Loqui's tap on it,
/// built again when its audio hardware changes underneath it (a headset's
/// microphone opening, AirPods connecting, a sample-rate change), and let go
/// without the main thread waiting on it.
///
/// AVAudioEngine stops itself when the hardware is reconfigured. Nothing
/// throws and nothing logs: the tap just stops delivering, so the dictation
/// looks live while capturing silence. Building the engine again keeps the
/// dictation going. Only this engine's own changes count; another engine's
/// (Aiva's voice starting or stopping) leaves the dictation alone.
@MainActor
final class MicGraph<Engine: AnyObject> {
    private let build: () throws -> Engine
    private let stop: @Sendable (Engine) -> Void
    private let center: NotificationCenter
    private var engine: Engine?
    private var watching: NSObjectProtocol?
    /// Bumps with every engine, so a change heard from an earlier one is ignored.
    private var generation = 0

    /// `build` makes a running engine with the tap on; `stop` stops it and
    /// takes the tap off, on the retiring queue.
    init(center: NotificationCenter = .default,
         build: @escaping () throws -> Engine, stop: @escaping @Sendable (Engine) -> Void) {
        self.center = center
        self.build = build
        self.stop = stop
    }

    /// Builds the first engine. With `rebuilding`, builds it again whenever
    /// its configuration changes, until `end()`.
    func start(rebuilding: Bool) throws {
        let first = try build()
        use(first, watch: rebuilding)
    }

    /// Lets go of the engine. Returns at once: the engine stops and is
    /// released off the main thread, and no rebuild follows.
    func end() {
        generation += 1
        unwatch()
        AudioEngines.retire(&engine, stop)
    }

    /// Lets go of the engine like `end()`, then waits, without holding up
    /// the main thread, until it has stopped and its tap has handed over its
    /// last buffer, so the end of what was said isn't lost. Gives up waiting
    /// after `limit`: a stop that never finishes must not hold up the
    /// dictation's ending either.
    func finish(within limit: Duration = .seconds(1)) async {
        generation += 1
        unwatch()
        let stopped = Signal()
        AudioEngines.retire(&engine, stop, stopped: { stopped.fire() })
        await stopped.wait(upTo: limit)
    }

    private func use(_ new: Engine, watch: Bool) {
        generation += 1
        engine = new
        guard watch else { return }
        let mine = generation
        watching = AudioEngines.onChange(of: new, in: center) { [weak self] in
            guard let self, self.generation == mine else { return }
            self.rebuild()
        }
    }

    private func rebuild() {
        voiceKeyLog("audio configuration changed mid-dictation — rebuilding the input tap")
        unwatch()
        AudioEngines.retire(&engine, stop)
        do {
            use(try build(), watch: true)
            voiceKeyLog("input tap rebuilt — dictation continues")
        } catch {
            generation += 1
            voiceKeyLog("input tap rebuild FAILED: \(error.localizedDescription) — audio is dead for the rest of this dictation")
        }
    }

    private func unwatch() {
        if let watching { center.removeObserver(watching) }
        watching = nil
    }
}

/// Fires once; waiting for it ends when it fires or the time runs out.
private final class Signal: Sendable {
    private let state = Mutex<(fired: Bool, waiter: CheckedContinuation<Void, Never>?)>((false, nil))

    func fire() {
        let waiter = state.withLock { state in
            defer { state = (true, nil) }
            return state.waiter
        }
        waiter?.resume()
    }

    func wait(upTo limit: Duration) async {
        let timer = Task { [self] in
            try? await Task.sleep(for: limit)
            fire()
        }
        await withCheckedContinuation { waiter in
            let fired = state.withLock { state in
                if !state.fired { state.waiter = waiter }
                return state.fired
            }
            if fired { waiter.resume() }
        }
        timer.cancel()
    }
}
