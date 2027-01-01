import AppKit
import ApplicationServices
import Combine
import SwiftUI

/// The transcription hotkey — a user-configurable shortcut (default ⌘R),
/// captured system-wide. Two gestures:
///
///   single press   → start transcribing; press again to stop. The text lands
///                    on the clipboard AND auto-pastes at the cursor.
///   press-and-hold → push-to-talk: transcribe while held, release stops + pastes.
///
/// Recording begins the instant the key goes down — no double-press window, no
/// disambiguation delay. The hold threshold only decides what *release* does:
/// a quick tap leaves it running (toggle, stop on next press); a hold stops it
/// on release.
///
/// A second shortcut (F1 by default, only while the Aiva link is on) records
/// with the same two gestures but sends the words to Aiva instead of pasting
/// them: see `VoiceRoute` and `VoiceDelivery`.
///
/// Pieces: `VoiceKeyService` owns the CGEvent tap (needs Accessibility);
/// `VoiceKeyGestureMachine` turns raw key edges into start/stop;
/// `VoiceKeyCenter` runs transcribe-anywhere itself, with a floating
/// non-activating HUD so you can see the live transcript without the frontmost
/// app losing focus.

// MARK: - Event tap

private func voiceKeyTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let service = Unmanaged<VoiceKeyService>.fromOpaque(refcon).takeUnretainedValue()
    return service.handle(type: type, event: event)
}

/// Diagnostic logger: NSLog goes to Xcode's console under the debugger and
/// the unified log otherwise — neither is readable in both worlds, so ALSO
/// append to ~/Library/Logs/LoquiVoiceKey.log. Cheap, local, greppable.
func voiceKeyLog(_ message: String) {
    NSLog("VoiceKey: %@", message)
    let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/LoquiVoiceKey.log")
    let stamp = Date().formatted(date: .abbreviated, time: .standard)
    guard let data = "\(stamp)  \(message)\n".data(using: .utf8) else { return }
    if let handle = try? FileHandle(forWritingTo: url) {
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    } else {
        try? data.write(to: url)
    }
}

final class VoiceKeyService {
    static let shared = VoiceKeyService()

    private var tap: CFMachPort?
    private var retryTimer: Timer?

