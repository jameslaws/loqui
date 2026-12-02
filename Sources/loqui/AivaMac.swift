import AppKit
import AudioToolbox
import CoreAudio
import Foundation

// MARK: - Volume and mute (`mac` frames)

/// What a `mac` frame asks for.
enum AivaMacCommand: Equatable {
    case setVolume(Double)      // `level`
    case changeVolume(Double)   // `change`
    case mute(Bool)

    /// nil when the frame asks for something this Loqui doesn't know; it's
    /// still answered, so the server isn't left waiting.
    static func parse(_ json: [String: Any]) -> AivaMacCommand? {
        switch json["op"] as? String {
        case "volume":
            if let level = number(json["level"]) { return .setVolume(level) }
            if let change = number(json["change"]) { return .changeVolume(change) }
            return nil
        case "mute":
            guard let on = json["on"] as? NSNumber, CFGetTypeID(on) == CFBooleanGetTypeID() else { return nil }
            return .mute(on.boolValue)
        default:
            return nil
        }
    }

    /// A JSON number, never a true/false that Foundation would also call a number.
    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }
}

/// The output's sound, as the `done` reports it.
struct AivaSound: Equatable {
    var volume: Double
    var muted: Bool
}

/// The Mac's sound output. The real one is the default output device; tests
/// use a fake so nothing changes the Mac's real volume.
protocol AivaSoundOutput {
    /// nil when the output has no volume control (some HDMI outputs).
    func read() -> AivaSound?
    func setVolume(_ level: Double) -> Bool
    func setMuted(_ muted: Bool) -> Bool
}

enum AivaMacControl {
    /// Carry out one `mac` frame and report the sound as it ends up.
    static func run(_ command: AivaMacCommand?, on output: AivaSoundOutput) -> Result<AivaSound, AivaRefusal> {
        guard let command else { return .failure(.init("Loqui doesn't know that Mac command")) }
        guard let now = output.read() else { return .failure(.init("this Mac's sound output has no volume control")) }
        switch command {
        case .setVolume(let level):
            let target = clamped(level)
            guard output.setVolume(target) else { return .failure(.init("the volume couldn't be changed")) }
            // Unmuted after the volume is set, so it never plays loud first.
            if target > 0, now.muted, !output.setMuted(false) {
                return .failure(.init("the sound couldn't be unmuted"))
            }
        case .changeVolume(let change):
            guard output.setVolume(clamped(now.volume + change)) else {
                return .failure(.init("the volume couldn't be changed"))
            }
        case .mute(let on):
            guard output.setMuted(on) else {
                return .failure(.init(on ? "this sound output can't be muted" : "the sound couldn't be unmuted"))
            }
        }
        return output.read().map { .success($0) } ?? .failure(.init("the volume couldn't be read back"))
    }

    private static func clamped(_ level: Double) -> Double { min(max(level, 0), 1) }
}

/// The default output device, through CoreAudio.
struct AivaCoreAudioOutput: AivaSoundOutput {
    private let out = kAudioDevicePropertyScopeOutput

    func read() -> AivaSound? {
        let sound = AivaSystem.outputVolume()
        return sound.volume.map { AivaSound(volume: $0, muted: sound.muted) }
    }

