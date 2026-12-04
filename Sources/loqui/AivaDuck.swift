import CoreAudio
import Darwin
import Foundation
import Synchronization

// MARK: - The rest of the Mac goes quieter while she speaks

/// How the rest of the Mac's sound is turned down under her voice: 15 dB
/// down over a quarter second as she starts, back up over half a second
/// once she has finished. The fade is even in decibels, so it sounds smooth.
struct AivaDuckMix {
    /// How far everything else goes down while she speaks, in decibels.
    static let depth = -15.0
    static let fadeDown: TimeInterval = 0.25
    static let fadeUp: TimeInterval = 0.5

    private let down: Double, up: Double
    /// Where the fade is now, in decibels (0 is untouched).
    private(set) var level = 0.0

    init(rate: Double) {
        down = -Self.depth / (Self.fadeDown * rate)
        up = -Self.depth / (Self.fadeUp * rate)
    }

    /// Back to full and staying there.
    var settled: Bool { level == 0 }

    /// The gain for the next sample, moving toward ducked or toward full.
    mutating func next(ducked: Bool) -> Float {
        level = ducked ? max(Self.depth, level - down) : min(0, level + up)
        return level == 0 ? 1 : Float(pow(10, level / 20))
    }

    /// Copies `frames` frames of the other apps' sound to every output
    /// buffer, turned down. The tap's buffer comes in on its own: the
    /// aggregate's other inputs (a headset's microphone) are never played.
    /// Buffers are interleaved floats; no tap buffer is silence. Runs on the
    /// audio thread, so it allocates nothing.
    mutating func render(tap: AudioBuffer?, into output: UnsafeMutableAudioBufferListPointer,
                         frames: Int, ducked: Bool) {
        var from: UnsafeMutablePointer<Float>?, fromWidth = 0, fromFrames = 0
        if let tap, tap.mNumberChannels > 0 {
            from = tap.mData?.assumingMemoryBound(to: Float.self)
            fromWidth = Int(tap.mNumberChannels)
            fromFrames = Int(tap.mDataByteSize) / 4 / fromWidth
        }
        for frame in 0..<frames {
            let gain = next(ducked: ducked)
            for b in 0..<output.count {
                let out = output[b]
                guard let target = out.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let width = Int(out.mNumberChannels)
                guard width > 0, (frame + 1) * width * 4 <= Int(out.mDataByteSize) else { continue }
                for channel in 0..<width {
                    let sample = frame < fromFrames ? from.map { $0[frame * fromWidth + min(channel, fromWidth - 1)] } ?? 0 : 0
                    target[frame * width + channel] = sample * gain
                }
            }
        }
    }

    /// Which of the aggregate's input buffers is the tap's: Core Audio puts
    /// the speakers' own inputs (a headset's microphone) first, then the tap,
    /// one stream. Nil unless both counts are known and add up exactly; then
    /// nothing is ducked, so a microphone can never stand in for the music.
    static func tapBuffer(aggregateInputStreams: Int?, deviceInputStreams: Int?) -> Int? {
        guard let aggregateInputStreams, let deviceInputStreams,
              aggregateInputStreams == deviceInputStreams + 1 else { return nil }
        return deviceInputStreams
    }
}

/// Turns the rest of the Mac down while she speaks, and back up after.
@MainActor
protocol AivaDucking: AnyObject {
    /// She is about to speak: everything else fades down.
    func duck()
    /// She has finished: everything else fades back up, then is left alone.
    func release()
}

/// Ducks the other apps with a Core Audio process tap: while she speaks,
/// every app's sound bound for the speakers, except Loqui's own, is muted at
/// its source and played back here, turned down. Once she has finished and
/// the fade is back to full, the tap goes and apps play straight through
/// again. Nothing runs while she's silent.
///
/// It needs the System Audio Recording permission. Without it, nothing is
/// tapped and the other apps play as they are.
@MainActor
final class AivaDucker: AivaDucking {
    private var tap: AudioObjectID = 0
    private var aggregate: AudioObjectID = 0
    private var proc: AudioDeviceIOProcID?
    private var renderer: Renderer?
    private var letGo: Task<Void, Never>?
    private var deviceWatch: AudioObjectPropertyListenerBlock?
    private var wanted = false