    /// Call once at launch. Without Accessibility the tap can't be created —
    /// prompt, then poll until the grant lands (System Settings stays open
    /// while the user flips the toggle; no relaunch needed).
    func start() {
        guard tap == nil else { return }
        if AXIsProcessTrusted() {
            voiceKeyLog("trusted at launch")
            createTap()
            return
        }
        voiceKeyLog("NOT trusted for Accessibility — prompting and polling. Binary: \(Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments[0])")
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(opts)
        retryTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] timer in
            guard AXIsProcessTrusted() else { return }
            voiceKeyLog("Accessibility granted — starting the key tap")
            timer.invalidate()
            self?.createTap()
        }
    }

    /// Pause/resume the global tap — used while the shortcut recorder is armed,
    /// so the currently-bound shortcut doesn't fire (or get swallowed) mid-rebind.
    func suspend() { if let tap { CGEvent.tapEnable(tap: tap, enable: false) } }
    func resume()  { if let tap { CGEvent.tapEnable(tap: tap, enable: true) } }

    private func createTap() {
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: voiceKeyTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            voiceKeyLog("event tap creation FAILED (Accessibility not granted?)")
            return
        }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        voiceKeyLog("listening for \(ShortcutStore.shared.shortcut.display)")
    }

    /// Runs on the main runloop (that's where the tap source lives), so
    /// MainActor state is safe to touch synchronously — and it must be:
    /// the consume/pass-through decision can't be deferred.
    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let live = MainActor.assumeIsolated { VoiceKeyCenter.shared.recordingActive }
            voiceKeyLog("tap disabled by \(type == .tapDisabledByTimeout ? "timeout" : "user input") — re-enabling\(live ? " (MID-DICTATION — a key edge may have been lost)" : "")")
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            // A key-up can be lost while the tap is down — reset the gesture
            // machine so the next press isn't a no-op (the wedge fix).
            MainActor.assumeIsolated { VoiceKeyCenter.shared.machine.reset() }
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown || type == .keyUp else {
            return Unmanaged.passUnretained(event)
        }
        let keycode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        return MainActor.assumeIsolated {
            // Both triggers are user-configurable (Settings). For key-down
            // require an EXACT modifier match so e.g. ⌘⇧R passes through when
            // the shortcut is ⌘R. fn is ignored, so bare function keys (which
            // arrive carrying the fn flag) still match.
            let machine = VoiceKeyCenter.shared.machine
            switch type {
            case .keyDown:
                guard let route = VoiceRoute.forKeyDown(
                    keyCode: keycode, flags: flags,
                    dictation: ShortcutStore.shared.shortcut,
                    aiva: ShortcutStore.aiva.shortcut,
                    aivaOn: AivaSettings.shared.enabled
                ) else { return Unmanaged.passUnretained(event) }
                // Holding the key autorepeats — swallow repeats; the machine
                // only cares about the edge transitions.
                if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return nil }
                machine.keyDown(route, keyCode: keycode)
                return nil
            case .keyUp:
                // Match the up by keycode, not flags — a modifier may already be
                // released by the time the key comes up. Only claim the up of the
                // key that started the gesture, so passed-through downs keep
                // their ups.
                guard machine.expectsKeyUp(keycode) else {
                    return Unmanaged.passUnretained(event)
                }
                machine.keyUp()
                return nil
            default:
                return Unmanaged.passUnretained(event)
            }
        }
    }
}

// MARK: - Which job a key starts

/// What a recording is for: `paste` is normal dictation (the text lands at the
/// cursor), `aiva` sends the words to Aiva and pastes nothing.
enum VoiceRoute: Equatable {
    case paste, aiva

    /// Which job this key-down starts, or nil to let the key through. The Aiva
    /// key only counts while the Aiva link is on, so with it off F1 keeps its
    /// normal job. Dictation wins a tie (Settings refuses one anyway).
    static func forKeyDown(keyCode: Int64, flags: CGEventFlags,
                           dictation: HotShortcut, aiva: HotShortcut,
                           aivaOn: Bool) -> VoiceRoute? {
        if dictation.matches(keyCode: keyCode, flags: flags) { return .paste }
        if aivaOn, aiva.matches(keyCode: keyCode, flags: flags) { return .aiva }
        return nil
    }
}

// MARK: - Where the words go

/// What happens to a finished recording's words. A recording keeps the job its
/// key started it with; stopping it with the OTHER key sends it nowhere, so a
/// forgotten Aiva recording can't go to Aiva when you meant to dictate, and
/// dictation can't go to Aiva by a slip of the key. Words go to Aiva only when
/// the Aiva key ended the recording too, never on the silence watchdog. When
/// nothing is sent the words wait on the clipboard, so nothing said is lost.
enum VoiceDelivery: Equatable {
    case paste, aiva, clipboard

    /// `stoppedBy` is the job of the key that ended it (pressed again, or let
    /// go after a hold); nil when no key did (the silence watchdog).
    static func after(started: VoiceRoute, stoppedBy: VoiceRoute?) -> VoiceDelivery {
        switch (started, stoppedBy) {
        case (.aiva, .aiva): .aiva
        case (.paste, .paste), (.paste, nil): .paste
        case (.aiva, _), (.paste, .aiva): .clipboard
        }
    }
}

/// A decided stop: why it ended, which key ended it (nil when none did), and
/// where the words go.
struct VoiceStop: Equatable {
    let reason: String
    let stoppedBy: VoiceRoute?
    let delivery: VoiceDelivery
}

