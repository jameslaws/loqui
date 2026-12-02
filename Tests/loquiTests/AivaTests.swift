import AppKit
import CryptoKit
import Foundation
import Testing
@testable import loqui

/// Part D of the plan "Aiva, your assistant": the Aiva key (KEY-01 to KEY-03)
/// and the Mac half of where she speaks (SPEAK), against `assistant@1`.
struct AivaKeyTests {
    private let f1: Int64 = 122, f2: Int64 = 120, f5: Int64 = 96
    private let dictation = HotShortcut(keyCode: 96, modifiers: 0)   // F5, as on James's Mac
    private let fn = CGEventFlags.maskSecondaryFn                    // bare function keys carry fn

    @Test("KEY-01: F1 goes to Aiva, not the cursor")
    func f1GoesToAiva() {
        #expect(VoiceRoute.forKeyDown(keyCode: f1, flags: fn, dictation: dictation,
                                      aiva: .aivaDefault, aivaOn: true) == .aiva)
    }

    @Test("KEY-02: F5 still types")
    func f5StillTypes() {
        #expect(VoiceRoute.forKeyDown(keyCode: f5, flags: fn, dictation: dictation,
                                      aiva: .aivaDefault, aivaOn: true) == .paste)
    }

    @Test("KEY-03: a changed key sends to her, and F1 goes back to its normal job")
    func changedKey() {
        let f2Key = HotShortcut(keyCode: f2, modifiers: 0)
        #expect(VoiceRoute.forKeyDown(keyCode: f2, flags: fn, dictation: dictation,
                                      aiva: f2Key, aivaOn: true) == .aiva)
        #expect(VoiceRoute.forKeyDown(keyCode: f1, flags: fn, dictation: dictation,
                                      aiva: f2Key, aivaOn: true) == nil)
    }

    @Test("With the Aiva link off, F1 keeps its normal job")
    func offByDefault() {
        #expect(VoiceRoute.forKeyDown(keyCode: f1, flags: fn, dictation: dictation,
                                      aiva: .aivaDefault, aivaOn: false) == nil)
    }

    @Test("Settings won't give both jobs one key, with or without fn")
    func sameKey() {
        let fnF5 = HotShortcut(keyCode: f5, modifiers: NSEvent.ModifierFlags.function.rawValue)
        #expect(fnF5.sameKey(as: dictation))
        #expect(!HotShortcut.aivaDefault.sameKey(as: dictation))
    }

    @Test("A held modifier means it isn't the Aiva key")
    func exactModifiers() {
        #expect(VoiceRoute.forKeyDown(keyCode: f1, flags: [fn, .maskShift], dictation: dictation,
                                      aiva: .aivaDefault, aivaOn: true) == nil)
    }
}

/// F1 presses like F5: tap to start and tap to send, or hold and let go. The
/// machine is driven with real key edges. The recorder keeps the real
/// `VoiceRecordingState` bookkeeping and stands in only for the microphone,
/// which can be refused or slow to start.
@MainActor
struct AivaKeyGestureTests {
    private let f1: Int64 = 122, f5: Int64 = 96

    private final class Recorder: VoiceRecorder {
        var micAllowed = true
        var micSlow = false             // the mic stays "starting" until `micUp()`
        var delivered: [VoiceDelivery] = []
        private var state = VoiceRecordingState()

        var recordingActive: Bool { state.active }

        func startRecording(_ route: VoiceRoute) {
            guard state.start(route) else { return }
            if !micSlow { micUp() }
        }

        func micUp() {
            if let stop = state.began(micAllowed) { delivered.append(stop.delivery) }
        }

        func stopRecording(reason: String, stoppedBy: VoiceRoute?) {
            if let stop = state.stop(reason: reason, stoppedBy: stoppedBy) { delivered.append(stop.delivery) }
        }
    }

    private let recorder = Recorder()
    private let machine: VoiceKeyGestureMachine

