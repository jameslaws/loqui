import AppKit
import AVFoundation
import UniformTypeIdentifiers

// MARK: - Her voice, sentence by sentence

/// The order rules for her sentences, apart from the audio: sentences play
/// back to back as they arrive; each reply (`id`) gets exactly one `done`,
/// after its last sentence plays, or when it fails or is stopped. Frames that
/// arrive for a reply already done are dropped.
struct AivaSpeechQueue {
    enum Effect: Equatable {
        case play(AivaSpeech)
        case halt                                       // stop the sound playing now
        case done(id: String, ok: Bool, error: String?)
    }

    private(set) var playing: AivaSpeech?
    private var waiting: [AivaSpeech] = []
    private var closed: Set<String> = []
    private var started: [String] = []

    /// Nothing playing, nothing waiting, and no reply still coming: she has
    /// finished. A gap between a streamed reply's sentences isn't quiet.
    var isQuiet: Bool { playing == nil && waiting.isEmpty && started.isEmpty }

    mutating func enqueue(_ speech: AivaSpeech) -> [Effect] {
        guard !closed.contains(speech.id) else { return [] }
        if !started.contains(speech.id) { started.append(speech.id) }
        waiting.append(speech)
        return next()
    }

    /// The sentence playing now has ended.
    mutating func finished(ok: Bool, error: String? = nil) -> [Effect] {
        guard let current = playing else { return [] }
        playing = nil
        var effects: [Effect] = []
        if !ok {
            waiting.removeAll { $0.id == current.id }
            effects += close(current.id, ok: false, error: error ?? "couldn't play it")
        } else if current.last {
            effects += close(current.id, ok: true, error: nil)
        }
        return effects + next()
    }

    /// The server's `stop`: drop that reply now.
    mutating func stop(id: String) -> [Effect] {
        waiting.removeAll { $0.id == id }
        var effects: [Effect] = []
        if playing?.id == id {
            playing = nil
            effects.append(.halt)
        }
        effects += close(id, ok: false, error: "stopped")
        return playing == nil ? effects + next() : effects
    }

    /// Someone started talking to the Mac (or the link went down): silence
    /// everything, and end each reply in flight.
    mutating func interrupt() -> [Effect] {
        var effects: [Effect] = playing == nil ? [] : [.halt]
        // A streamed reply remains in flight during gaps between sentences.
        let ids = started
        playing = nil
        waiting = []
        for id in ids { effects += close(id, ok: false, error: "interrupted") }
        return effects
    }

    private mutating func next() -> [Effect] {
        guard playing == nil else { return [] }
        var effects: [Effect] = []
        while !waiting.isEmpty {
            let speech = waiting.removeFirst()
            guard !closed.contains(speech.id) else { continue }
            // The server closes a streamed reply with an empty end marker.
            // It reaches here only after the preceding audio has finished.
            if speech.last && speech.audio.isEmpty {
                effects += close(speech.id, ok: true, error: nil)
                continue
            }
            playing = speech
            return effects + [.play(speech)]
        }
        return effects
    }

    private mutating func close(_ id: String, ok: Bool, error: String?) -> [Effect] {
        started.removeAll { $0 == id }
        return closed.insert(id).inserted ? [.done(id: id, ok: ok, error: error)] : []
    }
}

/// Plays her sentences through the Mac's speakers.
@MainActor
final class AivaSpeaker: NSObject, AVAudioPlayerDelegate {
    var onDone: (String, Bool, String?) -> Void = { _, _, _ in }
    /// A sentence is about to play; returns how long to hold it first.
    var onSentence: (AivaSpeech) -> TimeInterval = { _ in 0 }
    /// She has finished: nothing playing and no reply still coming.
    var onQuiet: () -> Void = {}

    private var queue = AivaSpeechQueue()
    private var player: AVAudioPlayer?

    func enqueue(_ speech: AivaSpeech) { apply(queue.enqueue(speech)) }
    func stop(id: String) { apply(queue.stop(id: id)) }
    func interrupt() { apply(queue.interrupt()) }

    /// How loud she is right now, 0…1, for her light.
    func level() -> Double {
        guard let player, player.isPlaying else { return 0 }
        player.updateMeters()
        let db = Double(player.averagePower(forChannel: 0))   // about -50 (quiet) to 0 (loudest)
        return min(1, max(0, (db + 42) / 36))
    }

    private func apply(_ effects: [AivaSpeechQueue.Effect]) {
        // A reply closing with nothing left to say means she has finished.
        defer { if queue.isQuiet, effects.contains(where: { if case .done = $0 { true } else { false } }) { onQuiet() } }
        for effect in effects {
            switch effect {
            case .play(let speech): play(speech)
            case .halt: player?.stop(); player = nil
            case .done(let id, let ok, let error):
                voiceKeyLog("Aiva: done \(id) ok:\(ok)")
                onDone(id, ok, error)
            }
        }
    }