/// A recorder's start/stop bookkeeping: whether a recording is live, which job
/// it's for, and a stop that came before the microphone was up. The FIRST stop
/// decides where the words go; later presses while the mic is still starting
/// can't change it.
struct VoiceRecordingState {
    private(set) var active = false
    private(set) var route = VoiceRoute.paste
    private var starting = false
    private var stopWhenStarted: VoiceStop?

    /// Begins a recording for `route`; false when one is already live.
    mutating func start(_ route: VoiceRoute) -> Bool {
        guard !active else { return false }
        self.route = route
        active = true
        starting = true
        stopWhenStarted = nil
        return true
    }

    /// The microphone is up (`ok`) or refused. Returns a stop that came while
    /// it was starting, to be carried out now.
    mutating func began(_ ok: Bool) -> VoiceStop? {
        starting = false
        let pending = stopWhenStarted
        stopWhenStarted = nil
        guard ok else { active = false; return nil }
        if pending != nil { active = false }
        return pending
    }

    /// Asks to stop. Returns the stop to carry out now, or nil when nothing is
    /// live or the mic isn't up yet (then `began` returns it).
    mutating func stop(reason: String, stoppedBy: VoiceRoute?) -> VoiceStop? {
        guard active else { return nil }
        let stop = VoiceStop(reason: reason, stoppedBy: stoppedBy,
                             delivery: VoiceDelivery.after(started: route, stoppedBy: stoppedBy))
        // A quick tap can let go before the mic has finished starting; stopping
        // then would leave it starting up after the stop. Stop once it's up.
        if starting {
            if stopWhenStarted == nil { stopWhenStarted = stop }
            return nil
        }
        active = false
        return stop
    }
}

/// What the gesture machine drives: the real one is `VoiceKeyCenter`.
@MainActor
protocol VoiceRecorder: AnyObject {
    var recordingActive: Bool { get }
    func startRecording(_ route: VoiceRoute)
    func stopRecording(reason: String, stoppedBy: VoiceRoute?)
}

// MARK: - Gesture machine

/// Raw key edges → start/stop, the same for both keys. Recording starts on
/// key-DOWN (zero latency); the hold threshold only classifies the release:
/// a quick tap leaves it running until the next press, a hold stops it on
/// release. A press of either key while a capture is live stops it; which key
/// it was decides where the words go (`VoiceDelivery`).
@MainActor
final class VoiceKeyGestureMachine {
    private enum S {
        case idle
        case down        // pressed; recording started; hold timer running
        case hold        // outlived the threshold → push-to-talk
        case swallowUp   // this press was consumed as a stop — eat its key-up
    }

    private unowned let recorder: VoiceRecorder
    private var state: S = .idle
    private var holdTimer: Task<Void, Never>?
    private let holdThreshold: Double = 0.35
    /// The key that started the gesture in flight; only its key-up ends it.
    private var heldKey: Int64?
    private var heldRoute = VoiceRoute.paste

    init(recorder: VoiceRecorder) { self.recorder = recorder }

    func expectsKeyUp(_ keyCode: Int64) -> Bool {
        switch state {
        case .down, .hold, .swallowUp: return keyCode == heldKey
        case .idle: return false
        }
    }

