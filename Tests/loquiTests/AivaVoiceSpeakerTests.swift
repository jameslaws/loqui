import AppKit
import CoreAudio
import Foundation
import Testing
@testable import loqui

/// Her voice on her own speaker at her own volume: which speaker, what
/// happens when it's missing, her volume, that it's kept, and Test voice.
/// Nothing here touches the real outputs or the Mac's volume.
@MainActor
struct AivaVoiceSpeakerTests {
    // A MacBook Pro's outputs, as Core Audio lists them, with the Mac playing on a HomePod.
    let speakers = AivaOutputDevice(id: 10, uid: "BuiltInSpeakerDevice", name: "MacBook Pro Speakers",
                                    transport: kAudioDeviceTransportTypeBuiltIn, dataSource: 0x6973_706B)   // 'ispk'
    let headphones = AivaOutputDevice(id: 11, uid: "BuiltInHeadphoneOutputDevice", name: "External Headphones",
                                      transport: kAudioDeviceTransportTypeBuiltIn, dataSource: nil)
    let homePod = AivaOutputDevice(id: 12, uid: "AirPlay-HomePod", name: "Kitchen HomePod",
                                   transport: kAudioDeviceTransportTypeAirPlay, dataSource: nil)
    let duck = AivaOutputDevice(id: 13, uid: "5A1F-duck", name: "Loqui Aiva duck",
                                transport: kAudioDeviceTransportTypeAggregate, dataSource: nil)

    @Test("SPEAKER-01: She speaks on the chosen speaker; when it's missing, wherever the Mac's sound goes")
    func choiceAndFallback() {
        let all = [homePod, headphones, speakers, duck]
        // The default: the MacBook's speakers, though the Mac plays on the HomePod.
        #expect(AivaVoiceSetting().place == .macSpeakers)
        #expect(AivaVoiceRoute.pick(.macSpeakers, from: all) == AivaVoiceRoute(device: speakers, fellBack: nil))
        #expect(AivaVoiceRoute.pick(.device(uid: homePod.uid, name: homePod.name), from: all).device == homePod)
        #expect(AivaVoiceRoute.pick(.sameAsMac, from: all) == AivaVoiceRoute(device: nil, fellBack: nil))

        // Lid closed: no built-in speakers (the headphone jack isn't them). She
        // follows the Mac's output, and the log says why.
        let closed = AivaVoiceRoute.pick(.macSpeakers, from: [homePod, headphones])
        #expect(closed.device == nil)
        #expect(closed.fellBack == "the Mac's speakers aren't available")
        // An older Mac whose one built-in output is on the headphone jack.
        let jack = AivaOutputDevice(id: 20, uid: "AppleHDAEngineOutput:1B,0,1,1:0", name: "Built-in Output",
                                    transport: kAudioDeviceTransportTypeBuiltIn, dataSource: AivaOutputDevice.headphones)
        #expect(AivaVoiceRoute.pick(.macSpeakers, from: [jack]).device == nil)
        // The chosen speaker unplugged.
        let unplugged = AivaVoiceRoute.pick(.device(uid: homePod.uid, name: homePod.name), from: [speakers])
        #expect(unplugged.device == nil && unplugged.fellBack == "Kitchen HomePod isn't connected")

        // Settings offers the other outputs, never Loqui's own.
        #expect(AivaVoiceRoute.others(all) == [homePod, headphones])
        // A device is the same choice whatever it's called now.
        #expect(AivaVoicePlace.device(uid: homePod.uid, name: "Renamed") == .device(uid: homePod.uid, name: homePod.name))
    }

    @Test("SPEAKER-02: Her volume scales her sound in her own chain; the Mac's volume is left alone")
    func volumeInHerChain() throws {
        let rate = 24_000
        let tone = (0..<rate / 2).map { pcm16(Float(0.05 * sin(Double($0) * 2 * .pi * 300 / Double(rate)))) }
        let sound = try #require(AivaVoiceSound(audio: wav(tone, rate: rate), format: "wav"))
        let before = AivaSystem.outputVolume()

        let full = try renderThroughEngine(sound, rate: 48_000, gain: 1)
        let setting = AivaVoiceSetting(place: .macSpeakers, volume: 0.4)
        let quieter = try renderThroughEngine(sound, rate: 48_000, gain: setting.gain)
        let ratio = loudness(quieter[0]) / loudness(full[0])
        #expect(abs(ratio - 0.4) < 0.01, "ratio \(ratio)")

        let after = AivaSystem.outputVolume()
        #expect(before.muted == after.muted && before.volume == after.volume)
        // Out-of-range values can't make her louder than her chain allows.
        #expect(AivaVoiceSetting(volume: 1.5).gain == 1 && AivaVoiceSetting(volume: -1).gain == 0)
        #expect(AivaVoiceSetting().volume == 0.7)
    }

