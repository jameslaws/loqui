import AppKit
import CoreAudio
import Darwin
import Foundation

/// Facts about whether someone is at this Mac, for the server to decide where
/// Aiva speaks. Loqui reports facts; it never decides. Nothing here says what
/// you're doing: no app names, no addresses, no window titles.
struct AivaPresence: Equatable {
    var awake = true            // the Mac is awake and its screen is on
    var locked = false
    var screensaver = false
    var idleSeconds = 0         // since the last keyboard or mouse use
    var muted = false           // sound output muted, or its volume at zero
    var volume: Double?         // 0…1, when the output device has a volume
    var zoomMeeting = false     // Zoom is in a meeting
    var zencastrTab = false     // a zencastr.com tab is open in a browser
    var micInUse = false        // another app has the microphone open

    /// A change worth reporting at once. Idle seconds count up all the time;
    /// they matter when someone comes back (a long idle ends), which is when
    /// the server should stop treating the Mac as away.
    func differs(from old: AivaPresence) -> Bool {
        var a = self, b = old
        a.idleSeconds = 0; b.idleSeconds = 0
        let back = old.idleSeconds >= 60 && idleSeconds < old.idleSeconds
        return a != b || back
    }

    func frame(at date: Date = Date()) -> [String: Any] {
        var frame: [String: Any] = [
            "type": "presence",
            "at": ISO8601DateFormatter().string(from: date),
            "awake": awake, "locked": locked, "screensaver": screensaver,
            "idle_seconds": idleSeconds, "muted": muted,
            "zoom_meeting": zoomMeeting, "zencastr_tab": zencastrTab, "mic_in_use": micInUse,
        ]
        if let volume { frame["volume"] = (volume * 100).rounded() / 100 }
        return frame
    }
}

/// Samples presence every few seconds while the link is up and hands a report
/// to the link right away, on any change, and at least every `reportEvery`.
@MainActor
final class AivaPresenceReporter {
    struct Report { let frame: [String: Any] }

    var onReport: (Report) -> Void = { _ in }
    var reportEvery: TimeInterval = 30

    private var timer: Timer?
    private var last: AivaPresence?
    private var lastSentAt = Date.distantPast
    private var systemSleeping = false
    private var observers: [NSObjectProtocol] = []
    private let tabs = AivaBrowserTabs()

    func start() {
        stop()
        let center = NSWorkspace.shared.notificationCenter
        // Starting means the Mac is awake; the screen's state is read each time.
        systemSleeping = false
        let watch: [(Notification.Name, @MainActor (AivaPresenceReporter) -> Void)] = [
            (NSWorkspace.screensDidSleepNotification, { _ in }),
            (NSWorkspace.screensDidWakeNotification, { _ in }),
            (NSWorkspace.willSleepNotification, { $0.systemSleeping = true }),
            (NSWorkspace.didWakeNotification, { $0.systemSleeping = false }),
        ]
        for (name, change) in watch {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    change(self)
                    self.tick()   // sleep and screen changes go out at once
                }
            })
        }
        tabs.start()
        last = nil
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        tabs.stop()
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers = []
    }

    private func tick() {
        let now = sample()
        let due = Date().timeIntervalSince(lastSentAt) >= reportEvery
        if last == nil || due || now.differs(from: last!) {
            last = now
            lastSentAt = Date()
            onReport(Report(frame: now.frame()))
        }
    }

    private func sample() -> AivaPresence {
        let processes = AivaSystem.processNames()
        let output = AivaSystem.outputVolume()
        return AivaPresence(
            awake: !systemSleeping && CGDisplayIsAsleep(CGMainDisplayID()) == 0,
            locked: AivaSystem.screenLocked(),
            screensaver: processes.contains("ScreenSaverEngine"),
            idleSeconds: AivaSystem.idleSeconds(),
            muted: output.muted || output.volume == 0,
            volume: output.volume,
            zoomMeeting: processes.contains("CptHost"),   // Zoom runs CptHost only in a meeting
            zencastrTab: tabs.zencastrOpen,
            micInUse: AivaSystem.otherAppUsingMicrophone())
    }
}

// MARK: - Reading the system