    init() { machine = VoiceKeyGestureMachine(recorder: recorder) }

    private func route(_ key: Int64) -> VoiceRoute { key == f1 ? .aiva : .paste }

    private func tap(_ key: Int64) {
        machine.keyDown(route(key), keyCode: key)
        #expect(machine.expectsKeyUp(key))
        machine.keyUp()
    }

    private func hold(_ key: Int64) {
        machine.keyDown(route(key), keyCode: key)
        machine.holdThresholdPassed()
        machine.keyUp()
    }

    /// The four plain sequences, each from a clean start.
    private func plainSequencesWork() {
        tap(f1); #expect(recorder.recordingActive)    // a tap leaves it listening
        tap(f1); #expect(recorder.delivered.last == .aiva)
        hold(f1); #expect(recorder.delivered.last == .aiva)
        tap(f5); #expect(recorder.recordingActive)
        tap(f5); #expect(recorder.delivered.last == .paste)
        hold(f5); #expect(recorder.delivered.last == .paste)
        #expect(!recorder.recordingActive)
    }

    @Test("F1 tap and tap again sends to Aiva; F1 hold and let go sends to Aiva; F5 does both and types")
    func sameGesturesBothKeys() {
        plainSequencesWork()
        #expect(recorder.delivered == [.aiva, .aiva, .paste, .paste])
    }

    @Test("F1 tap, then F5: stops, sends nothing to Aiva and types nothing; the words wait on the clipboard")
    func aivaThenDictationKey() {
        tap(f1)
        tap(f5)
        #expect(recorder.delivered == [.clipboard])
        #expect(!recorder.recordingActive)
        tap(f5); tap(f5)                               // the next dictation is normal
        #expect(recorder.delivered.last == .paste)
    }

    @Test("F5 tap, then F1: dictation never goes to Aiva; the words wait on the clipboard")
    func dictationThenAivaKey() {
        tap(f5)
        tap(f1)
        #expect(recorder.delivered == [.clipboard])
        tap(f1); tap(f1)                               // the next Aiva message is normal
        #expect(recorder.delivered.last == .aiva)
    }

    @Test("While one key is held, pressing the other does nothing; letting go sends where it started")
    func otherKeyWhileHeld() {
        machine.keyDown(.aiva, keyCode: f1)
        machine.holdThresholdPassed()
        machine.keyDown(.paste, keyCode: f5)
        #expect(!machine.expectsKeyUp(f5))
        machine.keyUp()
        #expect(recorder.delivered == [.aiva])
    }

    @Test("After the microphone is refused, neither key is stuck, and every sequence works once it's back")
    func afterMicRefused() {
        recorder.micAllowed = false
        tap(f1); tap(f5); hold(f1); hold(f5)
        #expect(recorder.delivered.isEmpty)
        #expect(!recorder.recordingActive)
        recorder.micAllowed = true
        plainSequencesWork()
        tap(f1); tap(f5); tap(f5); tap(f1)
        #expect(recorder.delivered.suffix(2) == [.clipboard, .clipboard])
    }

    @Test("While the mic is still starting, the first stop decides: F1, F5, F1 never sends to Aiva")
    func slowMicFirstStopDecides() {
        recorder.micSlow = true
        tap(f1); tap(f5); tap(f1)
        #expect(recorder.delivered.isEmpty)            // nothing happens until the mic is up
        recorder.micUp()
        #expect(recorder.delivered == [.clipboard])
        #expect(!recorder.recordingActive)

        tap(f1); tap(f1); tap(f5)                      // started and ended by F1: sent, whatever comes next
        recorder.micUp()
        #expect(recorder.delivered.last == .aiva)

        tap(f5); tap(f1); tap(f5)
        recorder.micUp()
        #expect(recorder.delivered.last == .clipboard)
        recorder.micSlow = false
        plainSequencesWork()
    }

