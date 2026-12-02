import AppKit
import AudioToolbox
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
    /// Whether anything shows her level (her light); without it, her audio
    /// isn't measured at all.
    var wantsLevel: () -> Bool = { false }
    /// Starts a sentence playing, after `hold` seconds; false when it can't.
    var startPlaying: (AVAudioPlayer, TimeInterval) -> Bool = { player, hold in
        hold > 0 ? player.play(atTime: player.deviceCurrentTime + hold) : player.play()
    }

    private var queue = AivaSpeechQueue()
    private var player: AVAudioPlayer?
    /// The sentence playing now, as levels read from its audio, and how long
    /// the sound takes from the player to the speakers.
    private var levels: AivaVoiceLevels?
    private var measuring: Task<Void, Never>?
    /// Her level is being read, or has been, for the sentence playing now.
    var measuringSentence: Bool { measuring != nil }
    private var outputDelay: TimeInterval = 0

    func enqueue(_ speech: AivaSpeech) { apply(queue.enqueue(speech)) }
    func stop(id: String) { apply(queue.stop(id: id)) }
    func interrupt() { apply(queue.interrupt()) }

    /// How loud she is at the moment you hear, 0…1, for her light. Read
    /// from the sentence's own audio at the point the speakers are playing.
    func level() -> Double {
        guard let player, player.isPlaying, let levels else { return 0 }
        return levels.level(at: player.currentTime - outputDelay)
    }

    private func apply(_ effects: [AivaSpeechQueue.Effect]) {
        // A reply closing with nothing left to say means she has finished.
        defer { if queue.isQuiet, effects.contains(where: { if case .done = $0 { true } else { false } }) { onQuiet() } }
        for effect in effects {
            switch effect {
            case .play(let speech): play(speech)
            case .halt: player?.stop(); player = nil; stopMeasuring()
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
        player = next
        stopMeasuring()
        if wantsLevel() {
            outputDelay = AivaSystem.outputLatency()
            // Read her loudness off the main thread; it's ready a few
            // milliseconds into the sentence.
            let audio = speech.audio, format = speech.format
            measuring = Task.detached(priority: .userInitiated) {
                let read = AivaVoiceLevels(audio: audio, format: format)
                await MainActor.run { [weak self] in
                    if let self, self.player === next, !Task.isCancelled { self.levels = read }
                }
            }
        }
        let hold = onSentence(speech)
        if !startPlaying(next, hold) {
            player = nil
            stopMeasuring()
            apply(queue.finished(ok: false, error: "couldn't play the audio"))
        }
    }

    /// The sentence ended or was stopped, or her light was turned off: drop
    /// its levels and any reading still under way.
    func stopMeasuring() {
        measuring?.cancel()
        measuring = nil
        levels = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ finished: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(finished)
        Task { @MainActor in
            guard let player = self.player, ObjectIdentifier(player) == id else { return }
            self.player = nil
            self.stopMeasuring()
            self.apply(self.queue.finished(ok: flag, error: flag ? nil : "playback stopped"))
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ failed: AVAudioPlayer, error: Error?) {
        let id = ObjectIdentifier(failed)
        Task { @MainActor in
            guard let player = self.player, ObjectIdentifier(player) == id else { return }
            self.player = nil
            self.stopMeasuring()
            self.apply(self.queue.finished(ok: false, error: "couldn't decode the audio"))
        }
    }
}

/// How loud her voice is through one sentence, every 20 ms, read once from
/// its audio. Each sentence is judged against its own loud parts, so she
/// pulses the same whether the server sends her voice quiet or loud.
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

    /// Decodes the sentence's audio; nil when it can't be read.
    init?(audio: Data, format: String) {
        guard let db = Self.loudness(audio, hint: Self.fileType(format)) else { return nil }
        self.init(loudness: db)
    }

    /// The level `time` seconds into the sentence; 0 before and after it.
    func level(at time: TimeInterval) -> Double {
        let x = time / Self.step
        guard x >= 0, !levels.isEmpty else { return 0 }
        let i = Int(x)
        guard i < levels.count else { return 0 }
        let next = i + 1 < levels.count ? levels[i + 1] : levels[i]
        return levels[i] + (next - levels[i]) * (x - Double(i))
    }

    private static func fileType(_ format: String) -> AudioFileTypeID {
        switch format {
        case "aac": kAudioFileAAC_ADTSType
        case "mp3": kAudioFileMP3Type
        case "wav": kAudioFileWAVEType
        default: 0
        }
    }

    /// The audio, decoded in memory to one channel, as decibels per window.
    private static func loudness(_ audio: Data, hint: AudioFileTypeID) -> [Double]? {
        let source = Unmanaged.passRetained(AudioBytes(audio))
        defer { source.release() }
        var file: AudioFileID?
        guard AudioFileOpenWithCallbacks(source.toOpaque(), { client, position, size, buffer, actual in
            let bytes = Unmanaged<AudioBytes>.fromOpaque(client).takeUnretainedValue().data
            let start = Int(position), count = max(0, min(Int(size), bytes.count - start))
            if count > 0 {
                let from = bytes.index(bytes.startIndex, offsetBy: start)
                bytes.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), from: from..<(from + count))
            }
            actual.pointee = UInt32(count)
            return noErr
        }, nil, { client in
            Int64(Unmanaged<AudioBytes>.fromOpaque(client).takeUnretainedValue().data.count)
        }, nil, hint, &file) == noErr, let file else { return nil }
        defer { AudioFileClose(file) }
        var ext: ExtAudioFileRef?
        guard ExtAudioFileWrapAudioFileID(file, false, &ext) == noErr, let ext else { return nil }
        defer { ExtAudioFileDispose(ext) }

        var given = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard ExtAudioFileGetProperty(ext, kExtAudioFileProperty_FileDataFormat, &size, &given) == noErr,
              given.mSampleRate > 0 else { return nil }
        var mono = AudioStreamBasicDescription(
            mSampleRate: given.mSampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        guard ExtAudioFileSetProperty(ext, kExtAudioFileProperty_ClientDataFormat,
                                      UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &mono) == noErr
        else { return nil }

        let window = max(1, Int(given.mSampleRate * step))
        var db: [Double] = []
        var sum = 0.0, filled = 0
        var samples = [Float](repeating: 0, count: 4096)
        while true {
            var frames = UInt32(samples.count)
            let status = samples.withUnsafeMutableBytes { raw -> OSStatus in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 1, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
                return ExtAudioFileRead(ext, &frames, &list)
            }
            guard status == noErr, !Task.isCancelled else { return nil }
            if frames == 0 { break }
            for sample in samples.prefix(Int(frames)) {
                sum += Double(sample * sample)
                filled += 1
                if filled == window {
                    db.append(10 * log10(max(sum / Double(window), 1e-10)))
                    sum = 0; filled = 0
                }
            }
        }
        if filled > 0 { db.append(10 * log10(max(sum / Double(filled), 1e-10))) }
        return db
    }

    private final class AudioBytes {
        let data: Data
        init(_ data: Data) { self.data = data }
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