    func setVolume(_ level: Double) -> Bool {
        guard let device = defaultDevice() else { return false }
        // The main volume the menu bar's slider moves, which keeps the
        // balance; else the main element; else each channel.
        if write(device, AivaSystem.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, out),
                 Float32(level)) { return true }
        return writeMainOrChannels(device, kAudioDevicePropertyVolumeScalar, Float32(level))
    }

    func setMuted(_ muted: Bool) -> Bool {
        guard let device = defaultDevice() else { return false }
        return writeMainOrChannels(device, kAudioDevicePropertyMute, UInt32(muted ? 1 : 0))
    }

    private func defaultDevice() -> AudioDeviceID? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let device = AivaSystem.read(system, AivaSystem.address(kAudioHardwarePropertyDefaultOutputDevice), AudioDeviceID(0))
        return device == 0 ? nil : device
    }

    private func writeMainOrChannels<T: BitwiseCopyable>(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector,
                                                         _ value: T) -> Bool {
        if write(device, AivaSystem.address(selector, out), value) { return true }
        let channels = [1, 2].map { channel -> Bool in
            var addr = AivaSystem.address(selector, out)
            addr.mElement = UInt32(channel)
            return write(device, addr, value)
        }
        return channels.contains(true)
    }

    private func write<T: BitwiseCopyable>(_ object: AudioObjectID, _ addr: AudioObjectPropertyAddress, _ value: T) -> Bool {
        var addr = addr
        var value = value
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(object, &addr),
              AudioObjectIsPropertySettable(object, &addr, &settable) == noErr, settable.boolValue
        else { return false }
        return AudioObjectSetPropertyData(object, &addr, 0, nil, UInt32(MemoryLayout<T>.size), &value) == noErr
    }
}

// MARK: - Opening an app by name (`open` with `app`)

/// Finds an installed app by the name James said: the app's file name,
/// ignoring case and a trailing ".app", in the app folders and their
/// subfolders. A name is only ever compared with the apps found there, so a
/// path in the frame can't lead anywhere else.
struct AivaAppFinder {
    enum Match: Equatable {
        case found(name: String, url: URL)
        case notFound(close: [String])
    }

    let folders: [URL]

    static var standard: AivaAppFinder {
        AivaAppFinder(folders: [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
        ])
    }

    /// How many folders down to look; app folders are shallow, and this keeps
    /// a stray folder of thousands of files from slowing the answer.
    private static let depth = 4
    static let closeLimit = 5

    /// Every app found, by name, in folder order; a name found twice keeps
    /// its first place.
    func installed(fileManager: FileManager = .default) -> [(name: String, url: URL)] {
        var apps: [(name: String, url: URL)] = []
        var seen = Set<String>()
        for folder in folders {
            guard let walk = fileManager.enumerator(
                at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walk {
                if walk.level >= Self.depth { walk.skipDescendants() }
                guard url.pathExtension.lowercased() == "app" else { continue }
                walk.skipDescendants()   // never an app inside an app
                let name = url.deletingPathExtension().lastPathComponent
                if seen.insert(name.lowercased()).inserted { apps.append((name, url)) }
            }
        }
        return apps
    }

    func match(_ said: String, fileManager: FileManager = .default) -> Match {
        let wanted = Self.normalized(said)
        guard !wanted.isEmpty, !wanted.contains("/") else { return .notFound(close: []) }
        let apps = installed(fileManager: fileManager)
        if let app = apps.first(where: { $0.name.lowercased() == wanted }) {
            return .found(name: app.name, url: app.url)
        }
        return .notFound(close: Self.close(to: wanted, among: apps.map(\.name)))
    }

    static func normalized(_ said: String) -> String {
        var name = said.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name.hasSuffix(".app") { name = String(name.dropLast(4)).trimmingCharacters(in: .whitespaces) }
        return name
    }

    /// Up to five names near what was said: names that contain it (or that it
    /// contains) first, then those a few letters off, nearest first.
    static func close(to wanted: String, among names: [String]) -> [String] {
        let allowed = max(2, wanted.count / 3)
        let scored = names.compactMap { name -> (rank: Int, distance: Int, name: String)? in
            let lower = name.lowercased()
            let distance = editDistance(wanted, lower)
            if lower.contains(wanted) || wanted.contains(lower) { return (0, distance, name) }
            return distance <= allowed ? (1, distance, name) : nil
        }
        return scored
            .sorted { ($0.rank, $0.distance, $0.name) < ($1.rank, $1.distance, $1.name) }
            .prefix(closeLimit).map(\.name)
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1,
                                 previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
    }
}

enum AivaAppOpener {
    enum Outcome: Equatable {
        case opened(String)
        case notFound(said: String, close: [String])
        case failed(String)
    }

