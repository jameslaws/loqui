import AVFoundation
import Foundation
import Synchronization

/// Settings → Aiva → Test voice: one short line through her own chain (made
/// louder, then her volume) on her chosen speaker, so you hear where and how
/// loud she'll be. It uses its own engine, so it never gets in the way of a
/// reply, and turns nothing else down.
@MainActor
final class AivaVoiceTest: ObservableObject {
    static let shared = AivaVoiceTest()

    @Published private(set) var playing = false
    @Published private(set) var problem: String?

    var output: AivaVoiceOutput = AivaVoiceEngine()
    /// The line to play: a Mac voice, as loud as her chain makes her.
    var sample: () async -> AivaVoiceSound? = { await AivaVoiceTest.spoken() }
    /// The sample being made and started, for tests to wait on.
    private(set) var starting: Task<Void, Never>?
    /// Bumps on every play and stop, so a sample made for a stopped test stands down.
    private var turn = 0

    func play(_ setting: AivaVoiceSetting) {
        guard !playing else { return }
        playing = true
        problem = nil
        turn += 1
        let mine = turn
        starting = Task { [weak self] in
            guard let self else { return }
            let sound = await self.sample()
            guard self.turn == mine, !Task.isCancelled else { return }
            guard let sound else { return self.finish("Couldn't make a sample to play.") }
            self.output.use(setting)
            let started = self.output.play(sound, after: 0) { [weak self] ok in
                guard let self, self.turn == mine else { return }
                self.finish(ok ? nil : "The sample stopped part way.")
            }
            if !started { self.finish("Couldn't play on that speaker.") }
        }
    }

    /// Talk to Aiva was turned off: silence the test now, or before it starts.
    func stop() {
        turn += 1
        starting?.cancel()
        guard playing else { return }
        output.close()
        playing = false
    }

    private func finish(_ problem: String?) {
        output.close()
        playing = false
        self.problem = problem
        if let problem { voiceKeyLog("Aiva: test voice: \(problem)") }
    }

    /// A short line spoken by the Mac's own voice, made louder by her chain.
    static func spoken(_ line: String = "Hi. This is how I'll sound when I answer you.") async -> AivaVoiceSound? {
        let synthesizer = AVSpeechSynthesizer()
        let collected = Collected()
        let decoded: AivaAudioDecoder.Decoded? = await withCheckedContinuation { done in
            collected.whenDone = { done.resume(returning: $0) }
            synthesizer.write(AVSpeechUtterance(string: line)) { buffer in collected.take(buffer) }
            // Never wait forever on the system's voice.
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { collected.end() }
        }
        withExtendedLifetime(synthesizer) {}
        guard let decoded, let first = decoded.channels.first, !first.isEmpty else { return nil }
        return AivaVoiceSound(rate: decoded.rate, channels: AivaVoiceChain.louder(decoded.channels, rate: decoded.rate))
    }

    /// Gathers the system voice's buffers as they come, on whatever thread.
    private final class Collected: @unchecked Sendable {
        private struct State {
            var rate = 0.0
            var channels: [[Float]] = []
            var done = false
        }
        private let state = Mutex(State())
        var whenDone: (AivaAudioDecoder.Decoded?) -> Void = { _ in }

        func take(_ buffer: AVAudioBuffer) {
            guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else { return end() }
            let count = Int(pcm.frameLength), width = Int(pcm.format.channelCount)
            var channels: [[Float]] = []
            if let floats = pcm.floatChannelData {
                channels = (0..<width).map { Array(UnsafeBufferPointer(start: floats[$0], count: count)) }
            } else if let ints = pcm.int16ChannelData {
                channels = (0..<width).map { c in (0..<count).map { Float(ints[c][$0]) / 32_768 } }
            }
            guard !channels.isEmpty else { return }
            state.withLock { state in
                guard !state.done else { return }
                state.rate = pcm.format.sampleRate
                if state.channels.isEmpty { state.channels = channels } else {
                    for c in state.channels.indices where c < channels.count { state.channels[c] += channels[c] }
                }
            }
        }

        func end() {
            let result: AivaAudioDecoder.Decoded?? = state.withLock { state in
                guard !state.done else { return .none }
                state.done = true
                return .some(state.rate > 0 ? AivaAudioDecoder.Decoded(rate: state.rate, channels: state.channels) : nil)
            }
            if case .some(let decoded) = result { whenDone(decoded) }
        }
    }
}
