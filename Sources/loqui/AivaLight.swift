import AppKit
import Foundation

// Aiva's light: a cloud of small lights on screen while you talk to her with
// the Aiva key, while she works out the answer, and while she speaks on this
// Mac. It never takes a click or the keyboard, stays out of screen shares, and
// shows only with the Aiva link on and Settings → Aiva → Show Aiva on screen on.
// The drawing is in AivaLightDrawing.swift.

/// Where the light sits on the screen in use.
enum AivaLightPlace: String, CaseIterable, Identifiable {
    case aboveDock, underMenuBar
    var id: String { rawValue }

    var label: String {
        switch self {
        case .aboveDock: "Above the Dock"
        case .underMenuBar: "Under the menu bar"
        }
    }

    /// The light's square window, centred across the screen. The light, at
    /// its biggest `reach` from its middle, sits a small gap above the Dock or
    /// under the menu bar, and never past the screen's usable edges.
    func frame(side: CGFloat, reach: CGFloat, visible: NSRect) -> NSRect {
        let gap: CGFloat = 12
        let wanted: CGFloat = switch self {
        case .aboveDock: visible.minY + gap + reach
        case .underMenuBar: visible.maxY - gap - reach
        }
        // On a very short screen it sits in the middle.
        let midY = visible.height >= 2 * reach ? min(max(wanted, visible.minY + reach), visible.maxY - reach) : visible.midY
        return NSRect(x: visible.midX - side / 2, y: midY - side / 2, width: side, height: side)
    }
}

/// What she's doing, as the light shows it.
enum AivaLightPhase: Equatable { case gone, listening, thinking, speaking }

/// What happens to her, as the light hears about it.
enum AivaLightEvent: Equatable {
    case listening                      // the Aiva key started a recording
    case sent                           // the Aiva key ended it; the words are going to her
    case notSent                        // nothing said, the other key, or she couldn't be reached
    case answering(channel: String?, replyTo: Int?)   // the link: she started a reply
    case idle(replyTo: Int?)            // the link: that turn is over, after any words she said here
    case sentence(first: Bool)          // one of her sentences started playing; `first` of its reply
    case quiet                          // her voice stopped, with nothing more to say
    case linkLost                       // the link dropped: no voice can come now
    case off                            // the Aiva link or the setting was turned off
}

/// The light's rules apart from the drawing. Each event moves the phase; a
/// deadline ends it when nothing more happens: 90 seconds of nothing while
/// she thinks or speaks, a second after her last word.
struct AivaLightMachine {
    static let patience: TimeInterval = 90
    static let afterLastWord: TimeInterval = 1
    /// She speaks up on her own: the light fades in, and her first word comes
    /// this much later.
    static let leadIn: TimeInterval = 0.4
    /// After the link says the turn is over, how long speech may still take
    /// to start before the thinking light goes. The server sends that only
    /// after her last spoken sentence; this is a safety net.
    static let speechGrace: TimeInterval = 2

    private(set) var phase = AivaLightPhase.gone
    private(set) var deadline: Date?
    /// The Aiva-key message she's working on and hasn't started saying, once
    /// the link names it. It can arrive while an earlier reply still plays;
    /// the light thinks for it once that one ends. Only its own turn's end
    /// counts: an earlier reply's can come late.
    private(set) var awaiting: Int?

