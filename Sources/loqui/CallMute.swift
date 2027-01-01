import AppKit
import ApplicationServices
import CoreAudio
import Darwin
import Foundation

// MARK: - A voice call stops hearing you while you dictate

/// What Loqui can tell about the Claude Duet call.
enum CallState: Equatable {
    /// Claude Duet isn't open, or no call is on.
    case noCall
    /// A call is on and hears the microphone.
    case live
    /// A call is on with its microphone muted.
    case muted
    /// Claude Duet is using the microphone, and Loqui can't mute it.
    case outOfReach
    /// Claude Duet is open but not answering just now. Never read as "no
    /// call": it could be a muted one.
    case unreadable
}

/// The call's own mute switch.
protocol CallSwitch: AnyObject {
    func state() -> CallState
    /// Flips mute, like choosing the call's menu command. Success isn't
    /// reported, because it can't be trusted: read `state` again.
    func press()
}

/// Puts the microphone back if Loqui dies while a call is muted.
protocol CallMuteWatching: AnyObject {
    func begin()
    /// The call is as it should be, or is no longer Loqui's: do nothing.
    func dismiss()
}

/// Mutes a call when a dictation starts and unmutes it when the microphone is
/// off again. Only a call this muted is ever unmuted.
///
/// Every step runs in order on its own queue, so the dictation never waits for
/// another app, and a tap too quick to follow still ends unmuted.
final class CallMute: @unchecked Sendable {
    static let shared = CallMute(call: DuetCall(), watcher: CallMuteGuard())

    static let enabledKey = "loqui.callMute.enabled"
    /// On unless turned off in Settings.
    static func isOn(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }

    private let queue = DispatchQueue(label: "loqui.call-mute", qos: .userInteractive)
    private let call: CallSwitch
    private let watcher: CallMuteWatching
    private let pause: (TimeInterval) -> Void
    // Only touched on `queue`.
    private var pressed = false
    private var confirmed = false
    private var lookout: DispatchSourceTimer?

    /// How long a press may take to show in the call, and between looks. The
    /// press itself lands within milliseconds, but an app answers questions
    /// about its menus only once the menu has finished flashing: measured at
    /// 0.7 to 1 second.
    static let patience: TimeInterval = 2.5
    static let step: TimeInterval = 0.01

    init(call: CallSwitch, watcher: CallMuteWatching,
         pause: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        self.call = call
        self.watcher = watcher
        self.pause = pause
    }

    /// Finds the call's mute command ahead of time, so the first dictation
    /// doesn't spend the search. Reads only.
    func warmUp() { queue.async { _ = self.call.state() } }

    /// A dictation is starting: mute a live call. `heard` is true when a call
    /// is on and may be hearing the dictation.
    func hold(_ heard: @escaping @Sendable (Bool) -> Void) {
        let asked = Date()
        queue.async {
            guard !self.pressed else { return heard(false) }
            switch self.call.state() {
            case .noCall, .muted, .unreadable:
                return heard(false)
            case .outOfReach:
                voiceKeyLog("call mute: Claude Duet has the microphone but its mute command can't be used")
                return heard(true)
            case .live:
                break
            }
            // From here the call is Loqui's to put back, even if the press
            // seems to fail: it may only be late.
            self.pressed = true
            self.call.press()
            voiceKeyLog("call mute pressed \(Int(Date().timeIntervalSince(asked) * 1000)) ms after the key")
            self.watcher.begin()
            self.confirmed = self.waitFor(.muted)
            if self.confirmed {
                voiceKeyLog("call mute confirmed")
                self.startLookout()
            } else {
                voiceKeyLog("call mute: the call didn't mute")
            }
            heard(!self.confirmed)
        }
    }

    /// The microphone is off: unmute the call if this muted it. `restored` is
    /// false when the call was left muted.
    func release(_ restored: @escaping @Sendable (Bool) -> Void = { _ in }) {
        queue.async { restored(self.putBack()) }
    }

    /// The same, before returning: Loqui is quitting.
    func releaseNow() { queue.sync { _ = putBack() } }

