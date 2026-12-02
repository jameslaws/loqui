import Foundation
import Testing
@testable import loqui

/// Aiva controls the Mac and relays home control: `mac`, `open` with `app`,
/// `home` and `run_shortcut` frames. Every test uses fakes: nothing here
/// changes the Mac's volume, opens an app, runs a Shortcut or touches a home.

private func json(_ text: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
}

struct AivaMacFrameTests {
    @Test("The server's mac, open-app, home and run_shortcut frames are read as the spec says")
    func parse() {
        #expect(AivaLinkCommand.parse(#"{"type":"mac","id":"c1","op":"volume","level":0.4}"#)
                == .mac(id: "c1", .setVolume(0.4)))
        #expect(AivaLinkCommand.parse(#"{"type":"mac","id":"c2","op":"volume","change":-0.1}"#)
                == .mac(id: "c2", .changeVolume(-0.1)))
        #expect(AivaLinkCommand.parse(#"{"type":"mac","id":"c3","op":"mute","on":true}"#)
                == .mac(id: "c3", .mute(true)))
        // Unknown or malformed asks are still answered, as a command Loqui doesn't know.
        #expect(AivaLinkCommand.parse(#"{"type":"mac","id":"c4","op":"brightness","level":1}"#) == .mac(id: "c4", nil))
        #expect(AivaLinkCommand.parse(#"{"type":"mac","id":"c5","op":"volume","level":true}"#) == .mac(id: "c5", nil))
        #expect(AivaLinkCommand.parse(#"{"type":"mac","id":"c6","op":"mute","on":1}"#) == .mac(id: "c6", nil))

        #expect(AivaLinkCommand.parse(#"{"type":"open","id":"c7","app":"Safari"}"#) == .openApp(id: "c7", name: "Safari"))
        #expect(AivaLinkCommand.parse(#"{"type":"open","id":"c8","url":"https://example.org"}"#)
                == .open(id: "c8", url: "https://example.org", path: nil))

        let home = #"{"type":"home","id":"c9","op":"set","home":"H","items":["A"],"set":{"on":true}}"#
        #expect(AivaLinkCommand.parse(home) == .home(id: "c9", frame: home))
        #expect(AivaLinkCommand.parse(#"{"type":"run_shortcut","id":"c10","name":"Set Default Scene"}"#)
                == .runShortcut(id: "c10", name: "Set Default Scene"))
    }

    @Test("hello offers home only when a home helper is set up")
    func abilities() {
        #expect(AivaLinkFrame.abilities(homeHelper: false) == ["mac", "open_app", "run_shortcut"])
        #expect(AivaLinkFrame.abilities(homeHelper: true).contains("home"))
        #expect(AivaLinkFrame.hello(version: "1", can: AivaLinkFrame.abilities(homeHelper: false))["can"] as? [String]
                == ["mac", "open_app", "run_shortcut"])
    }
}

// MARK: - Volume

struct AivaVolumeTests {
    private final class FakeOutput: AivaSoundOutput {
        var sound: AivaSound?
        var log: [String] = []
        var canMute = true
        init(_ volume: Double, muted: Bool = false) { sound = AivaSound(volume: volume, muted: muted) }

        func read() -> AivaSound? { sound }
        func setVolume(_ level: Double) -> Bool { sound?.volume = level; log.append("volume \(level)"); return sound != nil }
        func setMuted(_ muted: Bool) -> Bool {
            guard canMute else { return false }
            sound?.muted = muted; log.append(muted ? "mute" : "unmute"); return true
        }
    }

    private func run(_ command: AivaMacCommand?, _ output: FakeOutput) -> AivaSound? {
        try? AivaMacControl.run(command, on: output).get()
    }

    @Test("A level is clamped to 0–1, and a change moves from the current volume within 0–1")
    func clamping() {
        #expect(run(.setVolume(1.4), FakeOutput(0.5))?.volume == 1)
        #expect(run(.setVolume(-0.2), FakeOutput(0.5))?.volume == 0)
        #expect(run(.setVolume(0.4), FakeOutput(0.9))?.volume == 0.4)
        #expect(run(.changeVolume(0.3), FakeOutput(0.9))?.volume == 1)
        #expect(run(.changeVolume(-0.5), FakeOutput(0.3))?.volume == 0)
        #expect(abs((run(.changeVolume(-0.1), FakeOutput(0.5))?.volume ?? 0) - 0.4) < 0.0001)
    }