    mutating func handle(_ event: AivaLightEvent, at now: Date) {
        switch (event, phase) {
        case (.listening, _):
            set(.listening, until: nil)
        case (.sent, .listening):
            set(.thinking, until: now + Self.patience)
            awaiting = nil
        case (.notSent, .listening), (.notSent, .thinking):
            set(.gone, until: nil)
        case (.answering(let channel, let replyTo), .gone), (.answering(let channel, let replyTo), .thinking):
            // Only a reply to the Aiva key shows thinking; typed ones don't.
            if channel == "f1" {
                set(.thinking, until: now + Self.patience)
                awaiting = replyTo
            }
        case (.answering(let channel, let replyTo), .speaking):
            if channel == "f1" { awaiting = replyTo }       // thinks for it once this reply ends
        case (.idle(let replyTo), _):
            // Over with nothing said here (failed, or sent elsewhere): it goes.
            guard replyTo != nil, replyTo == awaiting else { break }
            awaiting = nil
            if phase == .thinking { deadline = min(deadline ?? .distantFuture, now + Self.speechGrace) }
        case (.sentence(let first), .gone), (.sentence(let first), .thinking), (.sentence(let first), .speaking):
            if first { awaiting = nil }                     // the answer it waited for has begun
            set(.speaking, until: now + Self.patience)
        case (.quiet, .speaking):
            if awaiting != nil { set(.thinking, until: now + Self.patience) } else { deadline = now + Self.afterLastWord }
        case (.linkLost, .thinking):
            set(.gone, until: nil)
        case (.off, _):
            set(.gone, until: nil)
        default:
            break   // e.g. her sentence while the key is held: you're talking; the light listens
        }
    }

    /// One of her sentences is about to play. Returns how long to hold its
    /// first word: the lead-in when the light wasn't showing (she spoke up on
    /// her own), so the light is there first.
    mutating func sentenceStarting(first: Bool = true, at now: Date) -> TimeInterval {
        let unprompted = phase == .gone
        handle(.sentence(first: first), at: now)
        return unprompted ? Self.leadIn : 0
    }

    /// Time passes: a passed deadline ends the light.
    mutating func tick(_ now: Date) {
        guard let deadline, now >= deadline else { return }
        // A reply ended just as the next one was named: think for that one.
        if phase == .speaking, awaiting != nil { set(.thinking, until: now + Self.patience) } else { set(.gone, until: nil) }
    }

    private mutating func set(_ phase: AivaLightPhase, until deadline: Date?) {
        self.phase = phase
        self.deadline = deadline
        if phase == .gone { awaiting = nil }
    }
}

/// One moment of the light, as the drawing takes it: how present it is (`p`),
/// how much of each state's colours and shape, the two voice levels, a much
/// slower level for Reduce Motion (`calm`), and how far it has scattered on
/// its way out. Every value is 0…1.
struct AivaLightMoment: Equatable {
    var p = 0.0, listen = 1.0, think = 0.0, speak = 0.0
    var mic = 0.0, voice = 0.0, calm = 0.0, leaving = 0.0
}

/// A level smoothed so the light breathes instead of jittering: it rises
/// within `rise` seconds and settles over `fall`, whatever the frame rate.
struct AivaLevelFollower {
    let rise: Double, fall: Double
    private(set) var value = 0.0

    init(rise: Double, fall: Double) { self.rise = rise; self.fall = fall }

    mutating func step(_ target: Double, _ dt: Double) -> Double {
        let time = target > value ? rise : fall
        value += (target - value) * (1 - exp(-max(0, dt) / time))
        return value
    }
}

/// Your voice, scaled to your own speaking range so a quiet mic and a loud
/// one move the light alike. It keeps a floor at the room's noise and a
/// ceiling at your loud syllables over the last few seconds, and spreads your
/// voice across the whole range between them. Room noise stays near 0, even
/// when you're quiet for a while, because the two never close in on each
/// other.
struct AivaMicGain {
    /// Quieter than this is a mic with no sound at all, such as its first
    /// buffers: ignored, so it can't drag the floor down.
    static let silence = -90.0
    /// Sound this close above the floor is still the room.
    static let roomMargin = 6.0
    /// The floor and ceiling never come closer than this, in decibels.
    static let minSpan = 24.0
    /// The floor is the quietest tenth of the last two seconds: the room, in
    /// the gaps between words. A brief dip quieter than the room (a mic
    /// starting, a moment's dropout) is too short to move it.
    static let history = 2.0, floorShare = 0.1
    /// A mic's first moments, often near-silent as it starts, are left out.
    static let settle = 0.25
    /// Without loud syllables the ceiling comes down this many decibels a
    /// second (it rises at once to anything louder).
    static let ceilingFall = 4.0