    @Test("SPEAKER-03: Speaker and Volume are kept between launches")
    func settingPersists() throws {
        let name = "loqui.tests.voice.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        // Nothing saved: the Mac's speakers at 70%.
        #expect(AivaSettings.voiceChoices(defaults) == AivaVoiceSetting(place: .macSpeakers, volume: 0.7))

        let chosen = AivaVoiceSetting(place: .device(uid: homePod.uid, name: homePod.name), volume: 0.35)
        AivaSettings.save(chosen, to: defaults)
        let read = AivaSettings.voiceChoices(defaults)
        #expect(read == chosen)
        // The name comes back too, to show it while it isn't connected.
        guard case .device(_, let kept) = read.place else { Issue.record("not a device"); return }
        #expect(kept == "Kitchen HomePod")

        AivaSettings.save(AivaVoiceSetting(place: .sameAsMac, volume: 1), to: defaults)
        #expect(AivaSettings.voiceChoices(defaults) == AivaVoiceSetting(place: .sameAsMac, volume: 1))

        // Something unreadable falls back to the defaults, never to silence.
        defaults.set(Data("nonsense".utf8), forKey: AivaSettings.voicePlaceKey)
        defaults.set(7.0, forKey: AivaSettings.voiceVolumeKey)
        #expect(AivaSettings.voiceChoices(defaults) == AivaVoiceSetting())
    }

    @Test("SPEAKER-04: Test voice plays once on the chosen speaker at the chosen volume, then lets go")
    func testVoiceUsesTheChoice() async throws {
        let output = FakeVoiceOutput()
        let test = AivaVoiceTest()
        test.output = output
        let line = AivaVoiceSound(rate: 24_000, channels: [[Float](repeating: 0.1, count: 2_400)])
        test.request = { nil }
        test.lastSentence = { line }

        let chosen = AivaVoiceSetting(place: .device(uid: homePod.uid, name: homePod.name), volume: 0.5)
        test.play(chosen)
        #expect(test.playing)
        test.play(AivaVoiceSetting())               // pressed again while playing: ignored
        await test.starting?.value
        #expect(output.setting == chosen)
        #expect(output.played.count == 1 && output.holds == [0])
        output.finish()
        #expect(!test.playing && output.closes == 1 && test.problem == nil)

        // A speaker that won't play says so, and the button comes back.
        output.refuses = true
        test.play(AivaVoiceSetting())
        await test.starting?.value
        #expect(output.setting == AivaVoiceSetting())
        #expect(!test.playing && test.problem == "Couldn't play on that speaker.")
    }

    @Test("SPEAKER-06: A speaker that isn't the Mac's output is unmuted and set for her, then put back; the Mac's output is never touched")
    func speakerLevelHeldAndRestored() {
        let level = AivaSpeakerLevel()
        var writes: [(AudioObjectID, AivaSpeakerLevel.Hardware)] = []
        let was = AivaSpeakerLevel.Hardware(muted: 1, volumes: [0: 0.12])
        level.defaultOutput = { homePod.id }                    // the Mac plays on the HomePod
        level.read = { _ in was }
        level.write = { writes.append(($0, $1)) }

        // The MacBook speakers, left muted and low: unmuted at the fixed level while she speaks.
        level.hold(speakers.id)
        #expect(writes.count == 1 && writes[0].0 == speakers.id)
        #expect(writes[0].1 == AivaSpeakerLevel.Hardware(muted: 0, volumes: [0: AivaSpeakerLevel.level]))
        // She lets go: exactly as they were, once.
        level.release()
        level.release()
        #expect(writes.count == 2 && writes[1].0 == speakers.id && writes[1].1 == was)

        // Loqui quits while she speaks: put back too.
        level.hold(speakers.id)
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(writes.count == 4 && writes[3].1 == was)

        // Moving to another speaker puts the first back before setting the next.
        level.hold(speakers.id)
        level.hold(headphones.id)
        #expect(writes.suffix(3).map(\.0) == [speakers.id, speakers.id, headphones.id])
        #expect(writes[writes.count - 2].1 == was)
        level.release()

        // The Mac's own output, or no chosen speaker: never touched.
        let before = writes.count
        level.hold(homePod.id)
        level.hold(nil)
        level.release()
        #expect(writes.count == before)
    }