    @Test("A forgotten Aiva recording that stops on silence is not sent; dictation still types")
    func watchdogNeverSends() {
        #expect(VoiceDelivery.after(started: .aiva, stoppedBy: nil) == .clipboard)
        #expect(VoiceDelivery.after(started: .paste, stoppedBy: nil) == .paste)
    }

    @Test("After the key listener is cut mid-hold (a lost key-up), the next press of either key stops safely")
    func afterLostKeyUp() {
        machine.keyDown(.aiva, keyCode: f1)
        machine.holdThresholdPassed()
        machine.reset()                                // the listener came back; F1's key-up was lost
        #expect(!machine.expectsKeyUp(f1))
        tap(f5)
        #expect(recorder.delivered == [.clipboard])

        machine.keyDown(.paste, keyCode: f5)
        machine.reset()
        tap(f5)
        #expect(recorder.delivered.last == .paste)
        plainSequencesWork()
    }
}

struct AivaSigningTests {
    /// A fixed key, so the id can be checked against the server's own
    /// `key_id_from_pem` (worked out with the same Python library it uses).
    private let key = AivaDeviceKey(software: try! P256.Signing.PrivateKey(rawRepresentation: Data(1...32)))

    @Test("This Mac's key id is the one the server files it under")
    func keyId() {
        #expect(key.keyId == "f1d59449b727165d")
        #expect(key.publicKeyPEM.hasPrefix("-----BEGIN PUBLIC KEY-----\n"))
    }

    @Test("A request token is ES256, bound to method and path, and valid 60 seconds")
    func token() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let token = try key.token(method: "post", path: "/api/assistant/messages", now: now)
        let parts = token.split(separator: ".").map(String.init)
        #expect(parts.count == 3)
        let header = try json(parts[0]), claims = try json(parts[1])
        #expect(header["alg"] as? String == "ES256")
        #expect(header["kid"] as? String == key.keyId)
        #expect(claims["method"] as? String == "POST")
        #expect(claims["path"] as? String == "/api/assistant/messages")
        #expect(claims["iat"] as? Int == 1_800_000_000)
        #expect(claims["exp"] as? Int == 1_800_000_060)
        #expect((claims["nonce"] as? String)?.isEmpty == false)
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: base64url(parts[2]))
        #expect(key.publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)))
    }

    @Test("Server addresses: a bare name gets http, anything but a plain address is refused")
    func addresses() {
        #expect(AivaSettings.normalize(" my-server:5060/ ")?.absoluteString == "http://my-server:5060")
        #expect(AivaSettings.normalize("https://example.org")?.absoluteString == "https://example.org")
        #expect(AivaSettings.normalize("") == nil)
        #expect(AivaSettings.normalize("ftp://example.org") == nil)
        #expect(AivaSettings.normalize("http://example.org/api") == nil)
    }

    private func base64url(_ text: String) -> Data {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)!
    }

    private func json(_ part: String) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: base64url(part)) as! [String: Any]
    }
}