    private var recent: [(db: Double, seconds: Double)] = []
    private var heard = 0.0
    private(set) var floor: Double?
    private(set) var ceiling = -Double.infinity

    /// One mic buffer's loudness, in decibels, lasting `seconds`. Returns
    /// your voice from 0 (the room) to 1 (your loud syllables).
    mutating func level(db: Double, seconds: Double) -> Double {
        guard db > Self.silence else { return 0 }
        let dt = max(0, seconds)
        heard += dt
        guard heard > Self.settle else { return 0 }
        recent.append((db, dt))
        var kept = recent.reduce(0) { $0 + $1.seconds }
        while kept > Self.history, recent.count > 1 { kept -= recent.removeFirst().seconds }
        let sorted = recent.map(\.db).sorted()
        let low = sorted[Int(Double(sorted.count) * Self.floorShare)]
        floor = low
        ceiling = max(db, ceiling - Self.ceilingFall * dt, low + Self.minSpan)
        let quiet = low + Self.roomMargin
        return min(1, max(0, (db - quiet) / (ceiling - quiet)))
    }
}

/// Turns the phase into smooth movement: it gathers out of nothing in 0.7 s,
/// crossfades between states in 0.6 s and scatters away in 0.9 s, the timings
/// of the plan's drawing. `done` is true once it has fully gone.
struct AivaLightMix {
    static let arriveTime = 0.7, changeTime = 0.6, leaveTime = 0.9

    private var arrive = 0.0, leave = 0.0
    private var weights = [1.0, 0.0, 0.0]       // listening, thinking, speaking
    /// Your voice: each syllable pushes it out at once, and it breathes back
    /// between them.
    private var mic = AivaLevelFollower(rise: 0.015, fall: 0.3)
    /// Hers: quicker to settle, so it pulses with each syllable.
    private var voice = AivaLevelFollower(rise: 0.03, fall: 0.15)
    /// Reduce Motion: a gentle swell with the talking, no pulsing.
    private var calm = AivaLevelFollower(rise: 0.6, fall: 1.2)
    private(set) var done = true

    mutating func step(_ dt: Double, phase: AivaLightPhase, mic newMic: Double, voice newVoice: Double) -> AivaLightMoment {
        let dt = max(0, min(dt, 0.25))
        if phase == .gone {
            leave = min(1, leave + dt / Self.leaveTime)
        } else {
            if done { arrive = 0; leave = 0; weights = Self.target(phase) }   // a fresh start shows its state at once
            done = false
            arrive = min(1, arrive + dt / Self.arriveTime)
            leave = max(0, leave - dt / Self.leaveTime)
            let target = Self.target(phase)
            for i in 0..<3 { weights[i] = approach(weights[i], target[i], dt / Self.changeTime) }
        }
        let mic = mic.step(phase == .listening ? newMic : 0, dt)
        let voice = voice.step(phase == .speaking ? newVoice : 0, dt)
        let calm = calm.step(phase == .listening ? newMic : phase == .speaking ? newVoice : 0, dt)
        let leaving = smooth(leave)
        if phase == .gone, leave >= 1 { done = true }
        return AivaLightMoment(
            p: done ? 0 : smooth(arrive) * (1 - leaving),
            listen: smooth(weights[0]), think: smooth(weights[1]), speak: smooth(weights[2]),
            mic: mic, voice: voice, calm: calm, leaving: leaving)
    }

    private static func target(_ phase: AivaLightPhase) -> [Double] {
        switch phase {
        case .listening, .gone: [1, 0, 0]
        case .thinking: [0, 1, 0]
        case .speaking: [0, 0, 1]
        }
    }

    private func approach(_ value: Double, _ target: Double, _ step: Double) -> Double {
        value < target ? min(target, value + step) : max(target, value - step)
    }
}

func aivaSmooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let t = min(1, max(0, (x - a) / (b - a)))
    return t * t * (3 - 2 * t)
}

private func smooth(_ x: Double) -> Double { aivaSmooth(0, 1, x) }