    @Test("A level or change ending above 0 unmutes, after the volume is set; ending at 0 leaves mute alone")
    func unmute() {
        let muted = FakeOutput(0.8, muted: true)
        #expect(run(.setVolume(0.3), muted) == AivaSound(volume: 0.3, muted: false))
        #expect(muted.log == ["volume 0.3", "unmute"])   // never loud first

        #expect(run(.setVolume(0), FakeOutput(0.8, muted: true)) == AivaSound(volume: 0, muted: true))
        // HOME-CONTROL, board #124323: a change that ends above 0 unmutes too.
        #expect(run(.changeVolume(0.1), FakeOutput(0.5, muted: true)) == AivaSound(volume: 0.6, muted: false))
        #expect(run(.changeVolume(-0.5), FakeOutput(0.2, muted: true))?.muted == true)
    }

    @Test("Mute and unmute answer with the volume and whether it's muted")
    func mute() {
        #expect(run(.mute(true), FakeOutput(0.5)) == AivaSound(volume: 0.5, muted: true))
        #expect(run(.mute(false), FakeOutput(0.5, muted: true)) == AivaSound(volume: 0.5, muted: false))
        let frame = AivaLinkFrame.done(id: "c1", sound: .success(AivaSound(volume: 0.4000000059604645, muted: false)))
        let result = frame["result"] as? [String: Any]
        #expect(frame["ok"] as? Bool == true)
        #expect(result?["volume"] as? Double == 0.4)
        #expect(result?["muted"] as? Bool == false)
    }

    @Test("An output with no volume or mute, or an unknown ask, answers in plain words")
    func refusals() {
        let none = FakeOutput(0)
        none.sound = nil
        for (command, output) in [(AivaMacCommand.setVolume(0.5), none), (nil, FakeOutput(0.5))] {
            guard case .failure(let refusal) = AivaMacControl.run(command, on: output) else {
                Issue.record("expected a refusal"); continue
            }
            #expect(!refusal.reason.isEmpty)
        }
        let noMute = FakeOutput(0.5)
        noMute.canMute = false
        let frame = AivaLinkFrame.done(id: "c2", sound: AivaMacControl.run(.mute(true), on: noMute))
        #expect(frame["ok"] as? Bool == false)
        #expect((frame["error"] as? String)?.isEmpty == false)
    }
}

// MARK: - Opening an app by name