    @Test("SPEAKER-07: Turning Talk to Aiva off silences Test voice, playing or about to")
    func testVoiceStops() async {
        let output = FakeVoiceOutput()
        let test = AivaVoiceTest()
        test.output = output
        test.request = { nil }
        test.lastSentence = { AivaVoiceSound(rate: 24_000, channels: [[Float](repeating: 0.1, count: 2_400)]) }

        // Still making the sample: it never plays.
        test.play(AivaVoiceSetting())
        test.stop()
        await test.starting?.value
        #expect(output.played.isEmpty && !test.playing)

        // Playing: silenced and let go at once.
        test.play(AivaVoiceSetting())
        await test.starting?.value
        #expect(output.played.count == 1 && test.playing)
        let closes = output.closes
        test.stop()
        #expect(!test.playing && output.closes == closes + 1 && output.ended == nil)
    }

    @Test("SPEAKER-08: Her light allows for a slow speaker's whole delay, AirPlay's two seconds too")
    func slowSpeakerLatencyKept() {
        #expect(AivaSystem.latency(frames: 96_000, rate: 48_000) == 2)
        #expect(AivaSystem.latency(frames: 480, rate: 48_000) == 0.01)
        #expect(AivaSystem.latency(frames: 48_000 * 60, rate: 48_000) == 5)
        #expect(AivaSystem.latency(frames: 480, rate: 0) == 0)
    }

    @Test("SPEAKER-05: Her speaker and volume reach her voice")
    func speakerPassesTheSetting() {
        let output = FakeVoiceOutput()
        let speaker = AivaSpeaker()
        speaker.output = output
        let chosen = AivaVoiceSetting(place: .sameAsMac, volume: 0.9)
        speaker.use(chosen)
        #expect(output.setting == chosen)
    }
}

extension AivaDuckTests {
    @Test("DUCK-04: The duck taps the Mac's output, where the music is, and never Loqui's own sound")
    func duckTapsTheMusicNotHer() {
        let me = AudioObjectID(4_242)
        let tap = AivaDucker.othersTap(on: "AirPlay-HomePod", sparing: me)
        #expect(tap.deviceUID == "AirPlay-HomePod")
        #expect(tap.isExclusive)                       // everyone except…
        #expect(tap.processes == [me])                 // …Loqui, so her voice is never muted
        #expect(tap.muteBehavior == .mutedWhenTapped)
    }
}

private func loudness(_ samples: [Float]) -> Double {
    (samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(samples.count)).squareRoot()
}

extension AivaVoiceSpeakerTests {
    /// On a Mac whose own speakers aren't what the Mac is playing through (a
    /// MacBook on AirPlay), play a second of silence on them at volume 0, as
    /// Test voice and her replies do. Elsewhere, CI included, there's nothing to check.
    @Test("SPEAKER-09: On a speaker the Mac isn't using, she plays straight through without starting over")
    func noStartingOverOnAnotherSpeaker() async throws {
        // Only the Mac's own speakers: the case this guards. A build machine's
        // virtual outputs may not play at all, which says nothing about her.
        guard let other = AivaSystem.outputDevices().first(where: {
            $0.isMacSpeakers && $0.id != AivaSystem.defaultOutputDevice()
        }) else { return }
        let engine = AivaVoiceEngine()
        engine.use(AivaVoiceSetting(place: .device(uid: other.uid, name: other.name), volume: 0))
        let silence = AivaVoiceSound(rate: 22_050, channels: [[Float](repeating: 0, count: 22_050)])
        let ended: Bool = await withCheckedContinuation { done in
            if !engine.play(silence, after: 0, ended: { done.resume(returning: $0) }) { done.resume(returning: false) }
        }
        #expect(ended)
        // Before the fix the engine's own "changed" note set off a new start,
        // which set off another, all through the sentence. A real change (rare,
        // like the speaker waking from cold) may start over once.
        #expect(engine.restarts <= 1, "started over \(engine.restarts) times on \(other.name)")
        engine.close()
    }
}