    func duck() {
        wanted = true
        letGo?.cancel(); letGo = nil
        if let renderer { renderer.ducked.store(true, ordering: .relaxed); return }
        guard AivaAudioCapture.status == .allowed else { return }
        start()
    }

    func release() {
        wanted = false
        guard let renderer, letGo == nil else { return }
        renderer.ducked.store(false, ordering: .relaxed)
        letGo = Task { [weak self] in
            try? await Task.sleep(for: .seconds(AivaDuckMix.fadeUp + 0.15))
            guard let self, !Task.isCancelled, !self.wanted else { return }
            self.letGo = nil
            self.stop()
        }
    }

    private func start() {
        guard let output = AivaSystem.defaultOutputDevice(), let outputUID = AivaSystem.uid(of: output),
              let me = AivaSystem.processObject(pid: getpid()) else { return }
        let description = Self.othersTap(on: outputUID, sparing: me)
        var tapID: AudioObjectID = 0
        guard AudioHardwareCreateProcessTap(description, &tapID) == noErr else {
            voiceKeyLog("Aiva duck: couldn't tap the other apps")
            return
        }
        tap = tapID
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Loqui Aiva duck",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        var device: AudioObjectID = 0
        guard AudioHardwareCreateAggregateDevice(composition as CFDictionary, &device) == noErr else {
            voiceKeyLog("Aiva duck: couldn't set up the playback")
            stop()
            return
        }
        aggregate = device
        guard let tapBuffer = AivaDuckMix.tapBuffer(aggregateInputStreams: AivaSystem.inputStreamCount(of: device),
                                                    deviceInputStreams: AivaSystem.inputStreamCount(of: output)) else {
            voiceKeyLog("Aiva duck: couldn't find the tap among the inputs; not ducking")
            stop()
            return
        }
        let renderer = Renderer(rate: AivaSystem.sampleRate(of: device) ?? 48_000, tapBuffer: tapBuffer)
        renderer.ducked.store(true, ordering: .relaxed)
        var procID: AudioDeviceIOProcID?
        let made = AudioDeviceCreateIOProcIDWithBlock(&procID, device, nil) { _, input, _, output, _ in
            renderer.render(input, output)
        }
        guard made == noErr, let procID else { stop(); return }
        proc = procID
        self.renderer = renderer
        guard AudioDeviceStart(device, procID) == noErr else {
            voiceKeyLog("Aiva duck: couldn't start")
            stop()
            return
        }
        watchOutputDevice()
        voiceKeyLog("Aiva duck: others down while she speaks")
    }

    /// What's tapped: every app's sound on the Mac's own output, where the
    /// music is (the HomePod, say), muted there and played back turned down.
    /// Loqui's own sound is never in it, so her voice is never muted, on
    /// whichever speaker she uses.
    static func othersTap(on outputUID: String, sparing me: AudioObjectID) -> CATapDescription {
        let description = CATapDescription(__excludingProcesses: [NSNumber(value: me)], andDeviceUID: outputUID, withStream: 0)
        description.muteBehavior = .mutedWhenTapped
        description.isPrivate = true
        description.name = "Loqui: others under Aiva"
        return description
    }

    private func stop() {
        letGo?.cancel(); letGo = nil
        unwatchOutputDevice()
        if let proc {
            AudioDeviceStop(aggregate, proc)
            AudioDeviceDestroyIOProcID(aggregate, proc)
        }
        proc = nil
        if aggregate != 0 { AudioHardwareDestroyAggregateDevice(aggregate) }
        aggregate = 0
        if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
        tap = 0
        renderer = nil
    }

