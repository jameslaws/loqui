import AppKit
import Foundation
import Testing
@testable import loqui

/// Part B of the plan "Aiva's name, said right, and a living light on your
/// MacBook": the light Loqui draws while she listens, thinks and speaks. The
/// rules are driven with the events Loqui really gets, on a pinned clock; the
/// drawing is checked by the colours it puts on screen.
@MainActor
struct AivaLightTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func at(_ seconds: Double) -> Date { t0 + seconds }

    /// Runs the mix for `seconds` at 60 frames a second and returns the last moment.
    private func run(_ mix: inout AivaLightMix, _ phase: AivaLightPhase, seconds: Double,
                     mic: Double = 0, voice: Double = 0) -> AivaLightMoment {
        var moment = AivaLightMoment()
        for _ in 0..<Int(seconds * 60) { moment = mix.step(1.0 / 60, phase: phase, mic: mic, voice: voice) }
        return moment
    }

    @Test("ORB-01: Holding F1 shows her listening")
    func listening() {
        var light = AivaLightMachine()
        light.handle(.listening, at: t0)
        #expect(light.phase == .listening)
        #expect(light.deadline == nil)      // stays while the key is held

        // It arrives within a fifth of a second and moves with your voice.
        var quiet = AivaLightMix(), loud = AivaLightMix()
        let early = run(&quiet, .listening, seconds: 0.2)
        #expect(early.p > 0.1)
        let calm = run(&quiet, .listening, seconds: 1, mic: 0)
        let talking = run(&loud, .listening, seconds: 1.2, mic: 0.9)
        #expect(calm.listen == 1 && calm.mic < 0.01)
        #expect(talking.mic > 0.8)

        // The dictation key never starts the light: only the Aiva key's route does.
        #expect(VoiceRoute.forKeyDown(keyCode: 96, flags: .maskSecondaryFn,
                                      dictation: HotShortcut(keyCode: 96, modifiers: 0),
                                      aiva: .aivaDefault, aivaOn: true) == .paste)
    }

    @Test("ORB-02: Thinking, then speaking, then gone")
    func thinkingSpeakingGone() {
        var light = AivaLightMachine()
        light.handle(.listening, at: t0)
        light.handle(.sent, at: at(3))
        #expect(light.phase == .thinking)
        light.handle(.answering(channel: "f1", replyTo: 990), at: at(3.2))
        #expect(light.phase == .thinking)
        #expect(light.sentenceStarting(at: at(5)) == 0)       // her answer to F1 plays at once
        #expect(light.phase == .speaking)
        light.handle(.quiet, at: at(9))
        light.tick(at(9.9))
        #expect(light.phase == .speaking)                   // still there just after her last word
        light.tick(at(10))
        #expect(light.phase == .gone)                       // about a second later it goes
        light.handle(.idle(replyTo: 990), at: at(10.2))     // the turn's end after it changes nothing
        #expect(light.phase == .gone)

        // Her next answer named while this one still plays: once it ends, she
        // thinks for that one, and an earlier turn's late end doesn't stop it.
        var overlap = AivaLightMachine()
        overlap.handle(.answering(channel: "f1", replyTo: 1), at: t0)
        _ = overlap.sentenceStarting(at: at(1))
        overlap.handle(.answering(channel: "f1", replyTo: 2), at: at(2))
        _ = overlap.sentenceStarting(first: false, at: at(3))
        #expect(overlap.awaiting == 2)
        overlap.handle(.quiet, at: at(4))
        overlap.handle(.idle(replyTo: 1), at: at(4.1))
        overlap.tick(at(6))
        #expect(overlap.phase == .thinking)
        #expect(overlap.sentenceStarting(at: at(7)) == 0)   // its first word isn't held back
        #expect(overlap.phase == .speaking && overlap.awaiting == nil)

        // Named during the second after her last word: it thinks instead of going.
        var fading = AivaLightMachine()
        _ = fading.sentenceStarting(at: t0)
        fading.handle(.quiet, at: at(2))
        fading.handle(.answering(channel: "f1", replyTo: 3), at: at(2.5))
        fading.tick(at(3))
        #expect(fading.phase == .thinking)

        // And on screen it scatters away to nothing.
        var mix = AivaLightMix()
        _ = run(&mix, .speaking, seconds: 2, voice: 0.7)
        let gone = run(&mix, .gone, seconds: 1)
        #expect(gone.p == 0 && mix.done)
    }

    @Test("ORB-03: She speaks up on her own")
    func unprompted() {
        var light = AivaLightMachine()
        #expect(light.sentenceStarting(at: t0) == 0.4)      // the light fades in, her first word 0.4 s later
        #expect(light.phase == .speaking)
        #expect(light.sentenceStarting(first: false, at: at(3)) == 0)   // the rest follow without a pause
        light.handle(.quiet, at: at(6))
        light.tick(at(7))
        #expect(light.phase == .gone)
    }

    @Test("ORB-04: It never takes a click or the keyboard")
    func neverTakesClicks() {
        let window = AivaLightWindow { _ in nil }
        let panel = window.panel
        #expect(panel.ignoresMouseEvents)
        #expect(!panel.canBecomeKey && !panel.canBecomeMain)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(!panel.hidesOnDeactivate)
    }

    @Test("ORB-05: Stopping her mid-sentence")
    func stoppingHer() {
        var light = AivaLightMachine()
        _ = light.sentenceStarting(at: t0)
        // Pressing F1 silences her (her reply ends) and starts listening; in either order it listens.
        light.handle(.quiet, at: at(2))
        light.handle(.listening, at: at(2))
        light.tick(at(10))
        #expect(light.phase == .listening)

        var other = AivaLightMachine()
        _ = other.sentenceStarting(at: t0)
        other.handle(.listening, at: at(2))
        other.handle(.quiet, at: at(2))
        other.tick(at(10))
        #expect(other.phase == .listening)
    }

    @Test("ORB-06: Nothing stays stuck on screen")
    func nothingStuck() {
        // The server says the turn ended (her answer failed): it goes.
        var failed = AivaLightMachine()
        failed.handle(.listening, at: t0)
        failed.handle(.sent, at: at(1))
        failed.handle(.answering(channel: "f1", replyTo: 991), at: at(1.1))
        failed.handle(.idle(replyTo: 990), at: at(1.2))     // an earlier reply's late end doesn't count
        #expect(failed.phase == .thinking)
        failed.handle(.idle(replyTo: 991), at: at(4))
        failed.tick(at(5.9))
        #expect(failed.phase == .thinking)                  // a short safety net for late speech
        failed.tick(at(6))
        #expect(failed.phase == .gone)

        // Speech that does come in that window still plays with the light.
        var late = AivaLightMachine()
        late.handle(.listening, at: t0)
        late.handle(.sent, at: at(1))
        late.handle(.answering(channel: "f1", replyTo: 993), at: at(1.1))
        late.handle(.idle(replyTo: 993), at: at(3))
        _ = late.sentenceStarting(at: at(4))
        late.tick(at(6))
        #expect(late.phase == .speaking)

        // The Mini can't be reached: Loqui's note shows and the light goes.
        var unreachable = AivaLightMachine()
        unreachable.handle(.listening, at: t0)
        unreachable.handle(.sent, at: at(1))
        unreachable.handle(.notSent, at: at(5))
        #expect(unreachable.phase == .gone)

        // No word from the server at all (an older server sends no turn): 90 seconds.
        var silent = AivaLightMachine()
        silent.handle(.listening, at: t0)
        silent.handle(.sent, at: at(1))
        silent.tick(at(90.9))
        #expect(silent.phase == .thinking)
        silent.tick(at(91))
        #expect(silent.phase == .gone)

        // The link drops while she thinks: no answer can come.
        var dropped = AivaLightMachine()
        dropped.handle(.listening, at: t0)
        dropped.handle(.sent, at: at(1))
        dropped.handle(.linkLost, at: at(2))
        #expect(dropped.phase == .gone)

        // A typed message in the app doesn't bring the light up.
        var typed = AivaLightMachine()
        typed.handle(.answering(channel: "app", replyTo: 992), at: t0)
        #expect(typed.phase == .gone)
    }

    @Test("ORB-07: Light and dark follow the Mac")
    func lightAndDark() {
        let listening = AivaLightMoment(p: 1, listen: 1, think: 0, speak: 0)
        let thinking = AivaLightMoment(p: 1, listen: 0, think: 1, speak: 0)
        let speaking = AivaLightMoment(p: 1, listen: 0, think: 0, speak: 1)
        // The plan's colours, each state's first.
        #expect(AivaFireflies.colour(listening, dark: true, 0) == AivaRGB(0xff2f7d))
        #expect(AivaFireflies.colour(thinking, dark: true, 0) == AivaRGB(0x8466ff))
        #expect(AivaFireflies.colour(speaking, dark: true, 0) == AivaRGB(0x16d6a2))
        #expect(AivaFireflies.colour(listening, dark: false, 0) == AivaRGB(0xe91e63))
        #expect(AivaFireflies.colour(thinking, dark: false, 0) == AivaRGB(0x6544ff))
        #expect(AivaFireflies.colour(speaking, dark: false, 0) == AivaRGB(0x0aa97e))

        // What's drawn reads as each state's colour in both looks: pink, violet-blue, green.
        for dark in [true, false] {
            let pink = Drawn(listening, dark: dark), violet = Drawn(thinking, dark: dark), green = Drawn(speaking, dark: dark)
            #expect(pink.r > pink.g && pink.r > pink.b, "listening, dark: \(dark)")
            #expect(violet.b > violet.r && violet.b > violet.g, "thinking, dark: \(dark)")
            #expect(green.g > green.r, "speaking, dark: \(dark)")
            #expect(pink.alpha > 0)
        }
    }

    @Test("ORB-08: Set up in Loqui's Settings")
    func settings() throws {
        let defaults = try #require(UserDefaults(suiteName: "loqui-light-\(UUID().uuidString)"))
        // On, above the Dock, until changed; the choices are still set next time.
        #expect(AivaSettings.lightChoices(defaults) == (true, .aboveDock))
        defaults.set(false, forKey: AivaSettings.showLightKey)
        defaults.set(AivaLightPlace.underMenuBar.rawValue, forKey: AivaSettings.lightPlaceKey)
        #expect(AivaSettings.lightChoices(defaults) == (false, .underMenuBar))

        // Preview plays one run through: listening, thinking, speaking, gone.
        let listening = AivaLightPreview.moment(at: 2), thinking = AivaLightPreview.moment(at: 5)
        let speaking = AivaLightPreview.moment(at: 9), after = AivaLightPreview.moment(at: AivaLightPreview.length)
        #expect(listening.p == 1 && listening.listen == 1)
        #expect(thinking.think == 1)
        #expect(speaking.speak == 1 && speaking.p == 1)
        #expect(after.p == 0)
        #expect(AivaLightPreview.moment(at: 0).p == 0)
    }

    @Test("ORB-09: Reduce Motion holds it still, with only a gentle swell")
    func reduceMotion() {
        let calm = AivaLightMoment(p: 1, listen: 1, mic: 0)
        let loud = AivaLightMoment(p: 1, listen: 1, mic: 0.9)
        let a = Drawn(AivaLightFrame(moment: calm, t: 1, spin: 0.3, still: true), dark: true)
        let b = Drawn(AivaLightFrame(moment: loud, t: 7, spin: 4, still: true), dark: true)
        #expect(a.pixels == b.pixels)                       // no movement or pulsing, whatever the time or voice
        let moving = Drawn(AivaLightFrame(moment: calm, t: 7, spin: 4, still: false), dark: true)
        #expect(moving.pixels != a.pixels)                  // (without it, it moves)
        let speaking = Drawn(AivaLightFrame(moment: AivaLightMoment(p: 1, listen: 0, speak: 1), t: 7, spin: 4, still: true), dark: true)
        #expect(speaking.g > speaking.r && a.r > a.g)       // the colour changes

        // The slow level swells it a little, never more than an eighth.
        let swollen = Drawn(AivaLightFrame(moment: AivaLightMoment(p: 1, listen: 1, calm: 1), t: 1, spin: 0.3, still: true), dark: true)
        #expect(swollen.spread > a.spread * 1.04 && swollen.spread < a.spread * 1.13)
        // That level moves slowly: a burst of talk barely starts it.
        var mix = AivaLightMix()
        let burst = run(&mix, .listening, seconds: 0.2, mic: 1)
        #expect(burst.mic > 0.9 && burst.calm < 0.35)
    }

    @Test("ORB-10: Visible in recordings and shares")
    func showsInRecordings() {
        // James wants people to see he's using her: the window is shared like any other.
        #expect(AivaLightWindow { _ in nil }.panel.sharingType != NSWindow.SharingType.none)
    }

    @Test("ORB-11: Light on the battery")
    func drawsOnlyWhileShown() {
        // Once it has scattered away it reports done, and the window stops drawing.
        var mix = AivaLightMix()
        _ = run(&mix, .thinking, seconds: 1)
        #expect(!mix.done)
        _ = run(&mix, .gone, seconds: 0.95)
        #expect(mix.done)
        let window = AivaLightWindow { _ in nil }
        window.show(at: .aboveDock)
        #expect(window.isShowing)
        window.hide()
        #expect(!window.isShowing && !window.panel.isVisible)
    }

    @Test("SOUND-01: It swells with a voice at once and settles slowly")
    func followsTheSound() {
        // Your voice: quiet, a word, then quiet again, at 60 frames a second.
        var mix = AivaLightMix()
        let silent = run(&mix, .listening, seconds: 1, mic: 0)
        let attack = run(&mix, .listening, seconds: 0.05, mic: 0.9)
        #expect(attack.mic > 0.75)                          // a syllable pushes it within 50 ms (it took 0.12 s before)
        let word = run(&mix, .listening, seconds: 0.07, mic: 0.9)
        #expect(silent.mic < 0.01)
        #expect(word.mic > 0.85)
        let justAfter = run(&mix, .listening, seconds: 0.15, mic: 0)
        #expect(justAfter.mic > 0.5)                        // settles slowly, so it breathes between words
        let settled = run(&mix, .listening, seconds: 2, mic: 0)
        #expect(settled.mic < 0.02)

        // A level that jitters frame to frame comes out steady.
        var jitter = AivaLightMix()
        var seen: [Double] = []
        for i in 0..<120 { seen.append(jitter.step(1.0 / 60, phase: .listening, mic: i % 2 == 0 ? 0.4 : 0.8, voice: 0).mic) }
        let late = seen.suffix(30)
        #expect(late.max()! - late.min()! < 0.15)

        // Her voice pulses with each syllable: up within a few frames, mostly down between them.
        var speaking = AivaLightMix()
        _ = run(&speaking, .speaking, seconds: 1)
        let syllable = run(&speaking, .speaking, seconds: 0.1, voice: 1)
        let gap = run(&speaking, .speaking, seconds: 0.12, voice: 0)
        #expect(syllable.voice > 0.9 && gap.voice < 0.5)

        // Silence looks quieter than talking: smaller and dimmer.
        let quiet = Drawn(AivaLightMoment(p: 1, listen: 1, mic: 0), dark: true)
        let loud = Drawn(AivaLightMoment(p: 1, listen: 1, mic: 0.9), dark: true)
        #expect(loud.spread > quiet.spread * 1.15)
        #expect(loud.alpha > quiet.alpha * 1.3)
    }

    @Test("SOUND-02: Two and a half times the size, fully on screen")
    func bigger() {
        #expect(AivaFireflies.side == 650 && AivaFireflies.radius == 85)   // the plan's 260 and 34, times 2.5
        // A MacBook screen with its Dock and menu bar, and a very short one.
        let laptop = NSRect(x: 0, y: 70, width: 1512, height: 982 - 70 - 33)
        let short = NSRect(x: 0, y: 0, width: 800, height: 400)
        for visible in [laptop, short] {
            for place in AivaLightPlace.allCases {
                let f = place.frame(side: AivaFireflies.side, reach: AivaFireflies.reach, visible: visible)
                #expect(f.width == 650 && f.midX == visible.midX)
                #expect(f.midY - AivaFireflies.reach >= visible.minY && f.midY + AivaFireflies.reach <= visible.maxY,
                        "\(place) on \(visible)")
            }
        }
        // Drawn at its loudest, speaking or listening, it stays within that reach.
        let loudest = Drawn(AivaLightMoment(p: 1, listen: 0, speak: 1, voice: 1), dark: true)
        #expect(loudest.spread < Double(AivaFireflies.reach))
        let loudestListening = Drawn(AivaLightMoment(p: 1, listen: 1, mic: 1), dark: true)
        #expect(loudestListening.spread < Double(AivaFireflies.reach))
    }

    @Test("SOUND-03: Hidden, it takes no levels")
    func noLevelsWhileHidden() {
        let light = AivaLight()
        #expect(light.phase == .gone)
        #expect(!light.hearing)                 // so the mic's loudness isn't even measured
        light.micLoudness(-20, seconds: 0.02)
        #expect(light.mic == 0)
    }

    /// A mic heard in 1024-sample buffers at 48 kHz: the room, at `room`
    /// decibels with its small flutter, and from `talkFrom` seconds on you
    /// talking, your loud syllables at `voice` decibels, about four a second,
    /// in phrases with short pauses. The same inputs always give the same sound.
    private func heard(seconds: Double, room: Double, voice: Double, talkFrom: Double = .infinity) -> [Double] {
        let buffer = 1024.0 / 48_000
        return (0..<Int(seconds / buffer)).map { i in
            let t = Double(i) * buffer
            let noise = room + 3 * (AivaNoise.value(t * 40) - 0.5)
            guard t >= talkFrom else { return noise }
            let phrase = (t - talkFrom).truncatingRemainder(dividingBy: 2.5) < 2 ? 1.0 : 0
            let syllable = max(0, sin(t * .pi * 2 * 4.2))
            let shape = phrase * syllable * (0.75 + 0.25 * AivaNoise.value(t * 3))
            guard shape > 0.02 else { return noise }
            // In decibels: from the room up to your loud syllables.
            return max(noise, voice + 20 * log10(shape))
        }
    }

    /// What the light shows for that mic, buffer by buffer: its swell from 0 to 1.
    private func swells(_ db: [Double]) -> [Double] {
        var gain = AivaMicGain(), mix = AivaLightMix()
        let buffer = 1024.0 / 48_000
        return db.map { mix.step(buffer, phase: .listening, mic: gain.level(db: $0, seconds: buffer), voice: 0).mic }
    }

    @Test("LISTEN-01: The same speech swells it alike at a quiet mic and a loud one")
    func autoGain() {
        // The same room and the same voice, heard 24 dB quieter by one mic.
        let loud = swells(heard(seconds: 8, room: -58, voice: -18, talkFrom: 3))
        let quiet = swells(heard(seconds: 8, room: -82, voice: -42, talkFrom: 3))
        let talking = 4 * 47 ..< loud.count      // once a second of talk has set the range
        for i in talking { #expect(abs(loud[i] - quiet[i]) < 0.05, "buffer \(i)") }
        // His voice uses the whole range: syllables push it near full, and it
        // breathes back between them.
        for swell in [loud, quiet] {
            let seen = Array(swell[talking])
            #expect(seen.max()! > 0.85)
            #expect(seen.min()! < 0.3)
        }
    }

    @Test("LISTEN-02: Room noise alone stays low, before and after he talks")
    func roomStaysLow() {
        // Ten seconds of a noisy room, at a sensitive mic and a dull one.
        for room in [-40.0, -75.0] {
            let swell = swells(heard(seconds: 10, room: room, voice: room + 35))
            #expect(swell.max()! < 0.1, "room at \(room) dB")
        }
        // A mic's silent or near-silent first buffers don't make the room look loud.
        for first in [-100.0, -89] {
            let start = swells(Array(repeating: first, count: 10) + heard(seconds: 5, room: -60, voice: -25))
            #expect(start.max()! < 0.1, "first buffers at \(first) dB")
        }
        let blip = swells([-89] + heard(seconds: 5, room: -60, voice: -25))
        #expect(blip.max()! < 0.1)
        // Nor does a moment's dropout in a pause between his words, once his last word has settled.
        let words = heard(seconds: 3, room: -60, voice: -25, talkFrom: 0.5)
        let dropout = swells(words + Array(repeating: -85, count: 5) + heard(seconds: 3, room: -60, voice: -25))
        #expect(dropout.suffix(2 * 46).max()! < 0.1)
        // He talks for three seconds, then is quiet for eight: the light
        // settles and stays low, however long the quiet.
        let then = swells(heard(seconds: 4, room: -60, voice: -25, talkFrom: 1) + heard(seconds: 8, room: -60, voice: -25))
        let quietAfter = then.suffix(7 * 47)
        #expect(quietAfter.max()! < 0.1)
        // And quiet looks clearly smaller and dimmer than his talking.
        let still = Drawn(AivaLightMoment(p: 1, listen: 1, mic: 0.08), dark: true)
        let talking = Drawn(AivaLightMoment(p: 1, listen: 1, mic: 0.85), dark: true)
        #expect(talking.spread > still.spread * 1.3)
        #expect(talking.alpha > still.alpha * 1.3)
    }

    @Test("SOUND-04: Her pulse follows the sound as it plays, at any loudness")
    func herVoiceLevels() throws {
        // Half a second each of silence, a loud tone and one 20 dB quieter,
        // as the server's quieter voice today and 16 dB louder after its change.
        func sentence(gain: Double) -> Data {
            let rate = 16_000
            let parts: [Double] = [0, 0.5, 0.05].map { $0 * gain }
            var samples: [Int16] = []
            for amp in parts {
                for i in 0..<rate / 2 {
                    let phase = Double(i) * 2 * Double.pi * 220 / Double(rate)
                    samples.append(Int16(amp * 32_767 * sin(phase)))
                }
            }
            return wav(samples, rate: rate)
        }
        func levels(_ audio: Data) throws -> AivaVoiceLevels {
            let decoded = try #require(AivaAudioDecoder.decode(audio, format: "wav"))
            return AivaVoiceLevels(rate: decoded.rate, channels: decoded.channels)
        }
        let quietServer = try levels(sentence(gain: 0.158))   // -16 dB
        let loudServer = try levels(sentence(gain: 1))
        #expect(quietServer.levels.count == 75)            // one every 20 ms
        for (a, b) in zip(quietServer.levels, loudServer.levels) { #expect(abs(a - b) < 0.02) }

        // Silent, then loud, then quieter, at the moment each is playing; nothing before or after.
        let levels = loudServer
        #expect(levels.level(at: 0.25) == 0)
        #expect(levels.level(at: 0.75) > 0.95)
        let softer = levels.level(at: 1.25)
        #expect(softer > 0.1 && softer < 0.3)
        #expect(levels.level(at: -0.1) == 0 && levels.level(at: 2) == 0)
        #expect(AivaAudioDecoder.decode(Data([1, 2, 3]), format: "aac") == nil)
    }

    @Test("SOUND-05: Her voice is measured only while her light can show it")
    func measuringStops() async {
        let tone = wav((0..<8_000).map { Int16(8_000 * sin(Double($0) * 0.0864)) }, rate: 16_000)
        func sentence(_ id: String) -> AivaSpeech {
            AivaSpeech(id: id, index: 0, last: true, text: "Hi.", format: "wav", audio: tone)
        }
        // The light is off: nothing is measured.
        let speaker = AivaSpeaker()
        speaker.output = FakeVoiceOutput()
        speaker.enqueue(sentence("a"))
        await speaker.starting?.value
        #expect(!speaker.measuringSentence)
        speaker.interrupt()

        // The sentence can't start playing: its measuring stops with it.
        let failing = AivaSpeaker()
        let refusing = FakeVoiceOutput()
        refusing.refuses = true
        failing.output = refusing
        failing.wantsLevel = { true }
        failing.enqueue(sentence("b"))
        await failing.starting?.value
        #expect(!failing.measuringSentence)

        // Show Aiva on screen turned off while she speaks: it stops at once.
        let shared = AivaLink.shared.speaker
        let (wanted, output) = (shared.wantsLevel, shared.output)
        defer { shared.interrupt(); shared.wantsLevel = wanted; shared.output = output }
        shared.wantsLevel = { true }
        shared.output = FakeVoiceOutput()
        shared.enqueue(sentence("c"))
        await shared.starting?.value
        #expect(shared.measuringSentence)
        #expect(!AivaLight.shared.allowed)
        AivaLight.shared.settingsChanged()
        #expect(!shared.measuringSentence)
    }

    @Test("ORB-12: Over full-screen apps, on the screen in use")
    func everySpaceEveryScreen() {
        let behaviour = AivaLightWindow { _ in nil }.panel.collectionBehavior
        #expect(behaviour.contains(.fullScreenAuxiliary) && behaviour.contains(.canJoinAllSpaces))
        // A second display to the right of the laptop, its Dock 70 points tall.
        let external = NSRect(x: 1512, y: 0, width: 2560, height: 1440 - 70 - 25)
            .offsetBy(dx: 0, dy: 70)
        let side = AivaFireflies.side, reach = AivaFireflies.reach
        let low = AivaLightPlace.aboveDock.frame(side: side, reach: reach, visible: external)
        let high = AivaLightPlace.underMenuBar.frame(side: side, reach: reach, visible: external)
        #expect(low.midX == external.midX && high.midX == external.midX)
        #expect(low.midY - reach == external.minY + 12)     // its edge just above the Dock
        #expect(high.midY + reach == external.maxY - 12)    // just under the menu bar
    }
}

@MainActor
struct AivaTurnLinkTests {
    @Test("The link's turn message is read as assistant@1 says; older servers simply never send it")
    func turnFrames() {
        #expect(AivaLinkCommand.parse(#"{"type":"turn","state":"answering","reply_to":990,"channel":"f1"}"#)
                == .turn(AivaTurn(answering: true, replyTo: 990, channel: "f1")))
        #expect(AivaLinkCommand.parse(#"{"type":"turn","state":"idle","reply_to":990}"#)
                == .turn(AivaTurn(answering: false, replyTo: 990, channel: nil)))
        #expect(AivaLinkCommand.parse(#"{"type":"turn","state":"pondering"}"#) == nil)
    }

    @Test("She has finished only when nothing plays and no reply is still coming")
    func quiet() {
        var queue = AivaSpeechQueue()
        let first = AivaSpeech(id: "r", index: 0, last: false, text: "Hi.", format: "aac", audio: Data([1]))
        _ = queue.enqueue(first)
        #expect(!queue.isQuiet)
        _ = queue.finished(ok: true)
        #expect(!queue.isQuiet)                             // a gap between sentences isn't the end
        _ = queue.enqueue(AivaSpeech(id: "r", index: 1, last: true, text: "", format: "aac", audio: Data()))
        #expect(queue.isQuiet)
    }
}

