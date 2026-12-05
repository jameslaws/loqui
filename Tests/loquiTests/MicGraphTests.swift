import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import loqui

/// The 2026-12-05 freeze: a dictation's mic engine was rebuilt twice as a
/// Bluetooth headset changed mode, then ending the dictation hung Loqui for
/// good. The engines here are stand-ins that behave like AVAudioEngine where
/// it matters: stopping one waits for its own queue, and its configuration
/// changes are posted from that queue.
@MainActor
@Suite(.serialized)
struct MicGraphTests {
    @Test("FREEZE-01: Change, rebuild, rebuild, end: ending a dictation never makes the main thread wait")
    func endNeverWaitsOnTheEngine() async throws {
        let seen = Seen()
        let center = NotificationCenter()
        let made = Made()
        let graph = MicGraph<FakeEngine>(
            center: center,
            build: { made.add(FakeEngine(seen: seen, center: center)) },
            stop: { $0.stop() })

        try graph.start(rebuilding: true)
        #expect(made.count == 1)

        // Aiva's voice engine changing is not the mic's business.
        center.post(name: .AVAudioEngineConfigurationChange, object: FakeEngine(seen: Seen(), center: center))

        // The headset's microphone opens: the mic engine is built again, twice.
        made.engine(0)?.changeConfiguration()
        await until("the first rebuild") { made.count == 2 }
        made.engine(1)?.changeConfiguration()
        await until("the second rebuild") { made.count == 3 }

        // The dictation ends just as the headset changes back: the engine's
        // queue is busy telling Loqui about it.
        made.engine(2)?.changeConfiguration()
        graph.end()

        await until("every mic engine stopped and let go") {
            seen.stopped.withLock { $0.count } == 3 && made.allReleased
        }
        #expect(!seen.waitedForever.withLock { $0 }, "the main thread waited on an engine's queue")
        #expect(seen.stopped.withLock { $0 } == [false, false, false], "an engine was stopped on the main thread")
        #expect(!seen.releasedOnMain.withLock { $0 }, "an engine was let go on the main thread")
        #expect(made.count == 3, "the other engine's change, or the one after the end, rebuilt the mic")
    }

    @Test("FREEZE-02: Ending waits for the mic's last buffer before the words are finished, but never for ever")
    func finishWaitsForTheLastBuffer() async throws {
        let seen = Seen()
        let center = NotificationCenter()
        let lastBuffer = Mutex(false)
        // The tap is still handing over its last buffer as the dictation ends:
        // the engine's stop returns only once it has.
        let graph = MicGraph<FakeEngine>(
            center: center,
            build: { FakeEngine(seen: seen, center: center) },
            stop: { engine in
                engine.stop()
                Thread.sleep(forTimeInterval: 0.05)
                lastBuffer.withLock { $0 = true }
            })
        try graph.start(rebuilding: true)
        await graph.finish()
        #expect(lastBuffer.withLock { $0 }, "the words were finished before the last buffer arrived")
        #expect(seen.stopped.withLock { $0 } == [false])

        // A stop that never comes back holds up the ending only briefly.
        let letGo = DispatchSemaphore(value: 0)
        let stuck = MicGraph<FakeEngine>(
            center: center,
            build: { FakeEngine(seen: Seen(), center: center) },
            stop: { _ in letGo.wait() })
        try stuck.start(rebuilding: false)
        let began = ContinuousClock.now
        await stuck.finish(within: .milliseconds(100))
        #expect(ContinuousClock.now - began < .seconds(2))
        letGo.signal()
    }
}

/// What the stand-in engines saw, from whatever thread they were on.
private final class Seen: Sendable {
    /// For each stop: whether it ran on the main thread.
    let stopped = Mutex<[Bool]>([])
    let releasedOnMain = Mutex(false)
    let waitedForever = Mutex(false)
}

/// Stands in for AVAudioEngine.
private final class FakeEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "fake audio engine")
    private let seen: Seen
    private let center: NotificationCenter

    init(seen: Seen, center: NotificationCenter) {
        self.seen = seen
        self.center = center
    }

    /// Like AVAudioEngine's stop, waits for the engine's own queue. Waiting
    /// for ever would hang the test run, so it gives up after 2 seconds and
    /// says so.
    func stop() {
        seen.stopped.withLock { $0.append(Thread.isMainThread) }
        let reached = DispatchSemaphore(value: 0)
        queue.async { reached.signal() }
        if reached.wait(timeout: .now() + 2) == .timedOut {
            seen.waitedForever.withLock { $0 = true }
        }
    }

    /// The hardware changed: the engine says so from its own queue. Returns
    /// once the queue has started saying it.
    func changeConfiguration() {
        let begun = DispatchSemaphore(value: 0)
        queue.async { [center] in
            begun.signal()
            center.post(name: .AVAudioEngineConfigurationChange, object: self)
        }
        begun.wait()
    }

    deinit {
        if Thread.isMainThread { seen.releasedOnMain.withLock { $0 = true } }
    }
}

/// The engines the graph built, held weakly so the test never keeps one alive.
@MainActor
private final class Made {
    private var engines: [() -> FakeEngine?] = []

    func add(_ engine: FakeEngine) -> FakeEngine {
        engines.append { [weak engine] in engine }
        return engine
    }

    var count: Int { engines.count }
    func engine(_ index: Int) -> FakeEngine? { engines[index]() }
    var allReleased: Bool { engines.allSatisfy { $0() == nil } }
}

/// Waits for `condition`, giving up after 5 seconds.
@MainActor
private func until(_ what: String, _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("gave up waiting for \(what)")
            return
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
}
