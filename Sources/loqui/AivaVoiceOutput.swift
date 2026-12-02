import AVFoundation
import Foundation

/// Where her sentences sound: the Mac's speakers, or a stand-in in tests.
@MainActor
protocol AivaVoiceOutput: AnyObject {
    /// Plays the sound after `hold` seconds; false when it can't start.
    /// `ended` runs once: true after the last of it reaches the speakers,
    /// false if playing it broke off. Never after `stop()` or `close()`.
    func play(_ sound: AivaVoiceSound, after hold: TimeInterval,
              ended: @escaping @MainActor (Bool) -> Void) -> Bool
    /// How far into the sound playing now you hear at this moment, in seconds
    /// (the speakers lag the player); nil when nothing is playing.
    var heard: TimeInterval? { get }
    /// Silences the sound playing now.
    func stop()
    /// She has stopped talking: lets go of the audio hardware.
    func close()
}

/// Her voice through AVAudioEngine. The engine runs only while she speaks:
/// it starts with her first sentence and `close()` shuts it down. When the
/// output changes mid-sentence (headphones in, AirPods on), it starts again
/// on the new output and carries on from what you last heard.
@MainActor
final class AivaVoiceEngine: AivaVoiceOutput {
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var format: AVAudioFormat?
    private var changes: NSObjectProtocol?
    /// How long sound takes from the player to the speakers in use.
    private var delay: TimeInterval = 0

    private struct Playing {
        let sound: AivaVoiceSound
        let ended: @MainActor (Bool) -> Void
        /// Where in the sound this run started, in seconds, and when (host time).
        var from: TimeInterval
        var startsAt: UInt64
    }
    private var playing: Playing?
    /// Bumps whenever playing stops or starts over, so a late "played" from
    /// an earlier run is ignored.
    private var run = 0

    func play(_ sound: AivaVoiceSound, after hold: TimeInterval,
              ended: @escaping @MainActor (Bool) -> Void) -> Bool {
        stop()
        guard sound.frames > 0 else { return false }
        playing = Playing(sound: sound, ended: ended, from: 0, startsAt: 0)
        guard schedule(from: 0, after: hold) else { playing = nil; return false }
        return true
    }

    var heard: TimeInterval? {
        guard let playing, let player, player.isPlaying,
              let now = player.lastRenderTime, now.isSampleTimeValid,
              let time = player.playerTime(forNodeTime: now) else { return nil }
        return playing.from + Double(time.sampleTime) / time.sampleRate - delay
    }

    func stop() {
        run += 1
        playing = nil
        player?.stop()
    }

    func close() {
        stop()
        tearDown()
    }

    /// Plays the current sound from `from` seconds in, starting the engine if
    /// it isn't running for this sound's format.
    private func schedule(from: TimeInterval, after hold: TimeInterval) -> Bool {
        guard var current = playing, let player = ready(for: current.sound) else { return false }
        let first = min(current.sound.frames, max(0, Int(from * current.sound.rate)))
        guard let buffer = Self.buffer(current.sound, from: first) else { return false }
        run += 1
        let mine = run
        player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.run == mine, let done = self.playing else { return }
                self.playing = nil
                done.ended(true)
            }
        }
        let start = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: max(0, hold))
        player.play(at: hold > 0 ? AVAudioTime(hostTime: start) : nil)
        current.from = Double(first) / current.sound.rate
        current.startsAt = start
        playing = current
        return true
    }

    /// The player, connected for this sound's format and running.
    private func ready(for sound: AivaVoiceSound) -> AVAudioPlayerNode? {
        guard let wanted = AVAudioFormat(standardFormatWithSampleRate: sound.rate,
                                         channels: AVAudioChannelCount(sound.channels.count))
        else { return nil }
        if let engine, let player, format == wanted, engine.isRunning { return player }
        tearDown()
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        Self.connect(player, in: engine, format: wanted)
        do { try engine.start() } catch {
            voiceKeyLog("Aiva: couldn't start her voice: \(error.localizedDescription)")
            return nil
        }
        self.engine = engine
        self.player = player
        format = wanted
        delay = AivaSystem.outputLatency()
        changes = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.outputChanged() }
        }
        return player
    }

    /// Her chain after the louder stage: the player into the engine's mixer,
    /// which converts to whatever the speakers take. The same graph plays live
    /// and renders offline.
    static func connect(_ player: AVAudioPlayerNode, in engine: AVAudioEngine, format: AVAudioFormat) {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    /// The output device changed and the engine stopped. Start again on the
    /// new one, from what you last heard; drop the sentence if that fails.
    private func outputChanged() {
        guard let current = playing else { tearDown(); return }
        voiceKeyLog("Aiva: output changed while she spoke; carrying on")
        let rendered = AVAudioTime.seconds(forHostTime: mach_absolute_time() &- min(current.startsAt, mach_absolute_time()))
        let resume = max(0, current.from + rendered - delay)
        run += 1
        player?.stop()
        tearDown()
        if !schedule(from: resume, after: 0) {
            playing = nil
            current.ended(false)
        }
    }

    private func tearDown() {
        if let changes { NotificationCenter.default.removeObserver(changes) }
        changes = nil
        engine?.stop()
        engine = nil
        player = nil
        format = nil
    }

    /// The sound from frame `first` on, as the player takes it.
    static func buffer(_ sound: AivaVoiceSound, from first: Int = 0) -> AVAudioPCMBuffer? {
        let count = sound.frames - first
        guard count > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: sound.rate,
                                         channels: AVAudioChannelCount(sound.channels.count)),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let data = buffer.floatChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(count)
        for (c, channel) in sound.channels.enumerated() {
            channel.withUnsafeBufferPointer { samples in
                data[c].update(from: samples.baseAddress! + first, count: count)
            }
        }
        return buffer
    }
}