extension AivaVoiceSpeakerTests {
    @Test("SPEAKER-10: Test voice is her own voice from Aiva, else her last sentence, never a Mac voice")
    func testVoiceIsHers() async throws {
        let rate = 24_000
        let hers = wav((0..<rate / 2).map { pcm16(Float(0.2 * sin(Double($0) * 2 * .pi * 210 / Double(rate)))) }, rate: rate)
        let server = try #require(URL(string: "http://aiva.test:5060"))
        let key = AivaDeviceKey(software: .init())
        let net = FakeNetwork(answer: .success((hers, 200)))

        let output = FakeVoiceOutput()
        let test = AivaVoiceTest()
        test.output = output
        test.request = { AivaVoiceTest.sampleRequest(server: server, key: key) }
        test.fetch = { try net.fetch($0) }
        let last = AivaVoiceSound(rate: 24_000, channels: [[Float](repeating: 0.05, count: 1_200)])
        test.lastSentence = { last }

        // Her sample from the server, asked for with this Mac's signature, through her chain.
        test.play(AivaVoiceSetting())
        await test.starting?.value
        let asked = net.asked
        #expect(asked.count == 1)
        #expect(asked.first?.httpMethod == "GET" && asked.first?.url?.path == "/api/assistant/voice-sample")
        #expect(asked.first?.value(forHTTPHeaderField: "Authorization")?.hasPrefix("AivaSig ") == true)
        let made = try #require(AivaVoiceSound(audio: hers, format: "wav"))
        #expect(output.played.last?.channels == made.channels)
        output.finish()

        // The server refuses, or can't be reached: her last sentence instead.
        net.answer = .success((Data(), 503))
        test.play(AivaVoiceSetting())
        await test.starting?.value
        #expect(output.played.last?.channels == last.channels)
        output.finish()
        net.answer = .failure(URLError(.cannotConnectToHost))
        test.play(AivaVoiceSetting())
        await test.starting?.value
        #expect(output.played.last?.channels == last.channels)
        output.finish()

        // A sample that trickles in and never finishes: given up at the limit, her last sentence instead.
        let before = output.played.count
        test.limit = .milliseconds(50)
        test.fetch = { _ in try await Task.sleep(for: .seconds(3_600)); throw URLError(.timedOut) }
        test.play(AivaVoiceSetting())
        await test.starting?.value
        #expect(output.played.count == before + 1 && output.played.last?.channels == last.channels)
        output.finish()

        // Neither: nothing plays, and it says why.
        test.lastSentence = { nil }
        let none = output.played.count
        test.play(AivaVoiceSetting())
        await test.starting?.value
        #expect(output.played.count == none && !test.playing)
        #expect(test.problem?.hasPrefix("Couldn’t get her voice from Aiva") == true)
    }

    @Test("SPEAKER-11: Her last sentence is kept, as heard, for Test voice")
    func lastSentenceKept() async throws {
        let output = FakeVoiceOutput()
        let speaker = AivaSpeaker()
        speaker.output = output
        #expect(speaker.lastSound == nil)
        let audio = wav((0..<4_800).map { pcm16(Float(0.3 * sin(Double($0) * 0.1))) }, rate: 24_000)
        speaker.enqueue(AivaSpeech(id: "a", index: 0, last: true, text: "Hi.", format: "wav", audio: audio))
        await speaker.starting?.value
        #expect(speaker.lastSound?.channels == output.played.first?.channels)
        speaker.interrupt()
    }
}

/// Her server, as Test voice sees it: records what's asked and answers as told.
private final class FakeNetwork: @unchecked Sendable {
    private let lock = NSLock()
    private var _asked: [URLRequest] = []
    private var _answer: Result<(Data, Int), Error>
    init(answer: Result<(Data, Int), Error>) { _answer = answer }

    var asked: [URLRequest] { lock.withLock { _asked } }
    var answer: Result<(Data, Int), Error> {
        get { lock.withLock { _answer } }
        set { lock.withLock { _answer = newValue } }
    }

    func fetch(_ request: URLRequest) throws -> (Data, URLResponse) {
        let answer = lock.withLock { _asked.append(request); return _answer }
        let (data, status) = try answer.get()
        return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                      headerFields: ["Content-Type": "audio/wav"])!)
    }
}