    private func putBack() -> Bool {
        guard pressed else { return true }
        let ok = Self.unmute(call, late: !confirmed, pause: pause)
        if ok { voiceKeyLog("call unmuted") } else { voiceKeyLog("call mute: the call is STILL MUTED") }
        letGo()
        return ok
    }

    /// Unmutes a call Loqui pressed mute on. `late` also waits for a mute that
    /// never showed, in case it lands after all.
    static func unmute(_ call: CallSwitch, late: Bool, pause: (TimeInterval) -> Void) -> Bool {
        if late { _ = wait(patience, pause) { call.state() == .muted } }
        // Twice at most: a press that showed nothing for that long was lost.
        for _ in 0..<2 {
            // An answer that isn't clear yet (the app is busy) gets the same wait.
            _ = wait(patience, pause) { ![.outOfReach, .unreadable].contains(call.state()) }
            switch call.state() {
            case .live, .noCall: return true
            case .outOfReach, .unreadable: return false
            case .muted: call.press()
            }
            if wait(patience, pause, until: { [.live, .noCall].contains(call.state()) }) { return true }
        }
        return false
    }

    private func waitFor(_ wanted: CallState) -> Bool {
        Self.wait(Self.patience, pause) { call.state() == wanted }
    }

    private static func wait(_ limit: TimeInterval, _ pause: (TimeInterval) -> Void, until met: () -> Bool) -> Bool {
        // By the clock too: with an app that's stuck, each look is slow.
        let deadline = DispatchTime.now() + limit
        for _ in 0..<Int(limit / step) where DispatchTime.now() < deadline {
            if met() { return true }
            pause(step)
        }
        return met()
    }

    /// While Loqui holds the mute: if the call is unmuted by hand, or ends,
    /// it's no longer Loqui's, and a later mute is left alone.
    private func startLookout() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [weak self] in self?.lookOut() }
        timer.resume()
        lookout = timer
    }

    private func lookOut() {
        guard pressed, [.live, .noCall].contains(call.state()) else { return }
        voiceKeyLog("call mute: the call was unmuted or ended during the dictation; leaving it alone")
        letGo()
    }

    /// One look now, for tests.
    func lookOutNow() { queue.sync { lookOut() } }

    private func letGo() {
        lookout?.cancel()
        lookout = nil
        pressed = false
        confirmed = false
        watcher.dismiss()
    }
}

// MARK: - Claude Duet

/// Claude Duet's own Mute Microphone command, in its Chat menu, used through
/// the Accessibility permission Loqui already has for its shortcut. Choosing a
/// menu command this way doesn't bring the app forward.
///
/// The command is found by its shortcut (⌃⌘M). It's grayed out when no call is
/// on, and its name says which way it will go. Any other name is never pressed.
final class DuetCall: CallSwitch {
    static let bundleID = "com.anthropic.aibo.macOS"

    /// How long one question to the app may take, in seconds.
    private static let patience: Float = 0.25
    private let findApp: () -> pid_t?
    private let usesMicrophone: (pid_t) -> Bool
    /// The menu the command was last found in.
    private var menu: (pid: pid_t, element: AXUIElement)?

    init(app: @escaping () -> pid_t? = {
             NSRunningApplication.runningApplications(withBundleIdentifier: DuetCall.bundleID).first?.processIdentifier
         },
         usesMicrophone: @escaping (pid_t) -> Bool = DuetCall.isRecording) {
        findApp = app
        self.usesMicrophone = usesMicrophone
    }

    func state() -> CallState {
        guard let pid = findApp() else { return .noCall }
        let command = command(in: pid)
        let enabled = command?.enabled ?? false
        return Self.state(title: command?.title, enabled: enabled, recording: enabled || usesMicrophone(pid))
    }

    /// What the menu command says about the call; no title is no answer.
    static func state(title: String?, enabled: Bool, recording: Bool) -> CallState {
        guard let title else { return recording ? .outOfReach : .unreadable }
        guard enabled else { return recording || title == "Unmute Microphone" ? .outOfReach : .noCall }
        switch title {
        case "Mute Microphone": return .live
        case "Unmute Microphone": return .muted
        default: return .outOfReach
        }
    }

