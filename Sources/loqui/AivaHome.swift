import AppKit
import Darwin
import Foundation

// MARK: - The home helper setting

/// A separate app on this Mac that can reach the home (HomeKit), and the Unix
/// socket it listens on. Loqui only relays `home` frames to it; it never talks
/// to the home itself.
///
/// The helper's own installer writes the setting to
/// `~/Library/Application Support/Loqui/home-helper.json`:
///
///     {"bundle_id": "com.example.homehelper",
///      "socket": "~/Library/Application Support/Example/home.sock"}
///
/// `socket` is an absolute path or starts with `~/`. With no file, or one that
/// doesn't read, this Mac has no home helper and the link doesn't offer `home`.
struct AivaHomeHelper: Equatable {
    let bundleID: String
    let socketPath: String

    static var fileURL: URL {
        AivaDeviceKey.fileURL.deletingLastPathComponent().appendingPathComponent("home-helper.json")
    }

    static func load(from url: URL = fileURL,
                     home: URL = FileManager.default.homeDirectoryForCurrentUser) -> AivaHomeHelper? {
        (try? Data(contentsOf: url)).flatMap { parse($0, home: home) }
    }

    static func parse(_ data: Data, home: URL) -> AivaHomeHelper? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let bundleID = json["bundle_id"] as? String, let socket = json["socket"] as? String,
              !bundleID.isEmpty,
              bundleID.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || ".-".unicodeScalars.contains($0) })
        else { return nil }
        let path: String
        if socket.hasPrefix("~/") { path = home.appendingPathComponent(String(socket.dropFirst(2))).path }
        else if socket.hasPrefix("/") { path = socket }
        else { return nil }
        // A Unix socket address holds 103 bytes and no NUL.
        guard path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path), !path.contains("\0")
        else { return nil }
        return AivaHomeHelper(bundleID: bundleID, socketPath: path)
    }

    /// The helper app, if it's installed.
    var appURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }
}

// MARK: - The relay

/// One open connection to the helper: lines in, lines out.
protocol AivaHomeConnection: AnyObject {
    /// Each line the helper writes, without its newline, on the main thread.
    var onLine: ((String) -> Void)? { get set }
    /// The helper closed the connection or it broke, on the main thread.
    var onClose: (() -> Void)? { get set }
    /// Write one line (a newline is added). False when the connection is broken.
    func write(_ line: String) -> Bool
    func close()
}

/// Reaching the helper: its socket, and starting it when the socket isn't there.
@MainActor
protocol AivaHomeHost {
    /// A connection to the helper's socket, or nil when it's missing or refuses.
    func connect() -> AivaHomeConnection?
    /// Start the helper hidden. False when it isn't installed.
    func launch() -> Bool
}

/// Passes `home` frames to the helper and its `done` answers back, unchanged.
/// Keeps one connection while the link is up, starts the helper when it isn't
/// listening, and makes sure every frame gets exactly one answer in time.
@MainActor
final class AivaHomeRelay {
    /// How long a started helper gets to open its socket.
    static let startWait: Duration = .seconds(10)
    private static let checkEvery: Duration = .milliseconds(250)

    private let host: AivaHomeHost?
    private let answer: (String) -> Void
    private let pause: (Duration) async throws -> Void
    private let deadline: () async throws -> Void

    private var connection: AivaHomeConnection?
    private var starting: Task<Void, Never>?
    private var waiting: [(id: String, line: String)] = []   // not yet written to the helper
    private var written = Set<String>()                      // written, waiting for its done
    private var deadlines: [String: Task<Void, Never>] = [:] // every frame not yet answered

    /// - Parameters:
    ///   - host: the helper, or nil when this Mac has none set up.
    ///   - answer: sends one frame back to the server, as text.
    ///   - pause: waits between checks for a starting helper's socket.
    ///   - deadline: returns when a frame must be answered; the server stops
    ///     waiting at 30 seconds.
    init(host: AivaHomeHost?, answer: @escaping (String) -> Void,
         pause: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         deadline: @escaping () async throws -> Void = { try await Task.sleep(for: .seconds(28)) }) {
        self.host = host
        self.answer = answer
        self.pause = pause
        self.deadline = deadline
    }

    /// Relay one `home` frame, exactly as the server sent it.
    func relay(id: String, frame: String) {
        guard host != nil else {
            answer(Self.refusal(id, "not_running", "No home helper is set up on this Mac."))
            return
        }
        guard deadlines[id] == nil else { return }   // the same command twice: it's already on its way
        deadlines[id] = Task { [weak self, deadline] in
            guard (try? await deadline()) != nil, !Task.isCancelled else { return }
            self?.finish(id, with: Self.refusal(id, "failed", "The home helper didn't answer in time."))
        }
        // JSON never needs a raw line break, so one would only be spacing.
        let line = frame.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        waiting.append((id, line))
        flush()
    }

    /// The link went down: close the helper connection and forget what was
    /// waiting, since no answer can reach the server now.
    func reset() {
        starting?.cancel()
        starting = nil
        deadlines.values.forEach { $0.cancel() }
        deadlines = [:]
        waiting = []
        written = []
        let old = connection
        connection = nil
        old?.close()
    }

