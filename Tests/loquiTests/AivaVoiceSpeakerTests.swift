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
        test.sample = { line }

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