    private func play(_ speech: AivaSpeech) {
        let hint: String? = switch speech.format {
        case "aac": "public.aac-audio"        // ADTS, as the server's TTS sends it
        case "mp3": AVFileType.mp3.rawValue
        case "wav": AVFileType.wav.rawValue
        default: nil
        }
        guard let next = try? AVAudioPlayer(data: speech.audio, fileTypeHint: hint) else {
            voiceKeyLog("Aiva: couldn't read sentence \(speech.index) (\(speech.format))")
            player = nil
            apply(queue.finished(ok: false, error: "couldn't read the audio"))
            return
        }
        next.delegate = self
        next.isMeteringEnabled = true
        player = next
        let hold = onSentence(speech)
        if !(hold > 0 ? next.play(atTime: next.deviceCurrentTime + hold) : next.play()) {
            player = nil
            apply(queue.finished(ok: false, error: "couldn't play the audio"))
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ finished: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(finished)
        Task { @MainActor in
            guard let player = self.player, ObjectIdentifier(player) == id else { return }
            self.player = nil
            self.apply(self.queue.finished(ok: flag, error: flag ? nil : "playback stopped"))
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ failed: AVAudioPlayer, error: Error?) {
        let id = ObjectIdentifier(failed)
        Task { @MainActor in
            guard let player = self.player, ObjectIdentifier(player) == id else { return }
            self.player = nil
            self.apply(self.queue.finished(ok: false, error: "couldn't decode the audio"))
        }
    }
}

// MARK: - Opening things on screen

/// The server's `open`: a web address in the default browser, or a file on
/// this Mac in the app it normally opens in. Loqui never opens an app, a
/// script or an installer this way, whatever it's asked.
enum AivaOpener {
    enum Target: Equatable { case web(URL), file(URL) }

    /// Never opened from a link: things that run code when opened.
    private static let refusedTypes: [UTType] = [.application, .applicationBundle, .executable, .script]
    private static let refusedExtensions: Set<String> = [
        "app", "command", "tool", "terminal", "workflow", "action", "pkg", "mpkg",
        "scpt", "scptd", "applescript", "prefpane", "kext", "plugin", "bundle", "shortcut",
    ]

    /// What `open` would open, or the one-line reason it won't.
    static func target(url: String?, path: String?, home: URL,
                       fileManager: FileManager = .default) -> Result<Target, AivaOpenRefusal> {
        if let url {
            guard let parsed = URL(string: url), let scheme = parsed.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", parsed.host != nil
            else { return .failure(.init("only web addresses open in the browser")) }
            return .success(.web(parsed))
        }
        guard let path, !path.isEmpty else { return .failure(.init("nothing to open")) }
        let expanded: String
        if path == "~" { expanded = home.path }
        else if path.hasPrefix("~/") { expanded = home.appendingPathComponent(String(path.dropFirst(2))).path }
        else if path.hasPrefix("/") { expanded = path }
        else { return .failure(.init("the path must start with / or ~")) }
        let named = URL(fileURLWithPath: expanded).standardizedFileURL
        guard fileManager.fileExists(atPath: named.path) else {
            return .failure(.init("there's no file at \(path)"))
        }
        // Judge, and open, what the name really points at: a symlink or a
        // Finder alias called report.pdf can lead to an app.
        guard let file = resolved(named) else { return .failure(.init("couldn't follow \(path)")) }
        var isFolder: ObjCBool = false
        guard fileManager.fileExists(atPath: file.path, isDirectory: &isFolder) else {
            return .failure(.init("there's no file at \(path)"))
        }
        if (try? file.resourceValues(forKeys: [.isApplicationKey]))?.isApplication == true {
            return .failure(.init("Loqui doesn't open apps or scripts"))
        }
        let ext = file.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        let runsCode = refusedExtensions.contains(ext)
            || (type.map { t in refusedTypes.contains { t.conforms(to: $0) } } ?? false)
            || (!isFolder.boolValue && ext.isEmpty && fileManager.isExecutableFile(atPath: file.path))
        if runsCode { return .failure(.init("Loqui doesn't open apps or scripts")) }
        return .success(.file(file))
    }

    /// Follow Finder aliases and symlinks (in the file and the folders above
    /// it) to the real thing. A chain longer than 8 is refused.
    private static func resolved(_ url: URL) -> URL? {
        var current = url.resolvingSymlinksInPath()
        for _ in 0..<8 {
            let isAlias = (try? current.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile == true
            guard isAlias else { return current }
            guard let next = try? URL(resolvingAliasFileAt: current, options: [.withoutUI, .withoutMounting])
            else { return nil }
            current = next.resolvingSymlinksInPath()
        }
        return nil
    }

    /// Open it. Returns nil when it opened, or why it didn't.
    @MainActor
    static func open(url: String?, path: String?) -> String? {
        switch target(url: url, path: path, home: FileManager.default.homeDirectoryForCurrentUser) {
        case .failure(let refusal):
            voiceKeyLog("Aiva open refused: \(refusal.reason)")
            return refusal.reason
        case .success(.web(let address)):
            return NSWorkspace.shared.open(address) ? nil : "the browser didn't open it"
        case .success(.file(let file)):
            return NSWorkspace.shared.open(file) ? nil : "no app opened \(file.lastPathComponent)"
        }
    }
}

struct AivaOpenRefusal: Error, Equatable {
    let reason: String
    init(_ reason: String) { self.reason = reason }
}