/// Each read needs no permission beyond what Loqui already has.
enum AivaSystem {
    static func screenLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    static func idleSeconds() -> Int {
        let any = CGEventType(rawValue: ~0)!   // kCGAnyInputEventType
        return Int(CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: any))
    }

    /// Names of running processes (short, as `ps -c` shows them).
    static func processNames() -> Set<String> {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var names = Set<String>()
        var buffer = [CChar](repeating: 0, count: 256)
        for pid in pids.prefix(Int(max(filled, 0))) where pid > 0 {
            if proc_name(pid, &buffer, UInt32(buffer.count)) > 0 { names.insert(String(cString: buffer)) }
        }
        return names
    }

    static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func read<T: BitwiseCopyable>(_ object: AudioObjectID, _ addr: AudioObjectPropertyAddress, _ initial: T) -> T? {
        var addr = addr
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectHasProperty(object, &addr),
              AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    /// The default output device's mute switch and volume (nil when the device
    /// has no volume control, as with some HDMI outputs).
    static func outputVolume() -> (muted: Bool, volume: Double?) {
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard let device = read(system, address(kAudioHardwarePropertyDefaultOutputDevice), AudioDeviceID(0)),
              device != 0 else { return (false, nil) }
        let out = kAudioDevicePropertyScopeOutput
        let muted = read(device, address(kAudioDevicePropertyMute, out), UInt32(0)) ?? 0
        // The main volume, or else the average of the left and right channels.
        var volume = read(device, address(kAudioDevicePropertyVolumeScalar, out), Float32(-1))
        if volume == nil || volume! < 0 {
            let channels = [1, 2].compactMap { channel -> Float32? in
                var addr = address(kAudioDevicePropertyVolumeScalar, out)
                addr.mElement = UInt32(channel)
                return read(device, addr, Float32(-1)).flatMap { $0 >= 0 ? $0 : nil }
            }
            volume = channels.isEmpty ? nil : channels.reduce(0, +) / Float32(channels.count)
        }
        return (muted != 0, volume.map { Double($0) })
    }

    /// How long sound takes from an app to a device's speakers (the default
    /// output's when none is named), as the device reports it: long for
    /// Bluetooth headphones and AirPlay, short for the built-in speakers. 0
    /// when it can't be read.
    static func outputLatency(of named: AudioObjectID? = nil) -> TimeInterval {
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard let device = named ?? read(system, address(kAudioHardwarePropertyDefaultOutputDevice), AudioDeviceID(0)),
              device != 0,
              let rate = read(device, address(kAudioDevicePropertyNominalSampleRate), Float64(0)), rate > 0
        else { return 0 }
        let out = kAudioDevicePropertyScopeOutput
        var frames = [kAudioDevicePropertyLatency, kAudioDevicePropertySafetyOffset, kAudioDevicePropertyBufferFrameSize]
            .reduce(0) { $0 + Double(read(device, address($1, out), UInt32(0)) ?? 0) }
        // The first output stream's own delay.
        var streams = address(kAudioDevicePropertyStreams, out)
        var size: UInt32 = 0
        if AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &size) == noErr, size >= UInt32(MemoryLayout<AudioStreamID>.size) {
            var ids = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
            if AudioObjectGetPropertyData(device, &streams, 0, nil, &size, &ids) == noErr {
                frames += Double(read(ids[0], address(kAudioStreamPropertyLatency), UInt32(0)) ?? 0)
            }
        }
        return latency(frames: frames, rate: rate)
    }

    /// Frames of delay as seconds. AirPlay speakers report about two seconds,
    /// and that's kept; only a nonsense reading is cut to 5 seconds.
    static func latency(frames: Double, rate: Double) -> TimeInterval {
        guard rate > 0, frames > 0 else { return 0 }
        return min(5, frames / rate)
    }

    /// Whether any app other than Loqui has a microphone open. Core Audio
    /// reports each process's input use without a permission prompt.
    static func otherAppUsingMicrophone() -> Bool {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var addr = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return false }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return false }
        let me = getpid()
        return ids.contains { process in
            read(process, address(kAudioProcessPropertyPID), pid_t(0)) != me
                && (read(process, address(kAudioProcessPropertyIsRunningInput), UInt32(0)) ?? 0) != 0
        }
    }
}

// MARK: - Is a Zencastr tab open?

/// Asks each running browser that can answer for its tab addresses, every 15
/// seconds, and keeps only one fact: is a zencastr.com tab open. macOS asks
/// once per browser for permission (Automation). A browser that isn't running
/// is never asked, and never started.
@MainActor
final class AivaBrowserTabs {
    private(set) var zencastrOpen = false
    private var timer: Timer?
    private var checking = false

    /// Safari and the Chromium browsers answer the same AppleScript.
    static let browsers = [
        "com.apple.Safari", "com.google.Chrome", "net.imput.helium", "company.thebrowser.Browser",
        "com.brave.Browser", "com.microsoft.edgemac", "com.vivaldi.Vivaldi",
    ]

    func start() {
        stop()
        check()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    private func check() {
        guard !checking else { return }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let ask = Self.browsers.filter(running.contains)
        guard !ask.isEmpty else { zencastrOpen = false; return }
        checking = true
        Task.detached {
            var open = false
            for browser in ask where !open {
                open = Self.hasZencastr(Self.tabAddresses(browser))
            }
            let found = open
            await MainActor.run { [weak self] in
                self?.zencastrOpen = found
                self?.checking = false
            }
        }
    }

    /// `osascript` in a child process, so a slow browser never holds up the
    /// key watcher on the main thread. Gives up after 5 seconds.
    nonisolated private static func tabAddresses(_ bundleId: String) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "tell application id \"\(bundleId)\" to get URL of every tab of every window"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let giveUp = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: giveUp)
        // Read while it runs (a long tab list would fill the pipe otherwise);
        // the end of the output comes when it exits or is stopped.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        giveUp.cancel()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : ""
    }

    /// AppleScript prints the addresses comma-separated.
    nonisolated static func hasZencastr(_ output: String) -> Bool {
        output.split(whereSeparator: { $0 == "," || $0.isWhitespace }).contains { piece in
            guard let host = URL(string: String(piece))?.host?.lowercased() else { return false }
            return host == "zencastr.com" || host.hasSuffix(".zencastr.com")
        }
    }
}