    func press() {
        guard let pid = findApp(), let command = command(in: pid) else { return }
        AXUIElementPerformAction(command.element, kAXPressAction as CFString)
    }

    // MARK: Reading the menu

    private struct Command {
        let element: AXUIElement
        let title: String
        let enabled: Bool
    }

    private func command(in pid: pid_t) -> Command? {
        if let menu, menu.pid == pid, let found = Self.command(in: menu.element) { return found }
        menu = nil
        let app = AXUIElementCreateApplication(pid)
        // An app that has stopped answering must not hold the queue for long.
        AXUIElementSetMessagingTimeout(app, Self.patience)
        guard let bar = Self.value(app, kAXMenuBarAttribute) else { return nil }
        // It's in Chat; the rest are searched in case it moves.
        let titles = Self.children(bar as! AXUIElement).map { ($0, Self.value($0, kAXTitleAttribute) as? String) }
        for (title, _) in titles.filter({ $0.1 == "Chat" }) + titles.filter({ $0.1 != "Chat" }) {
            for candidate in Self.children(title) {
                if let found = Self.command(in: candidate) {
                    menu = (pid, candidate)
                    return found
                }
            }
        }
        return nil
    }

    private static func command(in menu: AXUIElement) -> Command? {
        let wanted = [kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute, kAXTitleAttribute, kAXEnabledAttribute]
        for item in children(menu) {
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(item, wanted as CFArray, [], &values) == .success,
                  let read = values as? [AnyObject], read.count == wanted.count,
                  read[0] as? String == "M", read[1] as? Int == controlCommand,
                  let title = read[2] as? String, let enabled = read[3] as? Bool else { continue }
            return Command(element: item, title: title, enabled: enabled)
        }
        return nil
    }

    /// ⌃⌘ as Accessibility writes it: control, with ⌘ understood.
    private static let controlCommand = 4

    private static func value(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        let found = value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        for child in found { AXUIElementSetMessagingTimeout(child, patience) }
        return found
    }

    // MARK: Is it using the microphone

    static func isRecording(_ pid: pid_t) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var pid = pid, process = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                         UInt32(MemoryLayout<pid_t>.size), &pid, &size, &process) == noErr,
              process != 0 else { return false }
        address.mSelector = kAudioProcessPropertyIsRunningInput
        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &running) == noErr && running != 0
    }
}

// MARK: - If Loqui dies mid-dictation

/// A second copy of Loqui with no windows, alive only while a call is muted.
/// It waits on a pipe that Loqui holds. If the pipe closes without a goodbye,
/// Loqui crashed or was force-quit, and the copy unmutes the call and exits.
final class CallMuteGuard: CallMuteWatching {
    static let argument = "--unmute-call-after-crash"

    private let executable: URL?
    private let arguments: [String]
    private var goodbye: FileHandle?

    init(executable: URL? = Bundle.main.executableURL, arguments: [String] = [CallMuteGuard.argument]) {
        self.executable = executable
        self.arguments = arguments
    }

    func begin() {
        guard let executable else { return }
        let pipe = Pipe()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = pipe
        do {
            try process.run()
            // Writing to a copy that is already gone must not end Loqui.
            _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            goodbye = pipe.fileHandleForWriting
        } catch {
            voiceKeyLog("call mute: no crash guard: \(error.localizedDescription)")
        }
    }

    func dismiss() {
        try? goodbye?.write(contentsOf: Data([1]))
        try? goodbye?.close()
        goodbye = nil
    }

    /// The copy's whole life. True when it had to put the call back.
    static func standBy(_ input: FileHandle, call: CallSwitch,
                        pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) -> Bool {
        guard input.readData(ofLength: 1).isEmpty else { return false }
        return CallMute.unmute(call, late: true, pause: pause)
    }

    static func main() -> Never {
        // `pkill loqui` reaches this copy too; it leaves by itself.
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        if standBy(.standardInput, call: DuetCall()) { voiceKeyLog("call unmuted after Loqui stopped unexpectedly") }
        exit(0)
    }
}