/// Preview: one run through, as in the plan's drawing. She arrives listening,
/// thinks, speaks and dissolves in 13 seconds, with made-up voices.
enum AivaLightPreview {
    static let length = 12.6
    private static let arrive = 0.5, think = 4.0, speak = 6.6, out = 11.6, gone = 12.5

    static func moment(at c: Double) -> AivaLightMoment {
        let p = aivaSmooth(arrive, arrive + 0.7, c) * (1 - aivaSmooth(out, gone, c))
        let think = aivaSmooth(Self.think - 0.25, Self.think + 0.35, c) * (1 - aivaSmooth(speak - 0.25, speak + 0.35, c))
        let speak = aivaSmooth(Self.speak - 0.25, Self.speak + 0.35, c)
        let (mic, voice) = voices(at: c)
        // Reduce Motion's slow level: the talking averaged over the last second.
        var calm = 0.0
        for k in 0..<10 {
            let earlier = voices(at: c - Double(k) * 0.1)
            calm += (earlier.mic + earlier.voice) / 10
        }
        return AivaLightMoment(
            p: p, listen: min(1, max(0, 1 - think - speak)), think: think, speak: speak,
            mic: mic, voice: voice, calm: calm, leaving: aivaSmooth(out, gone, c))
    }

    /// Made-up voices: yours until she thinks, hers once she speaks.
    private static func voices(at c: Double) -> (mic: Double, voice: Double) {
        let micOn = 1 - aivaSmooth(think - 0.4, think, c)
        let voiceOn = aivaSmooth(speak + 0.2, speak + 0.5, c) * (1 - aivaSmooth(out - 0.3, out, c))
        return (level(c, seed: 1.7) * micOn, level(c * 0.92, seed: 7.3) * voiceOn)
    }

    /// Someone talking: syllables in phrases, with pauses. The same t always
    /// gives the same level.
    private static func talk(_ t: Double, _ seed: Double) -> Double {
        let syl = pow(max(0, sin(t * .pi * 2 * 2.7 + AivaNoise.value(t * 0.8 + seed) * 5)), 1.4)
        let phrase = aivaSmooth(0.3, 0.55, AivaNoise.value(t * 0.6 + seed * 3.1))
        return min(1, max(0, syl * (0.5 + 0.6 * AivaNoise.value(t * 5 + seed)) * phrase * 1.25))
    }

    private static func level(_ t: Double, seed: Double) -> Double {
        var v = 0.0, w = 0.0
        for k in 0..<10 {
            let weight = exp(-Double(k) * 0.35)
            v += talk(t - Double(k) * 0.018, seed) * weight
            w += weight
        }
        return min(1, max(0, v / w * 1.5))
    }
}

/// Smooth, repeatable randomness for the drawing.
enum AivaNoise {
    static func hash(_ n: Double) -> Double {
        let s = sin(n * 127.1 + 311.7) * 43758.5453
        return s - floor(s)
    }

    static func value(_ x: Double) -> Double {
        let i = floor(x), f = x - i, u = f * f * (3 - 2 * f)
        return hash(i) * (1 - u) + hash(i + 1) * u
    }
}

// MARK: - The light on screen

/// Runs the light: hears her events, keeps the phase, and shows, moves and
/// hides the window. Draws only while it's on screen.
@MainActor
final class AivaLight {
    static let shared = AivaLight()

    private var machine = AivaLightMachine()
    private var mix = AivaLightMix()
    private var gain = AivaMicGain()
    private(set) var mic = 0.0
    private var previewStart: Date?
    private var window: AivaLightWindow?
    private var shownAt: Date?
    private var lastStep: CFTimeInterval?
    private var clock = 0.0, spin = 0.0          // seconds and turn since it appeared

    /// The light shows only with the Aiva link and Show Aiva on screen both on.
    var allowed: Bool { AivaSettings.shared.enabled && AivaSettings.shared.showLight }

    var phase: AivaLightPhase { machine.phase }