struct AivaLinkTests {
    @Test("SPEAK: the server's frames are read as assistant@1 says")
    func commands() {
        let audio = Data([1, 2, 3]).base64EncodedString()
        #expect(AivaLinkCommand.parse(#"{"type":"speak","id":"cmd-1","message_id":990,"index":0,"last":false,"text":"Hi.","format":"aac","audio":"\#(audio)"}"#)
                == .speak(AivaSpeech(id: "cmd-1", index: 0, last: false, text: "Hi.", format: "aac", audio: Data([1, 2, 3]))))
        #expect(AivaLinkCommand.parse(#"{"type":"stop","id":"cmd-1"}"#) == .stop(id: "cmd-1"))
        #expect(AivaLinkCommand.parse(#"{"type":"open","id":"cmd-2","message_id":990,"url":"https://example.org/x"}"#)
                == .open(id: "cmd-2", url: "https://example.org/x", path: nil))
        #expect(AivaLinkCommand.parse(#"{"type":"open","id":"cmd-3","path":"~/Downloads/a.pdf"}"#)
                == .open(id: "cmd-3", url: nil, path: "~/Downloads/a.pdf"))
        #expect(AivaLinkCommand.parse(#"{"type":"ping"}"#) == .ping)
        #expect(AivaLinkCommand.parse(#"{"type":"welcome","presence_every":30}"#) == .welcome(presenceEvery: 30))
        #expect(AivaLinkCommand.parse(#"{"type":"something_new"}"#) == nil)
        #expect(AivaLinkCommand.parse("not json") == nil)
    }

    @Test("SPEAK: presence carries exactly the facts the server decides on")
    func presenceFrame() {
        let frame = AivaPresence(idleSeconds: 42, volume: 0.6).frame(at: Date(timeIntervalSince1970: 0))
        #expect(Set(frame.keys) == ["type", "at", "awake", "locked", "screensaver", "idle_seconds", "muted",
                                    "volume", "zoom_meeting", "zencastr_tab", "mic_in_use"])
        #expect(frame["type"] as? String == "presence")
        #expect(frame["at"] as? String == "1970-01-01T00:00:00Z")
        #expect(frame["idle_seconds"] as? Int == 42)
        #expect(AivaLinkFrame.hello(version: "1.0", can: [])["device"] as? String == "macbook")
    }

    @Test("SPEAK: presence goes out on a real change, not on every idle second")
    func presenceChanges() {
        let base = AivaPresence(idleSeconds: 10)
        #expect(!AivaPresence(idleSeconds: 13).differs(from: base))
        #expect(AivaPresence(idleSeconds: 2, muted: true).differs(from: base))
        #expect(AivaPresence(locked: true, idleSeconds: 10).differs(from: base))
        #expect(AivaPresence(idleSeconds: 1).differs(from: AivaPresence(idleSeconds: 400)))   // back at the Mac
    }

    @Test("SPEAK-03: a zencastr.com tab is found among the browser's tabs")
    func zencastr() {
        #expect(AivaBrowserTabs.hasZencastr("https://example.org/, https://app.zencastr.com/studio/x\n"))
        #expect(AivaBrowserTabs.hasZencastr("https://zencastr.com/"))
        #expect(!AivaBrowserTabs.hasZencastr("https://example.org/zencastr.com, https://notzencastr.com/"))
        #expect(!AivaBrowserTabs.hasZencastr(""))
    }
}

struct AivaSpeechQueueTests {
    private func s(_ id: String, _ index: Int, last: Bool = false) -> AivaSpeech {
        AivaSpeech(id: id, index: index, last: last, text: "", format: "aac", audio: Data([1]))
    }

    @Test("SPEAK-07: her sentences play back to back as they arrive, then one done")
    func order() {
        var q = AivaSpeechQueue()
        #expect(q.enqueue(s("a", 0)) == [.play(s("a", 0))])          // the first plays at once
        #expect(q.enqueue(s("a", 1)) == [])
        #expect(q.enqueue(s("a", 2, last: true)) == [])
        #expect(q.finished(ok: true) == [.play(s("a", 1))])
        #expect(q.finished(ok: true) == [.play(s("a", 2, last: true))])
        #expect(q.finished(ok: true) == [.done(id: "a", ok: true, error: nil)])
    }

    @Test("SPEAK: stop drops that reply now and says so once")
    func stop() {
        var q = AivaSpeechQueue()
        _ = q.enqueue(s("a", 0)); _ = q.enqueue(s("a", 1)); _ = q.enqueue(s("b", 0, last: true))
        #expect(q.stop(id: "a") == [.halt, .done(id: "a", ok: false, error: "stopped"), .play(s("b", 0, last: true))])
        #expect(q.enqueue(s("a", 2, last: true)) == [])               // late frames of a stopped reply
        #expect(q.stop(id: "a") == [])
    }