struct AivaAppFinderTests {
    private let root: URL
    private let finder: AivaAppFinder

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("loqui-apps-\(UUID().uuidString)")
        let apps = root.appendingPathComponent("Applications")
        let system = root.appendingPathComponent("System")
        let make = { (url: URL) in try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        for name in ["Safari.app", "Visual Studio Code.app", "Notes.app", "Utilities/Terminal.app",
                     "Note Taker.app", "Notebook.app", "Notefile.app", "Noted.app", "Notability.app",
                     "Big Suite/Tools/Deep Tool.app", "Host.app/Contents/Helpers/Hidden Helper.app"] {
            try make(apps.appendingPathComponent(name))
        }
        try make(system.appendingPathComponent("Safari.app"))   // the same name twice: the first folder wins
        try make(system.appendingPathComponent("Calculator.app"))
        // Links: one leads outside every app folder, one to an app in another app folder.
        let outside = root.appendingPathComponent("Outside/Escape.app")
        try make(outside)
        try FileManager.default.createSymbolicLink(at: apps.appendingPathComponent("Escape.app"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: apps.appendingPathComponent("Sums.app"),
                                                   withDestinationURL: system.appendingPathComponent("Calculator.app"))
        finder = AivaAppFinder(folders: [apps, system])
    }

    private func found(_ said: String) -> String? {
        if case .found(let name, _) = finder.match(said) { return name }
        return nil
    }

    private func close(_ said: String) -> [String]? {
        if case .notFound(let close) = finder.match(said) { return close }
        return nil
    }

    @Test("An app's name matches ignoring case and a trailing .app, in the folders and their subfolders")
    func exactNames() {
        #expect(found("Safari") == "Safari")
        #expect(found("safari") == "Safari")
        #expect(found("SAFARI.APP") == "Safari")
        #expect(found(" visual studio code ") == "Visual Studio Code")
        #expect(found("terminal") == "Terminal")
        #expect(found("Deep Tool") == "Deep Tool")
        #expect(found("calculator") == "Calculator")
        if case .found(_, let url) = finder.match("Safari") {
            #expect(url.deletingLastPathComponent().lastPathComponent == "Applications")
        }
    }

    @Test("A near miss is not opened: up to five close names come back instead")
    func closeNames() {
        #expect(close("Safar") == ["Safari"])
        #expect(close("Visual Studio") == ["Visual Studio Code"])
        #expect(close("Sarafi") == ["Safari"])
        #expect(close("Note")?.count == AivaAppFinder.closeLimit)
        #expect(close("Note")?.contains("Notes") == true)   // one letter off; ties go alphabetically
        #expect(close("Photoshop") == [])
    }

    @Test("A path never matches, even one that names a real app, and nothing inside an app is found")
    func noPaths() {
        let real = root.appendingPathComponent("Applications/Safari.app").path
        #expect(close(real) == [])
        #expect(close("Utilities/Terminal") == [])
        #expect(close("../Safari") == [])
        #expect(close("") == [])
        #expect(close("Hidden Helper") == [])
    }

    @Test("A link named like an app opens only if it leads to an app inside the app folders")
    func links() {
        #expect(close("Escape") == [])
        #expect(found("Sums") == "Sums")
        if case .found(_, let url) = finder.match("Sums") {
            #expect(url.lastPathComponent == "Calculator.app")   // opened as what it really is
        }
    }

    @Test("Not found answers not_found with the close names in matches")
    func notFoundFrame() {
        let frame = AivaLinkFrame.done(id: "c1", app: .notFound(said: "Safar", close: ["Safari"]))
        #expect(frame["ok"] as? Bool == false)
        #expect(frame["result"] as? String == "not_found")
        #expect(frame["matches"] as? [String] == ["Safari"])
        #expect((frame["error"] as? String)?.isEmpty == false)
        let opened = AivaLinkFrame.done(id: "c2", app: .opened("Safari"))
        #expect((opened["result"] as? [String: Any])?["app"] as? String == "Safari")
    }
}

// MARK: - Shortcuts

struct AivaShortcutTests {
    private final class FakeRunner: AivaShortcutRunner, @unchecked Sendable {
        var shortcuts = ["Set Default Scene", "Focus -- Work"]
        var runs: [[String]] = []
        var reply: (status: Int32, output: String, error: String)? = (0, "", "")

        func run(_ arguments: [String], limit: Duration) async -> (status: Int32, output: String, error: String)? {
            runs.append(arguments)
            if arguments == ["list"] { return (0, shortcuts.joined(separator: "\n") + "\n", "") }
            return reply
        }
    }

    @Test("A Shortcut runs by its exact name as one argument, and answers ran with its output")
    func runs() async {
        let runner = FakeRunner()
        runner.reply = (0, "Scene set\n", "")
        #expect(await AivaShortcuts.run("Set Default Scene", runner: runner) == .ran(output: "Scene set"))
        #expect(runner.runs.last == ["run", "Set Default Scene"])

        runner.reply = (0, String(repeating: "x", count: 5000), "")
        guard case .ran(let output) = await AivaShortcuts.run("Focus -- Work", runner: runner) else {
            Issue.record("expected ran"); return
        }
        #expect(output?.count == AivaShortcuts.outputLimit)
        let frame = AivaLinkFrame.done(id: "c1", shortcut: .ran(output: nil))
        #expect(frame["result"] as? String == "ran" && frame["output"] == nil)
    }

    @Test("A name that's empty, starts with -, or holds a line break never runs")
    func refused() async {
        let runner = FakeRunner()
        for name in ["", "-h", "--help", "Set\nDefault", "Scene\r"] {
            guard case .failed = await AivaShortcuts.run(name, runner: runner) else {
                Issue.record("\(name.debugDescription) wasn't refused"); continue
            }
        }
        #expect(runner.runs.isEmpty)
    }

