import AVFoundation
import Foundation

/// Where her sentences sound: her chosen speaker, or a stand-in in tests.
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
    /// Her speaker and volume from Settings. The volume applies at once; a
    /// new speaker from what you hear next.
    func use(_ setting: AivaVoiceSetting)
}

/// Her voice through AVAudioEngine, on her chosen speaker at her own volume.
/// The engine's own output is pointed at that speaker, so the Mac's sound
/// output, its volume and whatever else is playing are left alone. When the
/// speaker isn't there she plays wherever the Mac's sound goes, and says so
/// in the log.
///
/// The engine runs only while she speaks: it starts with her first sentence
/// and `close()` shuts it down. When the output changes mid-sentence
/// (headphones in, her speaker unplugged), it starts again on the right
/// output and carries on from what you last heard.
@MainActor
final class AivaVoiceEngine: AivaVoiceOutput {
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var format: AVAudioFormat?
    private var changes: NSObjectProtocol?
    private var setting = AivaVoiceSetting()
    /// The outputs there are now; Core Audio's, or a list in tests.
    var outputs: () -> [AivaOutputDevice] = AivaSystem.outputDevices
    /// Where she plays while the engine runs.
    private(set) var route: AivaVoiceRoute?
    private var stopWatchingDevice: (() -> Void)?
    /// Her speaker's own mute and volume, while it isn't the Mac's output.
    let level = AivaSpeakerLevel()
    /// How long sound takes from the player to the speaker in use.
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

    func use(_ new: AivaVoiceSetting) {
        let moved = new.place != setting.place
        setting = new
        engine?.mainMixerNode.outputVolume = new.gain
        if moved, engine != nil { restart("her speaker changed") }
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
        let picked = AivaVoiceRoute.pick(setting.place, from: outputs())
        if let why = picked.fellBack { voiceKeyLog("Aiva: \(why); speaking where the Mac's sound goes") }
        // On her speaker; if it won't start there, where the Mac's sound goes.
        guard let (route, engine, player) = start(picked, format: wanted)
                ?? (picked.device == nil ? nil : start(AivaVoiceRoute(device: nil, fellBack: "it wouldn't start"), format: wanted))
        else { return nil }
        self.engine = engine
        self.player = player
        self.route = route
        format = wanted
        level.hold(route.device?.id)
        delay = AivaSystem.outputLatency(of: route.device?.id)
        changes = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self, weak engine] _ in
            MainActor.assumeIsolated { self?.configurationChanged(engine) }
        }
        if let device = route.device {
            stopWatchingDevice = AivaSystem.watchGone(device.id) { [weak self] in
                self?.restart("\(device.name) went away while she spoke")
            }
        }
        return player
    }

    /// An engine on this route, running, or nil if it wouldn't start.
    private func start(_ route: AivaVoiceRoute, format: AVAudioFormat)
        -> (AivaVoiceRoute, AVAudioEngine, AVAudioPlayerNode)? {
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        if let device = route.device, !Self.send(engine, to: device.id) {
            voiceKeyLog("Aiva: couldn't use \(device.name)")
            return nil
        }
        Self.connect(player, in: engine, format: format, gain: setting.gain)
        do { try engine.start() } catch {
            voiceKeyLog("Aiva: couldn't start her voice on \(route.device?.name ?? "the Mac's output"): \(error.localizedDescription)")
            return nil
        }
        return (route, engine, player)
    }

    /// Points the engine's output at one device, before anything is connected
    /// to it. The Mac's own output setting doesn't change.
    private static func send(_ engine: AVAudioEngine, to device: AudioObjectID) -> Bool {
        guard let unit = engine.outputNode.audioUnit else { return false }
        var id = device
        return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                    &id, UInt32(MemoryLayout<AudioObjectID>.size)) == noErr
    }

    /// Her chain after the louder stage: the player into the engine's mixer,
    /// which sets her own volume and converts to whatever the speaker takes.
    /// The same graph plays live and renders offline.
    static func connect(_ player: AVAudioPlayerNode, in engine: AVAudioEngine, format: AVAudioFormat, gain: Float) {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = gain
    }

    /// The output changed (or her speaker did) and the engine stopped. Start
    /// again on the right output, from what you last heard; drop the sentence
    /// if that fails.
    /// The engine says its output changed. Pointed at a speaker the Mac isn't
    /// playing through (the MacBook's, with the Mac on AirPlay), it says so
    /// once just after it starts and plays on; starting over then would set
    /// it off again, chopping her into pieces. Only an engine that really
    /// stopped (headphones in, a different output) starts over.
    private func configurationChanged(_ changed: AVAudioEngine?) {
        guard let changed, changed === engine, !changed.isRunning else { return }
        restart("output changed while she spoke")
    }

    /// Times she started over mid-sentence on another output, since launch.
    private(set) var restarts = 0

    private func restart(_ why: String) {
        guard let current = playing else { tearDown(); return }
        restarts += 1
        voiceKeyLog("Aiva: \(why); carrying on")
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
        stopWatchingDevice?()
        stopWatchingDevice = nil
        route = nil
        level.release()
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