/// 16-bit mono samples as a WAV file.
private func wav(_ samples: [Int16], rate: Int) -> Data {
    var data = Data()
    func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    let bytes = samples.count * 2
    data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + bytes)); data.append(contentsOf: Array("WAVEfmt ".utf8))
    put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
    data.append(contentsOf: Array("data".utf8)); put(UInt32(bytes))
    for sample in samples { put(sample) }
    return data
}

/// One frame drawn into a bitmap, as on screen: its pixels and how much of
/// each colour it shows.
@MainActor
private struct Drawn {
    let pixels: [UInt8]
    var r = 0.0, g = 0.0, b = 0.0, alpha = 0.0
    /// How far out from the middle the light reaches, in points: where the
    /// brightest-lit 95% of it ends.
    var spread = 0.0

    init(_ moment: AivaLightMoment, dark: Bool) {
        self.init(AivaLightFrame(moment: moment, t: 2, spin: 1, still: false), dark: dark)
    }

    init(_ frame: AivaLightFrame, dark: Bool) {
        let side = Int(AivaFireflies.side)
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(side))
        ctx.scaleBy(x: 1, y: -1)
        AivaFireflies.draw(ctx, center: CGPoint(x: side / 2, y: side / 2), frame: frame, dark: dark)
        let data = ctx.data!.bindMemory(to: UInt8.self, capacity: side * side * 4)
        pixels = Array(UnsafeBufferPointer(start: data, count: side * side * 4))
        var lit: [(distance: Double, alpha: Double)] = []
        for i in stride(from: 0, to: pixels.count, by: 4) {
            r += Double(pixels[i]); g += Double(pixels[i + 1]); b += Double(pixels[i + 2]); alpha += Double(pixels[i + 3])
            if pixels[i + 3] > 24 {
                let x = Double((i / 4) % side) - Double(side) / 2, y = Double((i / 4) / side) - Double(side) / 2
                lit.append(((x * x + y * y).squareRoot(), Double(pixels[i + 3])))
            }
        }
        lit.sort { $0.distance < $1.distance }
        let total = lit.reduce(0) { $0 + $1.alpha }
        var sum = 0.0
        for point in lit {
            sum += point.alpha
            if sum >= total * 0.95 { spread = point.distance; break }
        }
    }
}