    @Test("If the link goes off while the list is read, the Shortcut never runs")
    func linkOffDuringList() async {
        final class CancelDuringList: AivaShortcutRunner, @unchecked Sendable {
            var runs: [[String]] = []
            func run(_ arguments: [String], limit: Duration) async -> (status: Int32, output: String, error: String)? {
                runs.append(arguments)
                withUnsafeCurrentTask { $0?.cancel() }   // the link is turned off right now
                return (0, "Set Default Scene\n", "")
            }
        }
        let runner = CancelDuringList()
        let outcome = await Task { await AivaShortcuts.run("Set Default Scene", runner: runner) }.value
        #expect(runner.runs == [["list"]])
        guard case .failed = outcome else { Issue.record("expected failed"); return }
    }

    @Test("A name that isn't one of his Shortcuts is not_found and doesn't run; a failure says why")
    func notFoundAndFailed() async {
        let runner = FakeRunner()
        guard case .notFound = await AivaShortcuts.run("set default scene", runner: runner) else {
            Issue.record("expected not_found"); return
        }
        #expect(runner.runs == [["list"]])

        runner.reply = (1, "", "Error: The light is unreachable.\n")
        #expect(await AivaShortcuts.run("Set Default Scene", runner: runner) == .failed("Error: The light is unreachable."))
        runner.reply = nil   // didn't finish in time
        guard case .failed = await AivaShortcuts.run("Set Default Scene", runner: runner) else {
            Issue.record("expected failed"); return
        }
        let frame = AivaLinkFrame.done(id: "c2", shortcut: .notFound("no such Shortcut"))
        #expect(frame["ok"] as? Bool == false && frame["result"] as? String == "not_found")
    }
}

// MARK: - Home helper setting

struct AivaHomeHelperTests {
    private let home = URL(fileURLWithPath: "/Users/someone")

    @Test("The setting names the helper's bundle id and socket; ~/ is this user's home")
    func reads() {
        let data = Data(#"{"bundle_id":"com.example.helper","socket":"~/Library/Application Support/Example/home.sock"}"#.utf8)
        #expect(AivaHomeHelper.parse(data, home: home)
                == AivaHomeHelper(bundleID: "com.example.helper",
                                  socketPath: "/Users/someone/Library/Application Support/Example/home.sock"))
        let absolute = Data(#"{"bundle_id":"com.example.helper","socket":"/tmp/h.sock"}"#.utf8)
        #expect(AivaHomeHelper.parse(absolute, home: home)?.socketPath == "/tmp/h.sock")
    }

    @Test("No setting, or one that doesn't read, means no home helper")
    func missing() {
        let nowhere = FileManager.default.temporaryDirectory.appendingPathComponent("loqui-none-\(UUID().uuidString).json")
        #expect(AivaHomeHelper.load(from: nowhere, home: home) == nil)
        for bad in [#"not json"#, #"{"socket":"/tmp/h.sock"}"#, #"{"bundle_id":"com.example.helper"}"#,
                    #"{"bundle_id":"com.example.helper","socket":"relative/h.sock"}"#,
                    #"{"bundle_id":"com example; rm","socket":"/tmp/h.sock"}"#,
                    #"{"bundle_id":"com.example.helper","socket":"/\#(String(repeating: "a", count: 120))"}"#] {
            #expect(AivaHomeHelper.parse(Data(bad.utf8), home: home) == nil, "\(bad)")
        }
    }
}

// MARK: - Home relay

@MainActor
struct AivaHomeRelayTests {
    private final class FakeConnection: AivaHomeConnection {
        var onLine: ((String) -> Void)?
        var onClose: (() -> Void)?
        var written: [String] = []
        var closed = false
        func write(_ line: String) -> Bool { written.append(line); return !closed }
        func close() { closed = true }
        func helperSays(_ line: String) { onLine?(line) }
        func helperQuits() { closed = true; onClose?() }
    }

