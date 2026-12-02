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

    @Test("ORB-09: Reduce Motion holds it still")
    func reduceMotion() {
        let calm = AivaLightMoment(p: 1, listen: 1, mic: 0)
        let loud = AivaLightMoment(p: 1, listen: 1, mic: 0.9)
        let a = Drawn(AivaLightFrame(moment: calm, t: 1, spin: 0.3, still: true), dark: true)
        let b = Drawn(AivaLightFrame(moment: loud, t: 7, spin: 4, still: true), dark: true)
        #expect(a.pixels == b.pixels)                       // no movement, whatever the time or voice
        let moving = Drawn(AivaLightFrame(moment: calm, t: 7, spin: 4, still: false), dark: true)
        #expect(moving.pixels != a.pixels)                  // (without it, it moves)
        let speaking = Drawn(AivaLightFrame(moment: AivaLightMoment(p: 1, listen: 0, speak: 1), t: 7, spin: 4, still: true), dark: true)
        #expect(speaking.g > speaking.r && a.r > a.g)       // only the colour changes
    }

    @Test("ORB-10: Hidden in a Zoom meeting or a Zencastr recording")
    func hiddenOnAir() {
        #expect(AivaPresence(zoomMeeting: true).onAir)
        #expect(AivaPresence(zencastrTab: true, micInUse: true).onAir)
        #expect(!AivaPresence(zencastrTab: true).onAir)            // a Zencastr tab alone isn't recording
        #expect(!AivaPresence(micInUse: true).onAir)
        #expect(!AivaPresence().onAir)
    }

    // Other recordings are judged by James on the MacBook: macOS may capture
    // the window anyway. This only checks Loqui asks it not to.
    @Test("The light's window asks macOS to leave it out of screen captures")
    func asksToStayOutOfCaptures() {
        #expect(AivaLightWindow { _ in nil }.panel.sharingType == NSWindow.SharingType.none)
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

    @Test("ORB-12: Over full-screen apps, on the screen in use")
    func everySpaceEveryScreen() {
        let behaviour = AivaLightWindow { _ in nil }.panel.collectionBehavior
        #expect(behaviour.contains(.fullScreenAuxiliary) && behaviour.contains(.canJoinAllSpaces))
        // A second display to the right of the laptop, its Dock 70 points tall.
        let external = NSRect(x: 1512, y: 0, width: 2560, height: 1440 - 70 - 25)
            .offsetBy(dx: 0, dy: 70)
        let low = AivaLightPlace.aboveDock.frame(side: 260, visible: external)
        let high = AivaLightPlace.underMenuBar.frame(side: 260, visible: external)
        #expect(low.midX == external.midX && high.midX == external.midX)
        #expect(low.midY == external.minY + 82)             // just above the Dock
        #expect(high.midY == external.maxY - 70)            // just under the menu bar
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

/// One frame drawn into a bitmap, as on screen: its pixels and how much of
/// each colour it shows.
@MainActor
private struct Drawn {
    let pixels: [UInt8]
    var r = 0.0, g = 0.0, b = 0.0, alpha = 0.0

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
        for i in stride(from: 0, to: pixels.count, by: 4) {
            r += Double(pixels[i]); g += Double(pixels[i + 1]); b += Double(pixels[i + 2]); alpha += Double(pixels[i + 3])
        }
    }
}