    /// The speakers changed (headphones in, AirPods on): the tap was for the
    /// old ones. Let the other apps through at once, and duck again on the
    /// new speakers if she is still speaking.
    private func watchOutputDevice() {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.renderer != nil else { return }
                let again = self.wanted
                self.stop()
                if again, AivaAudioCapture.status == .allowed { self.start() }
            }
        }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                  mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block) == noErr {
            deviceWatch = block
        }
    }

    private func unwatchOutputDevice() {
        guard let block = deviceWatch else { return }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                  mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
        deviceWatch = nil
    }

    /// Runs on the audio thread: the other apps' sound in, turned down, out.
    private final class Renderer: @unchecked Sendable {
        let ducked = Atomic<Bool>(false)
        private var mix: AivaDuckMix
        private let tapBuffer: Int

        init(rate: Double, tapBuffer: Int) {
            mix = AivaDuckMix(rate: rate)
            self.tapBuffer = tapBuffer
        }

        func render(_ input: UnsafePointer<AudioBufferList>, _ output: UnsafeMutablePointer<AudioBufferList>) {
            let out = UnsafeMutableAudioBufferListPointer(output)
            guard let first = out.first, first.mNumberChannels > 0 else { return }
            let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / Int(first.mNumberChannels)
            let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            let tap = tapBuffer < inputs.count ? inputs[tapBuffer] : nil
            mix.render(tap: tap, into: out, frames: frames, ducked: ducked.load(ordering: .relaxed))
        }
    }
}

// MARK: - The System Audio Recording permission

/// Whether Loqui may tap the other apps' sound. macOS has no public call to
/// check or ask for this, so it uses TCC's own, as other tapping apps do; if
/// that ever goes away, it reads as not allowed and nothing is ducked.
enum AivaAudioCapture {
    enum Status: Equatable { case allowed, refused, notAsked }

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @convention(block) @escaping (Bool) -> Void) -> Void
    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    static var status: Status {
        guard let tcc, let symbol = dlsym(tcc, "TCCAccessPreflight") else { return .refused }
        switch unsafeBitCast(symbol, to: Preflight.self)(service, nil) {
        case 0: return .allowed
        case 1: return .refused
        default: return .notAsked
        }
    }

    /// Shows the system's one-time question, if it hasn't been answered.
    @MainActor
    static func askIfNeeded() {
        guard status == .notAsked, let tcc, let symbol = dlsym(tcc, "TCCAccessRequest") else { return }
        unsafeBitCast(symbol, to: Request.self)(service, nil) { allowed in
            voiceKeyLog("Aiva duck: System Audio Recording \(allowed ? "allowed" : "refused")")
        }
    }
}

// MARK: - Core Audio lookups

extension AivaSystem {
    static func defaultOutputDevice() -> AudioObjectID? {
        read(AudioObjectID(kAudioObjectSystemObject), address(kAudioHardwarePropertyDefaultOutputDevice), AudioObjectID(0))
            .flatMap { $0 == 0 ? nil : $0 }
    }

    static func uid(of device: AudioObjectID) -> String? {
        var addr = address(kAudioDevicePropertyDeviceUID)
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &uid) == noErr, let uid else { return nil }
        return uid.takeRetainedValue() as String
    }

    /// How many input streams a device has (a headset's microphone is one);
    /// nil when Core Audio can't say.
    static func inputStreamCount(of device: AudioObjectID) -> Int? {
        var addr = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr else { return nil }
        return Int(size) / MemoryLayout<AudioStreamID>.size
    }

    static func sampleRate(of device: AudioObjectID) -> Double? {
        read(device, address(kAudioDevicePropertyNominalSampleRate), Float64(0)).flatMap { $0 > 0 ? $0 : nil }
    }

    /// Core Audio's object for a running process, once it has used audio.
    static func processObject(pid: pid_t) -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = pid
        var object = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                         UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object) == noErr,
              object != 0 else { return nil }
        return object
    }
}