    @MainActor
    private final class FakeHost: AivaHomeHost {
        var listening: FakeConnection?        // nil: the socket is missing
        var startsAfterChecks: Int?           // nil: never starts
        var installed = true
        var launches = 0
        var checks = 0
        func connect() -> AivaHomeConnection? {
            if let starts = startsAfterChecks, launches > 0 {
                checks += 1
                if checks >= starts, listening == nil { listening = FakeConnection() }
            }
            return listening
        }
        func launch() -> Bool { launches += 1; return installed }
    }

    /// The relay with fakes: answers are collected, pauses take no real time,
    /// and the 30-second deadline passes only when the test says so.
    @MainActor
    private final class Rig {
        let host = FakeHost()
        var answers: [String] = []
        var paused: Duration = .zero
        var deadlinePassed = false
        private var read = 0
        lazy var relay = AivaHomeRelay(
            host: host,
            answer: { [weak self] in self?.answers.append($0) },
            pause: { [weak self] in self?.paused += $0; await Task.yield() },
            deadline: { [weak self] in
                if self?.deadlinePassed != true { try await Task.sleep(for: .seconds(3600)) }
            })

        /// The next answer, once the relay has sent it.
        func nextAnswer() async -> [String: Any] {
            while answers.count <= read { await Task.yield() }
            read += 1
            return json(answers[read - 1])
        }
    }