    func handle(_ event: AivaLightEvent) {
        guard allowed || event == .off else { return }
        let before = machine.phase
        machine.handle(event, at: Date())
        if event == .listening || event == .sent { mic = 0 }
        if event == .listening { gain = AivaMicGain() }     // each recording learns your level afresh
        changed(from: before, off: event == .off)
    }

    /// True while it listens on screen: only then is the mic's loudness
    /// measured for it.
    var hearing: Bool { machine.phase == .listening && window?.isShowing == true }

    /// Each mic buffer's loudness while she listens, in decibels, lasting
    /// `seconds`. Ignored unless the light is listening on screen.
    func micLoudness(_ db: Double, seconds: Double) {
        guard hearing else { return }
        mic = gain.level(db: db, seconds: seconds)
    }

    /// Her sentence is about to play. Returns how long to hold its first word:
    /// the lead-in when she speaks up on her own, so the light is there first.
    func sentenceStarting(first: Bool) -> TimeInterval {
        guard allowed else { return 0 }
        let before = machine.phase
        let hold = machine.sentenceStarting(first: first, at: Date())
        changed(from: before, off: false)
        return hold
    }

    private func changed(from before: AivaLightPhase, off: Bool) {
        // Something real happening ends a preview.
        if off || machine.phase != .gone { previewStart = nil }
        if machine.phase != before { voiceKeyLog("Aiva light: \(before) → \(machine.phase)") }
        wake()
    }

    /// The settings changed: with either switch off, it goes at once.
    func settingsChanged() {
        guard !allowed else { return }
        handle(.off)
        AivaLink.shared.speaker.stopMeasuring()     // nothing shows her level now
    }

    /// Settings → Preview: one run through where it's set to sit.
    func preview() {
        guard allowed, machine.phase == .gone else { return }
        previewStart = Date()
        wake()
    }

    private var wanted: Bool { machine.phase != .gone || previewStart != nil || !mix.done }

    private func wake() {
        guard wanted else { return }
        if window == nil { window = AivaLightWindow { [weak self] now in self?.step(now) } }
        if window?.isShowing == false {
            shownAt = Date()
            lastStep = nil
            clock = 0; spin = 0
            window?.show(at: AivaSettings.shared.lightPlace)
        }
    }

    /// One frame. Returns what to draw, or nil when it has gone.
    private func step(_ now: CFTimeInterval) -> AivaLightFrame? {
        let dt = lastStep.map { now - $0 } ?? 1.0 / 60
        lastStep = now
        machine.tick(Date())
        let moment: AivaLightMoment
        if let start = previewStart {
            let c = Date().timeIntervalSince(start)
            moment = AivaLightPreview.moment(at: c)
            if c >= AivaLightPreview.length { previewStart = nil }
            mix = AivaLightMix()
        } else {
            let voice = AivaLink.shared.speaker.level()
            moment = mix.step(dt, phase: machine.phase, mic: mic, voice: voice)
        }
        clock += dt
        spin += dt * (0.35 + 0.9 * moment.think)   // it turns faster while she thinks
        guard wanted else {
            let seconds = shownAt.map { Date().timeIntervalSince($0) } ?? 0
            voiceKeyLog("Aiva light: hidden after \(String(format: "%.1f", seconds)) s, \(window?.framesDrawn ?? 0) frames drawn")
            window?.hide()
            return nil
        }
        return AivaLightFrame(moment: moment, t: clock, spin: spin,
                              still: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
}

/// What the window draws in one frame: the moment, seconds since it
/// appeared, how far the cloud has turned, and whether Reduce Motion holds it
/// still.
struct AivaLightFrame: Equatable {
    var moment: AivaLightMoment
    var t: Double
    var spin: Double
    var still: Bool

    /// What a frame held still by Reduce Motion shows, to the nearest step
    /// anyone could see: frames that match needn't be drawn again.
    var stillLook: [Double] {
        let m = moment
        return [m.p, m.listen, m.think, m.speak, m.calm, m.leaving].map { ($0 * 512).rounded() }
    }
}