    func keyDown(_ route: VoiceRoute, keyCode: Int64) {
        switch state {
        case .idle:
            heldKey = keyCode
            heldRoute = route
            // A live capture turns the next press of either key into a stop.
            if recorder.recordingActive {
                recorder.stopRecording(reason: "toggle press", stoppedBy: route)
                state = .swallowUp
                return
            }
            // Start transcribing immediately. The hold timer only promotes the
            // gesture to push-to-talk if the key is still down at the threshold.
            recorder.startRecording(route)
            state = .down
            holdTimer?.cancel()
            holdTimer = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(self?.holdThreshold ?? 0.35))
                guard !Task.isCancelled else { return }
                self?.holdThresholdPassed()
            }
        case .down, .hold, .swallowUp:
            break   // autorepeat is filtered upstream; the other key while one is held is ignored
        }
    }

    /// The key is still down at the threshold: letting go will stop it.
    func holdThresholdPassed() {
        if state == .down { state = .hold }
    }

    func keyUp() {
        holdTimer?.cancel()
        switch state {
        case .down:
            // Released before the threshold → a TAP: keep recording until the
            // next press.
            state = .idle
        case .hold:
            // Held past the threshold → push-to-talk. Release stops and delivers.
            state = .idle
            recorder.stopRecording(reason: "push-to-talk release", stoppedBy: heldRoute)
        case .swallowUp:
            state = .idle
        case .idle:
            break
        }
    }

    /// Force back to idle — recovers if a key-up was ever lost (e.g. the event
    /// tap was disabled mid-gesture), so the next press isn't a dead no-op.
    func reset() {
        holdTimer?.cancel()
        holdTimer = nil
        heldKey = nil
        state = .idle
    }
}

// MARK: - Transcribe-anywhere

/// Observable recording state for the menu-bar item (icon flips while live).
@MainActor
final class TranscriberState: ObservableObject {
    static let shared = TranscriberState()
    @Published var recording = false
    @Published var route: VoiceRoute?   // which job the live recording is for
}

@MainActor
final class VoiceKeyCenter: VoiceRecorder {
    static let shared = VoiceKeyCenter()
    private(set) lazy var machine = VoiceKeyGestureMachine(recorder: self)

    private let transcriber = VoiceTranscriber()
    private var state = VoiceRecordingState()
    var recordingActive: Bool { state.active }
    private var finishing = false                 // stop()'s async drain is still in flight
    private var watchdog: Task<Void, Never>?      // max-duration safety auto-stop
    private let hud = VoiceKeyHUD()
    /// This recording is the Aiva key's with her light on: the light shows it
    /// instead of the dictation bar.
    private var lightOn = false
    private var levelSink: AnyCancellable?
    private var recordingStartedAt: Date?         // for the logged dictation duration
    private var warnedAboutAudio = false
    private var delivery: Task<Void, Never>?      // the last recording's paste

    /// The old watchdog capped a *session* at 5 minutes, which cut real
    /// dictations off mid-sentence. What it was actually guarding against is a
    /// lost key-up leaving the mic hot forever — and that shows up as silence,
    /// not as duration. So stop on prolonged silence instead: it still catches
    /// the stuck mic, but it can never interrupt someone who is still talking.
    private static let silenceLimit: TimeInterval = 120
    /// Pure backstop for the case where even silence detection fails (e.g. a
    /// noisy room holding the gate open). Long enough to never be the thing
    /// that ends a genuine dictation.
    private static let sessionCeiling: TimeInterval = 1800

    private func startWatchdog() -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, self.recordingActive else { return }
                let now = Date()

                // Buffers stopping mid-session means the mic graph died. The
                // config-change handler usually rebuilds it before we notice;
                // if it didn't, this is the line that explains a short paste.
                let starved = now.timeIntervalSince(self.transcriber.lastBufferAt)
                if starved > 5, !self.warnedAboutAudio {
                    self.warnedAboutAudio = true
                    voiceKeyLog("WARNING: no audio for \(Int(starved))s — the mic dropped out; text after this point is lost")
                }

