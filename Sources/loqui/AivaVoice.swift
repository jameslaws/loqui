import Accelerate
import AppKit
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

    /// Whether sentences for reply `id` will still play.
    func accepts(_ id: String) -> Bool { !closed.contains(id) }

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

/// Plays her sentences on her chosen speaker, louder than the server sends
/// them (`AivaVoiceChain`), at her own volume. Each sentence is decoded and made louder
/// off the main thread as it arrives, so the next is ready when one ends.
@MainActor
final class AivaSpeaker {
    var onDone: (String, Bool, String?) -> Void = { _, _, _ in }
    /// A sentence is about to play; returns how long to hold it first.
    var onSentence: (AivaSpeech) -> TimeInterval = { _ in 0 }
    /// She has finished: nothing playing and no reply still coming.
    var onQuiet: () -> Void = {}
    /// Whether anything shows her level (her light); without it, her audio
    /// isn't measured at all.
    var wantsLevel: () -> Bool = { false }
    /// Where she sounds. It runs only while she speaks.
    var output: AivaVoiceOutput = AivaVoiceEngine()
    /// Turns the rest of the Mac down under her, from her first sentence
    /// until she has finished.
    var ducker: AivaDucking = AivaDucker()
    /// How long the output stays ready between sentences of a reply still
    /// coming, before it lets go of the speakers.
    static let pause: Duration = .seconds(2)

    private struct Key: Hashable { let id: String, index: Int }

    private var queue = AivaSpeechQueue()
    /// Sentences on their way to playing, decoding and being made louder.
    private var sounds: [Key: Task<AivaVoiceSound?, Never>] = [:]
    /// Bumps whenever the sentence playing changes, so late work for an
    /// earlier one stands down.
    private var turn = 0
    /// The sentence playing now waits here for its sound to be ready.
    private(set) var starting: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    /// The sentence playing now, as levels read from the louder sound you hear.
    private var levels: AivaVoiceLevels?
    /// Her level is being read for the sentence playing now.
    var measuringSentence: Bool { levels != nil }
    /// The last sentence she started saying, as heard (in memory only), for
    /// Test voice when her server can't be reached.
    private(set) var lastSound: AivaVoiceSound?

    func enqueue(_ speech: AivaSpeech) {
        if !speech.audio.isEmpty, queue.accepts(speech.id) {
            let (audio, format) = (speech.audio, speech.format)
            sounds[Key(id: speech.id, index: speech.index)]?.cancel()
            sounds[Key(id: speech.id, index: speech.index)] = Task.detached(priority: .userInitiated) {
                AivaVoiceSound(audio: audio, format: format)
            }
        }
        apply(queue.enqueue(speech))
    }

    func stop(id: String) { apply(queue.stop(id: id)) }
    func interrupt() { apply(queue.interrupt()) }

    /// Her speaker and volume from Settings.
    func use(_ setting: AivaVoiceSetting) { output.use(setting) }

    /// How loud she is at the moment you hear, 0…1, for her light. Read
    /// from the louder sound itself at the point the speakers are playing.
    func level() -> Double {
        guard let levels, let heard = output.heard else { return 0 }
        return levels.level(at: heard)
    }

    /// The sentence ended or was stopped, or her light was turned off: drop
    /// its levels.
    func stopMeasuring() {
        levels = nil
    }

    private func apply(_ effects: [AivaSpeechQueue.Effect]) {
        for effect in effects {
            switch effect {
            case .play(let speech): play(speech)
            case .halt: halt()
            case .done(let id, let ok, let error):
                for (key, task) in sounds where key.id == id { task.cancel(); sounds[key] = nil }
                voiceKeyLog("Aiva: done \(id) ok:\(ok)")
                onDone(id, ok, error)
            }
        }
        if queue.isQuiet {
            // Nothing left to say: let go of the speakers now.
            closing?.cancel(); closing = nil
            output.close()
            ducker.release()
            // A reply closing with nothing left to say means she has finished.
            if effects.contains(where: { if case .done = $0 { true } else { false } }) { onQuiet() }
        } else if queue.playing == nil, closing == nil {
            // Waiting on the server for her next sentence.
            closing = Task { [weak self] in
                try? await Task.sleep(for: Self.pause)
                guard let self, !Task.isCancelled, self.queue.playing == nil else { return }
                self.closing = nil
                self.output.close()
                self.ducker.release()
            }
        }
    }