    /// Open the app James named, or bring it to the front if it's running.
    /// Only ever an app found by `AivaAppFinder`, opened through LaunchServices.
    @MainActor
    static func open(_ said: String, finder: AivaAppFinder = .standard) async -> Outcome {
        let match = await Task.detached { finder.match(said) }.value
        guard case .found(let name, let url) = match else {
            if case .notFound(let close) = match { return .notFound(said: said, close: close) }
            return .notFound(said: said, close: [])
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            let app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            if !app.isActive { app.activate() }   // already running: bring it forward
            return .opened(name)
        } catch {
            voiceKeyLog("Aiva couldn't open an app: \(error.localizedDescription)")
            return .failed("\(name) didn't open")
        }
    }
}

// MARK: - Running one of James's Shortcuts (`run_shortcut`)

/// Runs a program with an argument list and collects what it printed. The real
/// one runs `/usr/bin/shortcuts`; tests use a fake so no Shortcut ever runs.
protocol AivaShortcutRunner {
    /// nil when it didn't finish within `limit` (it's stopped).
    func run(_ arguments: [String], limit: Duration) async -> (status: Int32, output: String, error: String)?
}

enum AivaShortcuts {
    enum Outcome: Equatable {
        case ran(output: String?)
        case notFound(String)
        case failed(String)
    }

    static let outputLimit = 2000

    /// Run the Shortcut with exactly this name, unchanged. The server decides
    /// which names may run; Loqui only refuses a name that could be read as
    /// an option or split across lines. Answers well inside the 60 seconds
    /// the server waits.
    static func run(_ name: String, runner: AivaShortcutRunner = AivaProcessRunner()) async -> Outcome {
        guard !name.isEmpty, !name.hasPrefix("-"), !name.contains(where: \.isNewline) else {
            return .failed("That isn't a Shortcut name Loqui will run.")
        }
        guard let list = await runner.run(["list"], limit: .seconds(10)), list.status == 0 else {
            return .failed("Loqui couldn't read the list of Shortcuts.")
        }
        guard list.output.split(whereSeparator: \.isNewline).contains(where: { $0 == name }) else {
            return .notFound("There's no Shortcut called \(name) on this Mac.")
        }
        guard let run = await runner.run(["run", name], limit: .seconds(45)) else {
            return .failed("\(name) didn't finish within 45 seconds, so Loqui stopped it.")
        }
        guard run.status == 0 else {
            let said = run.error.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed(said.isEmpty ? "\(name) failed." : String(said.prefix(outputLimit)))
        }
        let output = run.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return .ran(output: output.isEmpty ? nil : String(output.prefix(outputLimit)))
    }
}

/// Runs `/usr/bin/shortcuts` directly with an argument list: never a shell.
struct AivaProcessRunner: AivaShortcutRunner {
    var program = URL(fileURLWithPath: "/usr/bin/shortcuts")

    func run(_ arguments: [String], limit: Duration) async -> (status: Int32, output: String, error: String)? {
        let process = Process()
        process.executableURL = program
        process.arguments = arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        let finished = AsyncStream<Void> { done in
            process.terminationHandler = { _ in done.yield(); done.finish() }
        }
        do { try process.run() } catch { return nil }
        // Read both pipes as they fill, so a chatty Shortcut can't stall on a full one.
        async let output = Task.detached { out.fileHandleForReading.readDataToEndOfFile() }.value
        async let errors = Task.detached { err.fileHandleForReading.readDataToEndOfFile() }.value
        let stopper = Task { () -> Bool in
            guard (try? await Task.sleep(for: limit)) != nil else { return false }
            process.terminate()
            return true
        }
        for await _ in finished {}
        stopper.cancel()
        let timedOut = await stopper.value
        let (o, e) = await (output, errors)
        if timedOut { return nil }
        return (process.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: e, as: UTF8.self))
    }
}