    @Test("SPEAK: a sentence that won't play ends its reply as failed")
    func failure() {
        var q = AivaSpeechQueue()
        _ = q.enqueue(s("a", 0)); _ = q.enqueue(s("a", 1, last: true))
        #expect(q.finished(ok: false, error: "bad audio") == [.done(id: "a", ok: false, error: "bad audio")])
        #expect(q.playing == nil)
    }

    @Test("She stops talking when you start")
    func interrupt() {
        var q = AivaSpeechQueue()
        _ = q.enqueue(s("a", 0)); _ = q.enqueue(s("b", 0))
        #expect(q.interrupt() == [.halt, .done(id: "a", ok: false, error: "interrupted"),
                                  .done(id: "b", ok: false, error: "interrupted")])
        #expect(q.interrupt() == [])
    }
}

struct AivaOpenerTests {
    private let home: URL = {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loqui-open-\(UUID().uuidString)")
        let downloads = dir.appendingPathComponent("Downloads")
        try! FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        for name in ["Angela.pdf", "run.command", "Tool"] {
            FileManager.default.createFile(atPath: downloads.appendingPathComponent(name).path, contents: Data("x".utf8))
        }
        try! FileManager.default.setAttributes([.posixPermissions: 0o755],
                                               ofItemAtPath: downloads.appendingPathComponent("Tool").path)
        try! FileManager.default.createDirectory(at: downloads.appendingPathComponent("Thing.app"),
                                                 withIntermediateDirectories: true)
        return dir
    }()

    private func refused(url: String? = nil, path: String? = nil) -> Bool {
        if case .failure = AivaOpener.target(url: url, path: path, home: home) { return true }
        return false
    }

    @Test("SPEAK-06: a web address opens in the browser")
    func web() {
        #expect(AivaOpener.target(url: "https://example.org/research", path: nil, home: home)
                == .success(.web(URL(string: "https://example.org/research")!)))
        #expect(refused(url: "file:///etc/passwd"))
        #expect(refused(url: "javascript:alert(1)"))
        #expect(refused(url: "x-apple.systempreferences:"))
    }

    @Test("SPEAK-06: a file in Downloads opens in its usual app")
    func file() {
        #expect(AivaOpener.target(url: nil, path: "~/Downloads/Angela.pdf", home: home)
                == .success(.file(home.appendingPathComponent("Downloads/Angela.pdf").standardizedFileURL)))
        #expect(refused(path: "~/Downloads/Missing.pdf"))
        #expect(refused(path: "Downloads/Angela.pdf"))
    }

    @Test("Apps and scripts are never opened from a link")
    func noCode() {
        #expect(refused(path: "~/Downloads/Thing.app"))
        #expect(refused(path: "~/Downloads/run.command"))
        #expect(refused(path: "~/Downloads/Tool"))
    }

    @Test("A file whose name hides an app (a symlink or an alias) isn't opened")
    func disguised() throws {
        let downloads = home.appendingPathComponent("Downloads")
        let link = downloads.appendingPathComponent("report.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: downloads.appendingPathComponent("Thing.app"))
        #expect(refused(path: "~/Downloads/report.pdf"))

        let alias = downloads.appendingPathComponent("notes.pdf")
        let bookmark = try downloads.appendingPathComponent("run.command")
            .bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
        try URL.writeBookmarkData(bookmark, to: alias)
        #expect(refused(path: "~/Downloads/notes.pdf"))

        // A symlink to a real document still opens, as the document.
        let doc = downloads.appendingPathComponent("latest.pdf")
        try FileManager.default.createSymbolicLink(at: doc, withDestinationURL: downloads.appendingPathComponent("Angela.pdf"))
        #expect(AivaOpener.target(url: nil, path: "~/Downloads/latest.pdf", home: home)
                == .success(.file(downloads.appendingPathComponent("Angela.pdf").resolvingSymlinksInPath())))
    }
}