    private func flush() {
        // While the helper starts, its own wait does the connecting.
        if connection == nil, starting == nil, let fresh = host?.connect() { attach(fresh) }
        guard let connection else { startHelper(); return }
        while let next = waiting.first {
            waiting.removeFirst()
            guard deadlines[next.id] != nil else { continue }   // answered while it waited
            written.insert(next.id)
            if !connection.write(next.line) {
                written.remove(next.id)
                waiting.insert(next, at: 0)
                lost()
                startHelper()
                return
            }
        }
    }

    private func attach(_ fresh: AivaHomeConnection) {
        connection = fresh
        fresh.onLine = { [weak self, weak fresh] line in
            guard let self, let fresh, self.connection === fresh else { return }
            self.heard(line)
        }
        fresh.onClose = { [weak self, weak fresh] in
            guard let self, let fresh, self.connection === fresh else { return }
            self.lost()
        }
    }

    private func heard(_ line: String) {
        guard let json = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              json["type"] as? String == "done", let id = json["id"] as? String else { return }
        finish(id, with: line)   // passed back exactly as the helper wrote it
    }

    /// The connection broke: whatever was written to it won't be answered.
    private func lost() {
        let old = connection
        connection = nil
        old?.close()
        for id in written {
            finish(id, with: Self.refusal(id, "failed", "The home helper stopped before it answered."))
        }
        written = []
    }

    private func startHelper() {
        guard starting == nil, let host, !waiting.isEmpty else { return }
        guard host.launch() else {
            refuseWaiting("The home helper isn't installed on this Mac.")
            return
        }
        starting = Task { [weak self, pause] in
            var waited: Duration = .zero
            while waited < Self.startWait {
                guard (try? await pause(Self.checkEvery)) != nil, !Task.isCancelled else { return }
                waited += Self.checkEvery
                guard let self else { return }
                if let fresh = host.connect() {
                    self.starting = nil
                    self.attach(fresh)
                    self.flush()
                    return
                }
            }
            guard let self else { return }
            self.starting = nil
            self.refuseWaiting("The home helper didn't start within 10 seconds.")
        }
    }

    private func refuseWaiting(_ error: String) {
        let ids = waiting.map(\.id)
        waiting = []
        for id in ids { finish(id, with: Self.refusal(id, "not_running", error)) }
    }

    /// Answer a frame once; a second answer for the same id is dropped.
    private func finish(_ id: String, with frame: String) {
        guard let timer = deadlines.removeValue(forKey: id) else { return }
        timer.cancel()
        written.remove(id)
        waiting.removeAll { $0.id == id }
        answer(frame)
    }

    private static func refusal(_ id: String, _ code: String, _ error: String) -> String {
        AivaLinkFrame.encode(AivaLinkFrame.done(id: id, ok: false, error: error, result: code))
    }
}

// MARK: - The real helper, over its Unix socket

@MainActor
struct AivaHomeSocketHost: AivaHomeHost {
    let helper: AivaHomeHelper

    func connect() -> AivaHomeConnection? {
        AivaHomeSocket.open(helper.socketPath)
    }

    /// Hidden and in the background, through LaunchServices: never a shell.
    func launch() -> Bool {
        guard let app = helper.appURL else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
            if let error { voiceKeyLog("Home helper didn't start: \(error.localizedDescription)") }
        }
        return true
    }
}

/// A connected Unix socket, read on a background queue.
final class AivaHomeSocket: AivaHomeConnection, @unchecked Sendable {
    var onLine: ((String) -> Void)?
    var onClose: (() -> Void)?

    private let fd: Int32
    private let source: DispatchSourceRead
    private var buffer: [UInt8] = []                 // read queue only
    private var closed = false                       // main thread only
    private static let queue = DispatchQueue(label: "loqui.home-helper")
    private static let maxLine = 16 << 20            // a home list is big; this is far bigger

    /// Connect to a socket owned by this same user, or nil.
    static func open(_ path: String) -> AivaHomeSocket? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var limit = timeval(tv_sec: 2, tv_usec: 0)   // a stuck helper can't hold Loqui up
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { Darwin.close(fd); return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        var uid: uid_t = 0, gid: gid_t = 0
        guard connected == 0, getpeereid(fd, &uid, &gid) == 0, uid == getuid() else {
            Darwin.close(fd)
            return nil
        }
        return AivaHomeSocket(fd)
    }

    private init(_ fd: Int32) {
        self.fd = fd
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: Self.queue)
        source.setEventHandler { [weak self] in self?.readAvailable() }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
    }

    func write(_ line: String) -> Bool {
        guard !closed else { return false }
        let bytes = Array((line + "\n").utf8)
        var sent = 0
        while sent < bytes.count {
            let n = bytes[sent...].withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return false }
            sent += n
        }
        return true
    }

    func close() {
        guard !closed else { return }
        closed = true
        source.cancel()
    }

    private func readAvailable() {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        let n = Darwin.read(fd, &chunk, chunk.count)
        if n < 0, errno == EINTR || errno == EAGAIN { return }
        guard n > 0 else { return ended() }
        buffer += chunk[0..<n]
        while let end = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[..<end], as: UTF8.self)
            buffer.removeSubrange(...end)
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.closed else { return }
                self.onLine?(line)
            }
        }
        if buffer.count > Self.maxLine { ended() }
    }

    private func ended() {
        source.cancel()
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.closed else { return }
            self.closed = true
            self.onClose?()
        }
    }
}