    private func play(_ speech: AivaSpeech) {
        closing?.cancel(); closing = nil
        halt()
        let key = Key(id: speech.id, index: speech.index)
        let (audio, format) = (speech.audio, speech.format)
        let sound = sounds.removeValue(forKey: key)
            ?? Task.detached(priority: .userInitiated) { AivaVoiceSound(audio: audio, format: format) }
        let mine = turn
        starting = Task { [weak self] in
            let ready = await sound.value
            guard let self, self.turn == mine, !Task.isCancelled else { return }
            self.starting = nil
            self.start(speech, ready)
        }
    }

    private func start(_ speech: AivaSpeech, _ sound: AivaVoiceSound?) {
        guard let sound else {
            voiceKeyLog("Aiva: couldn't read sentence \(speech.index) (\(speech.format))")
            apply(queue.finished(ok: false, error: "couldn't read the audio"))
            return
        }
        lastSound = sound
        if wantsLevel() { levels = AivaVoiceLevels(sound) }
        let hold = onSentence(speech)
        let mine = turn
        let started = output.play(sound, after: hold) { [weak self] ok in
            guard let self, self.turn == mine else { return }
            self.levels = nil
            self.apply(self.queue.finished(ok: ok, error: ok ? nil : "playback stopped"))
        }
        if started {
            ducker.duck()
        } else {
            levels = nil
            apply(queue.finished(ok: false, error: "couldn't play the audio"))
        }
    }

    /// Silence the sentence playing now, or the one about to.
    private func halt() {
        turn += 1
        starting?.cancel()
        starting = nil
        output.stop()
        levels = nil
    }
}

/// How loud her voice is through one sentence, every 20 ms, read from the
/// louder sound that plays. Each sentence is judged against its own loud
/// parts, so the light pulses with her words at any volume.
struct AivaVoiceLevels: Equatable, Sendable {
    static let step: TimeInterval = 0.02
    /// The span from silence to her loud parts, in decibels.
    static let range = 24.0

    let levels: [Double]

    /// From each 20 ms window's loudness in decibels.
    init(loudness db: [Double]) {
        let voiced = db.filter { $0 > -60 }.sorted()
        guard !voiced.isEmpty else { levels = db.map { _ in 0 }; return }
        // Her loud parts: the 90th percentile, so one sharp sound doesn't set it.
        let loud = voiced[min(voiced.count - 1, Int(Double(voiced.count) * 0.9))]
        levels = db.map { min(1, max(0, ($0 - (loud - Self.range)) / Self.range)) }
    }

    /// From the samples, mixed to one channel.
    init(rate: Double, channels: [[Float]]) {
        let count = channels.first?.count ?? 0
        var mono = [Float](repeating: 0, count: count)
        for channel in channels { mono = vDSP.add(mono, channel) }
        if channels.count > 1 { mono = vDSP.divide(mono, Float(channels.count)) }
        let window = max(1, Int(rate * Self.step))
        let db = stride(from: 0, to: count, by: window).map { start -> Double in
            let part = mono[start..<min(count, start + window)]
            return 10 * log10(max(Double(vDSP.meanSquare(part)), 1e-10))
        }
        self.init(loudness: db)
    }

    init(_ sound: AivaVoiceSound) { self.init(rate: sound.rate, channels: sound.channels) }

    /// The level `time` seconds into the sentence; 0 before and after it.
    func level(at time: TimeInterval) -> Double {
        let x = time / Self.step
        guard x >= 0, !levels.isEmpty else { return 0 }
        let i = Int(x)
        guard i < levels.count else { return 0 }
        let next = i + 1 < levels.count ? levels[i + 1] : levels[i]
        return levels[i] + (next - levels[i]) * (x - Double(i))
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
                       fileManager: FileManager = .default) -> Result<Target, AivaRefusal> {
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

struct AivaRefusal: Error, Equatable {
    let reason: String
    init(_ reason: String) { self.reason = reason }
}