                if now.timeIntervalSince(self.transcriber.lastSpeechAt) > Self.silenceLimit {
                    self.stop(reason: "\(Int(Self.silenceLimit))s of silence — assuming a lost key-up")
                    return
                }
                if now.timeIntervalSince(self.recordingStartedAt ?? now) > Self.sessionCeiling {
                    self.stop(reason: "\(Int(Self.sessionCeiling / 60))-minute absolute ceiling")
                    return
                }
            }
        }
    }

    private func stop(reason: String) {
        voiceKeyLog("watchdog stop: \(reason)")
        machine.reset()
        stopRecording(reason: reason)
    }

    func startRecording(_ route: VoiceRoute = .paste) {
        // Reject a start while a prior stop is still draining/tearing down —
        // otherwise the in-flight teardown would corrupt this new session.
        guard !recordingActive, !finishing else { return }
        if route == .aiva, !AivaSettings.shared.isLinked {
            hud.notice("Link Aiva first: loqui Settings → Aiva")
            return
        }
        guard state.start(route) else { return }
        // A Claude Duet call stops hearing the microphone until it's off again.
        if route == .paste, CallMute.isOn() {
            CallMute.shared.hold { [weak self] heard in
                guard heard else { return }
                Task { @MainActor in
                    guard let self, self.recordingActive else { return }
                    self.hud.warn("The call can hear you")
                }
            }
        }
        // She stops talking when you start: the mic would hear her otherwise.
        AivaLink.shared.speaker.interrupt()
        recordingStartedAt = Date()
        TranscriberState.shared.recording = true
        TranscriberState.shared.route = route
        lightOn = route == .aiva && AivaLight.shared.allowed
        if lightOn {
            AivaLight.shared.handle(.listening)
        } else {
            // Say where the words will go whenever there's a choice of two.
            hud.show(destination: route == .aiva ? "To Aiva"
                     : AivaSettings.shared.enabled ? "Typing" : nil)
        }
        // Drive her light off the mic's loudness, or the HUD waveform off its level.
        transcriber.wantsLoudness = lightOn ? { AivaLight.shared.hearing } : { false }
        if lightOn {
            levelSink = transcriber.loudness
                .receive(on: DispatchQueue.main)
                .sink { AivaLight.shared.micLoudness($0.db, seconds: $0.seconds) }
        } else {
            levelSink = transcriber.$level
                .receive(on: DispatchQueue.main)
                .sink { [weak self] level in self?.hud.push(level: level) }
        }
        warnedAboutAudio = false
        watchdog?.cancel()
        watchdog = startWatchdog()
        Task { @MainActor in
            let began = await transcriber.begin()
            let pending = state.began(began)
            if !began {
                CallMute.shared.release()
                TranscriberState.shared.recording = false
                TranscriberState.shared.route = nil
                levelSink = nil
                watchdog?.cancel(); watchdog = nil
                if lightOn { AivaLight.shared.handle(.notSent) }
                hud.notice("loqui needs microphone access to hear you")
            } else if let pending {
                finish(pending)
            }
        }
    }

    /// Stop, clean the transcript, and deliver it (`VoiceDelivery`): dictation
    /// goes on the clipboard and is pasted where the cursor already is. Loqui
    /// is never activated — the HUD is a non-activating panel, so the frontmost
    /// app keeps focus and gets the ⌘V. `stoppedBy` is the job of the key that
    /// ended it, nil when no key did.
    func stopRecording(reason: String = "key press", stoppedBy: VoiceRoute? = nil) {
        if let stop = state.stop(reason: reason, stoppedBy: stoppedBy) { finish(stop) }
    }

    private func finish(_ stop: VoiceStop) {
        let route = state.route, reason = stop.reason
        // Measure here, not after the drain — the transcription tail isn't
        // speaking time and would drag the words-per-minute figure down.
        let spoken = recordingStartedAt.map { Date().timeIntervalSince($0) }
        recordingStartedAt = nil
        finishing = true            // block a restart until the drain/teardown finishes
        watchdog?.cancel(); watchdog = nil
        TranscriberState.shared.recording = false
        TranscriberState.shared.route = nil
        levelSink = nil
        if lightOn {
            // From letting go until her first word, the light shows her thinking.
            AivaLight.shared.handle(stop.delivery == .aiva ? .sent : .notSent)
        } else {
            hud.finishing()
        }
        let delivery = Task { @MainActor in
            defer { finishing = false }   // clears on every exit, freeing the next start
            // end() finalizes the analyzer so the tail of the dictation lands
            // in the paste — usually well under a second.
            let raw = await transcriber.end(micOff: { self.unmuteCall() }).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else {
                voiceKeyLog("dictation ended (\(reason)) after \(Int(spoken ?? 0))s with no text")
                if lightOn { AivaLight.shared.handle(.notSent) }
                hud.hide()
                return
            }
            // Instant on-device cleanup (dictionary, fillers, punctuation/caps)
            // — microseconds, so the paste still feels immediate.
            let text = TextCleanup.shared.process(raw)
            CleanupAudit.diff(raw: raw, cleaned: text)
            let words = text.split(whereSeparator: { $0.isWhitespace }).count
            switch stop.delivery {
            case .aiva:
                await sendToAiva(text, words: words, spoken: spoken, reason: reason)
                return
            case .clipboard:
                // The other key (or the watchdog) ended it: send nothing, paste nothing.
                voiceKeyLog("\(route == .aiva ? "Aiva message" : "dictation") ended (\(reason)) without its own key — \(words) words left on the clipboard, nothing sent or pasted")
                Self.copy(text)
                hud.notice(stop.stoppedBy == nil
                    ? "Not sent to Aiva: it stopped on its own. Your words are on the clipboard."
                    : route == .aiva
                        ? "Not sent to Aiva: you pressed your dictation key. Your words are on the clipboard."
                        : "Not typed or sent: you pressed the Aiva key. Your words are on the clipboard.",
                    seconds: 3)
                return
            case .paste:
                break
            }
            // Every session now records WHY it ended, alongside its words and
            // duration. Without this a short paste is indistinguishable from a
            // short thought, which is what made truncation so hard to pin down.
            voiceKeyLog("dictation ended (\(reason)) — \(words) words in \(Int(spoken ?? 0))s")
            DictationLog.shared.record(words: words, seconds: spoken)
            TranscriptionHistory.shared.record(text: text)   // local history (respects retention)
            Self.copy(text)
            // The text is on the clipboard and we paste it at the cursor, so a
            // quick "Pasted" is all the HUD needs — showing the text again is
            // redundant clutter (and the focused-field detection that gated it
            // was unreliable, especially for web inputs). Clipboard is the
            // fallback if a paste ever doesn't land.
            hud.finished()
            // Give the pasteboard a beat to settle before the ⌘V lands.
            try? await Task.sleep(for: .milliseconds(80))
            Self.synthesizePaste()
        }
        self.delivery = delivery
    }

    /// The microphone is off, so the call may hear again.
    private func unmuteCall() {
        CallMute.shared.release { [weak self] restored in
            guard !restored else { return }
            Task { @MainActor in
                guard let self else { return }
                await self.delivery?.value   // said last, so "Pasted" can't cover it
                if self.recordingActive { self.hud.warn("The call is still muted") } else {
                    self.hud.notice("Your call is still muted. Unmute it in Claude Duet.", seconds: 4)
                }
            }
        }
    }

    /// The Aiva key's after-recording step: the words go to Aiva as a message,
    /// nothing is pasted, and they stay out of the dictation history and stats.
    /// If she can't be reached the words land on the clipboard, so nothing said
    /// is lost.
    private func sendToAiva(_ text: String, words: Int, spoken: TimeInterval?, reason: String) async {
        let sent = await AivaLink.shared.sendSpoken(text)
        voiceKeyLog("Aiva message ended (\(reason)) — \(words) words in \(Int(spoken ?? 0))s, \(sent ? "sent" : "NOT sent")")
        if sent {
            if !lightOn { hud.finished(label: "Sent to Aiva") }
        } else {
            if lightOn { AivaLight.shared.handle(.notSent) }   // it goes, and the note says why
            Self.copy(text)
            hud.notice("Couldn’t reach Aiva. Your words are on the clipboard.")
        }
    }

    private static func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private static func synthesizePaste() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let keyV: CGKeyCode = 9
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: false)
        else { return }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}