    private func frame(_ id: String, _ op: String = "list") -> String { #"{"type":"home","id":"\#(id)","op":"\#(op)"}"# }
    private func done(_ id: String, _ extra: String = "") -> String {
        #"{"type":"done","id":"\#(id)","ok":true,"result":{"homes":[]}\#(extra)}"#
    }

    @Test("Frames go to the helper unchanged, one line each, and each done comes back unchanged, matched by id")
    func relaysUnchanged() async {
        let rig = Rig()
        let helper = FakeConnection()
        rig.host.listening = helper
        let a = frame("cmd-a"), b = #"{"type":"home","id":"cmd-b","op":"set","home":"H","items":["1","2"],"set":{"on":true,"brightness":30}}"#
        let c = frame("cmd-c", "scene")
        rig.relay.relay(id: "cmd-a", frame: a)
        rig.relay.relay(id: "cmd-b", frame: b)
        rig.relay.relay(id: "cmd-c", frame: c)
        #expect(helper.written == [a, b, c])
        #expect(rig.host.launches == 0)

        // Answers out of order, with fields Loqui doesn't know, and noise between.
        let doneB = done("cmd-b", #","extra":{"kept":[1,2.50,"é"]}"#)
        helper.helperSays(doneB)
        helper.helperSays(#"{"type":"progress","id":"cmd-a"}"#)
        helper.helperSays(done("cmd-zzz"))
        helper.helperSays(done("cmd-c"))
        helper.helperSays(done("cmd-a"))
        helper.helperSays(done("cmd-a"))   // a second answer for one id is dropped
        #expect(rig.answers == [doneB, done("cmd-c"), done("cmd-a")])
        rig.relay.reset()
        #expect(helper.closed)
    }

    @Test("One connection serves every frame while the link is up")
    func oneConnection() {
        let rig = Rig()
        let helper = FakeConnection()
        rig.host.listening = helper
        rig.relay.relay(id: "1", frame: frame("1"))
        rig.host.listening = FakeConnection()   // a second connect would land here
        rig.relay.relay(id: "2", frame: frame("2"))
        #expect(helper.written.count == 2)
        rig.relay.reset()
    }

    @Test("A missing socket starts the helper hidden, then the waiting frames go through in order")
    func startsHelper() async {
        let rig = Rig()
        rig.host.startsAfterChecks = 3
        rig.relay.relay(id: "1", frame: frame("1"))
        rig.relay.relay(id: "2", frame: frame("2"))
        #expect(rig.host.launches == 1)
        while rig.host.listening?.written.count != 2 { await Task.yield() }
        #expect(rig.host.listening?.written == [frame("1"), frame("2")])
        #expect(rig.host.launches == 1)
        rig.relay.reset()
    }

    @Test("A helper that doesn't open its socket within 10 seconds: every waiting frame answers not_running")
    func notRunning() async {
        let rig = Rig()
        rig.relay.relay(id: "1", frame: frame("1"))
        rig.relay.relay(id: "2", frame: frame("2"))
        let first = await rig.nextAnswer(), second = await rig.nextAnswer()
        #expect(rig.paused == .seconds(10))
        #expect(rig.host.launches == 1)
        for (answer, id) in [(first, "1"), (second, "2")] {
            #expect(answer["id"] as? String == id)
            #expect(answer["ok"] as? Bool == false)
            #expect(answer["result"] as? String == "not_running")
            #expect((answer["error"] as? String)?.isEmpty == false)
        }
    }

    @Test("A helper that isn't installed answers not_running at once")
    func notInstalled() async {
        let rig = Rig()
        rig.host.installed = false
        rig.relay.relay(id: "1", frame: frame("1"))
        #expect((await rig.nextAnswer())["result"] as? String == "not_running")
        #expect(rig.paused == .zero)
    }

    @Test("With no helper set up, a home frame answers not_running")
    func noHelper() {
        var answers: [String] = []
        let relay = AivaHomeRelay(host: nil, answer: { answers.append($0) })
        relay.relay(id: "1", frame: frame("1"))
        #expect(answers.map { json($0)["result"] as? String } == ["not_running"])
    }

    @Test("A helper that never answers still gets the frame answered before the server's 30 seconds; a late done is dropped")
    func answersInTime() async {
        let rig = Rig()
        let helper = FakeConnection()
        rig.host.listening = helper
        rig.deadlinePassed = true
        rig.relay.relay(id: "1", frame: frame("1"))
        let answer = await rig.nextAnswer()
        #expect(answer["id"] as? String == "1" && answer["ok"] as? Bool == false)
        #expect(answer["result"] as? String == "failed")
        helper.helperSays(done("1"))
        #expect(rig.answers.count == 1)
    }

    @Test("If the helper quits mid-way, what it was sent is answered as failed, and the next frame starts it again")
    func helperQuits() async {
        let rig = Rig()
        let helper = FakeConnection()
        rig.host.listening = helper
        rig.relay.relay(id: "1", frame: frame("1"))
        rig.host.listening = nil
        helper.helperQuits()
        let answer = await rig.nextAnswer()
        #expect(answer["id"] as? String == "1" && answer["result"] as? String == "failed")

        rig.host.startsAfterChecks = 1
        rig.relay.relay(id: "2", frame: frame("2"))
        while rig.host.listening?.written.isEmpty != false { await Task.yield() }
        #expect(rig.host.listening?.written == [frame("2")])
        #expect(rig.host.launches == 1)
        rig.relay.reset()
    }
}

// MARK: - The real socket and process runner, with stand-ins

/// The relay's real Unix socket, against a stand-in helper listening in a
/// temporary folder: lines are split on newlines however they arrive.
@MainActor
struct AivaHomeSocketTests {
    @Test("Lines cross the real socket whole, in both directions, however they're split")
    func lines() async throws {
        let dir = URL(fileURLWithPath: "/tmp").appendingPathComponent("lq-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("h.sock").path
        let server = try listen(at: path)
        defer { close(server) }

        #expect(AivaHomeSocket.open(dir.appendingPathComponent("missing.sock").path) == nil)
        let connection = try #require(AivaHomeSocket.open(path))
        var heard: [String] = []
        connection.onLine = { heard.append($0) }
        let peer = accept(server, nil, nil)
        defer { close(peer) }

        #expect(connection.write(#"{"type":"home","id":"1","op":"list"}"#))
        var buffer = [UInt8](repeating: 0, count: 256)
        let n = read(peer, &buffer, buffer.count)
        #expect(String(decoding: buffer[0..<max(n, 0)], as: UTF8.self) == "{\"type\":\"home\",\"id\":\"1\",\"op\":\"list\"}\n")

        for part in [#"{"type":"done","id":"1","#, #""ok":true}"# + "\n" + #"{"type":"done","id":"2"}"#, "\n"] {
            _ = part.withCString { write(peer, $0, strlen($0)) }
        }
        while heard.count < 2 { await Task.yield() }
        #expect(heard == [#"{"type":"done","id":"1","ok":true}"#, #"{"type":"done","id":"2"}"#])
        connection.close()
        #expect(!connection.write("x"))
    }

    private func listen(at path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes + [0]) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(bound == 0 && Darwin.listen(fd, 1) == 0)
        return fd
    }
}

struct AivaProcessRunnerTests {
    @Test("The runner passes its arguments as they are and collects the output, with no shell between")
    func runs() async {
        let echo = AivaProcessRunner(program: URL(fileURLWithPath: "/bin/echo"))
        let result = await echo.run(["run", "Scene $(whoami); echo x"], limit: .seconds(10))
        #expect(result?.status == 0)
        #expect(result?.output == "run Scene $(whoami); echo x\n")
    }

    @Test("A run that goes past its limit is stopped and reported as unfinished")
    func stops() async {
        let sleep = AivaProcessRunner(program: URL(fileURLWithPath: "/bin/sleep"))
        #expect(await sleep.run(["30"], limit: .milliseconds(200)) == nil)
    }

    // Stand-ins run through /bin/sh here only to misbehave on purpose.
    @Test("A run that ignores being stopped still returns", .timeLimit(.minutes(1)))
    func ignoresStop() async {
        let stubborn = AivaProcessRunner(program: URL(fileURLWithPath: "/bin/sh"))
        #expect(await stubborn.run(["-c", "trap '' TERM; sleep 10"], limit: .milliseconds(200)) == nil)
    }

    @Test("A child left holding the output doesn't hold up the answer", .timeLimit(.minutes(1)))
    func leftoverChild() async {
        let leaver = AivaProcessRunner(program: URL(fileURLWithPath: "/bin/sh"))
        let result = await leaver.run(["-c", "sleep 10 & echo done"], limit: .seconds(30))
        #expect(result?.status == 0)
        #expect(result?.output == "done\n")
    }

    @Test("Cancelling a run (the link going off) stops it at once", .timeLimit(.minutes(1)))
    func cancelled() async {
        let sleep = AivaProcessRunner(program: URL(fileURLWithPath: "/bin/sleep"))
        let run = Task { await sleep.run(["30"], limit: .seconds(30)) }
        run.cancel()
        #expect(await run.value == nil)
    }
}

/// Commands that await something are answered once and in time, and not at
/// all once the link is down.
@MainActor
struct AivaActionsTests {
    @MainActor
    private final class Rig {
        var sent: [[String: Any]] = []
        var timeUp = false
        lazy var actions = AivaActions(
            send: { [weak self] in self?.sent.append($0) },
            wait: { [weak self] _ in if self?.timeUp != true { try await Task.sleep(for: .seconds(3600)) } })
    }

    @Test("A command answers with its own answer, once")
    func answers() async {
        let rig = Rig()
        rig.actions.run("1", within: .seconds(28), late: "late") { ["type": "done", "id": "1", "ok": true] }
        while rig.sent.isEmpty { await Task.yield() }
        #expect(rig.sent.count == 1 && rig.sent[0]["ok"] as? Bool == true)
        #expect(rig.actions.count == 0)
    }

    @Test("A stalled command (an app that never opens) answers failed when its time is up; the late answer is dropped")
    func stalled() async {
        let rig = Rig()
        rig.timeUp = true
        var ended = false
        rig.actions.run("1", within: .seconds(28), late: "The app didn't open in time.") {
            try? await Task.sleep(for: .seconds(3600))
            ended = true
            return ["type": "done", "id": "1", "ok": true]
        }
        while !ended { await Task.yield() }
        #expect(rig.sent.count == 1)
        #expect(rig.sent.first?["ok"] as? Bool == false && rig.sent.first?["result"] as? String == "failed")
        #expect(rig.sent.first?["error"] as? String == "The app didn't open in time.")
    }

    @Test("Turning the link off cancels what's underway and answers nothing")
    func linkOff() async {
        let rig = Rig()
        var ended = false, sawCancel = false
        rig.actions.run("1", within: .seconds(58), late: "late") {
            try? await Task.sleep(for: .seconds(3600))
            sawCancel = Task.isCancelled
            ended = true
            return ["type": "done", "id": "1", "ok": true]
        }
        rig.actions.cancelAll()
        while !ended { await Task.yield() }
        #expect(sawCancel)
        #expect(rig.sent.isEmpty)
    }
}
