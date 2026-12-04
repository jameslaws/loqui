import AppKit
import Foundation

// MARK: - What travels on the link (assistant@1)

/// One sentence of her reply to play. All sentences of one reply share `id`.
struct AivaSpeech: Equatable {
    let id: String
    let index: Int
    let last: Bool
    let text: String
    let format: String
    let audio: Data
}

/// The server's `turn`: she started a reply to message `replyTo` (on
/// `channel`, "f1" for the Aiva key), or that turn is over, answered, failed
/// or stopped. For a reply said on this Mac, it's over only after its last
/// sentence.
struct AivaTurn: Equatable {
    let answering: Bool
    let replyTo: Int?
    let channel: String?
}

/// A frame from the server on `WS /api/assistant/link`. Unknown frames are
/// ignored, as the contract asks of readers.
enum AivaLinkCommand: Equatable {
    case welcome(presenceEvery: Int?)
    case speak(AivaSpeech)
    case stop(id: String)
    case open(id: String, url: String?, path: String?)
    case openApp(id: String, name: String)
    /// Volume or mute; a nil command is one this Loqui doesn't know.
    case mac(id: String, AivaMacCommand?)
    /// Relayed to the home helper exactly as sent, so the whole frame travels.
    case home(id: String, frame: String)
    case runShortcut(id: String, name: String)
    case turn(AivaTurn)
    case ping

    static func parse(_ text: String) -> AivaLinkCommand? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
              let json = object as? [String: Any], let type = json["type"] as? String else { return nil }
        let id = json["id"] as? String
        switch type {
        case "welcome":
            return .welcome(presenceEvery: json["presence_every"] as? Int)
        case "ping":
            return .ping
        case "turn":
            let state = json["state"] as? String
            guard state == "answering" || state == "idle" else { return nil }
            return .turn(AivaTurn(answering: state == "answering", replyTo: json["reply_to"] as? Int,
                                  channel: json["channel"] as? String))
        case "stop":
            return id.map { .stop(id: $0) }
        case "open":
            guard let id else { return nil }
            if let app = json["app"] as? String { return .openApp(id: id, name: app) }
            return .open(id: id, url: json["url"] as? String, path: json["path"] as? String)
        case "mac":
            return id.map { .mac(id: $0, AivaMacCommand.parse(json)) }
        case "home":
            return id.map { .home(id: $0, frame: text) }
        case "run_shortcut":
            guard let id else { return nil }
            return .runShortcut(id: id, name: json["name"] as? String ?? "")
        case "speak":
            guard let id, let index = json["index"] as? Int,
                  let audio = (json["audio"] as? String).flatMap({ Data(base64Encoded: $0) })
            else { return nil }
            return .speak(AivaSpeech(
                id: id, index: index, last: json["last"] as? Bool ?? false,
                text: json["text"] as? String ?? "", format: json["format"] as? String ?? "aac",
                audio: audio))
        default:
            return nil
        }
    }
}

/// Frames Loqui sends.
enum AivaLinkFrame {
    static func auth(_ token: String) -> [String: Any] { ["type": "auth", "token": token] }

    static func hello(version: String, can: [String]) -> [String: Any] {
        ["type": "hello", "device": "macbook", "app": "loqui", "version": version, "can": can]
    }

    /// What this Mac offers the server: `home` only with a home helper set up.
    static func abilities(homeHelper: Bool) -> [String] {
        (homeHelper ? ["home"] : []) + ["mac", "open_app", "run_shortcut"]
    }

    /// `result` is an object on success, or a code such as "not_found" with `ok` false.
    static func done(id: String, ok: Bool, error: String?, result: Any? = nil) -> [String: Any] {
        var frame: [String: Any] = ["type": "done", "id": id, "ok": ok]
        if let error { frame["error"] = error }
        if let result { frame["result"] = result }
        return frame
    }

    static func done(id: String, sound: Result<AivaSound, AivaRefusal>) -> [String: Any] {
        switch sound {
        case .success(let sound):
            done(id: id, ok: true, error: nil,
                 result: ["volume": (sound.volume * 100).rounded() / 100, "muted": sound.muted])
        case .failure(let refusal):
            done(id: id, ok: false, error: refusal.reason)
        }
    }

    static func done(id: String, app: AivaAppOpener.Outcome) -> [String: Any] {
        switch app {
        case .opened(let name):
            return done(id: id, ok: true, error: nil, result: ["app": name])
        case .notFound(let said, let close):
            var frame = done(id: id, ok: false, error: "There's no app called \(said) on this Mac.", result: "not_found")
            frame["matches"] = close
            return frame
        case .failed(let reason):
            return done(id: id, ok: false, error: reason, result: "failed")
        }
    }

    static func done(id: String, shortcut: AivaShortcuts.Outcome) -> [String: Any] {
        switch shortcut {
        case .ran(let output):
            var frame = done(id: id, ok: true, error: nil, result: "ran")
            if let output { frame["output"] = output }
            return frame
        case .notFound(let error):
            return done(id: id, ok: false, error: error, result: "not_found")
        case .failed(let error):
            return done(id: id, ok: false, error: error, result: "failed")
        }
    }

    static let pong: [String: Any] = ["type": "pong"]

    static func encode(_ frame: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: frame, options: .sortedKeys)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Commands that take a while

/// Runs the commands that await something (opening an app, a Shortcut), so
/// each is answered exactly once and in time: with its own answer, or with
/// `failed` once its limit passes (a late answer is dropped). When the link
/// goes down, every one still running is cancelled and nothing is answered.
@MainActor
final class AivaActions {
    private final class Running {
        var answered = false
        var work: Task<Void, Never>?
        var timer: Task<Void, Never>?
    }

    private let send: ([String: Any]) -> Void
    private let wait: (Duration) async throws -> Void
    private var running: [String: Running] = [:]

    init(send: @escaping ([String: Any]) -> Void,
         wait: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.send = send
        self.wait = wait
    }

    var count: Int { running.count }

    func run(_ id: String, within limit: Duration, late: String,
             _ work: @escaping @MainActor () async -> [String: Any]) {
        guard running[id] == nil else { return }   // the same command twice: it's already underway
        let entry = Running()
        running[id] = entry
        entry.work = Task { [weak self] in
            let frame = await work()
            guard !Task.isCancelled else { return }
            self?.answer(id, entry, frame)
        }
        entry.timer = Task { [weak self, wait] in
            guard (try? await wait(limit)) != nil, !Task.isCancelled else { return }
            entry.work?.cancel()
            self?.answer(id, entry, AivaLinkFrame.done(id: id, ok: false, error: late, result: "failed"))
        }
    }

    /// The link went down: stop everything, answer nothing.
    func cancelAll() {
        for entry in running.values {
            entry.answered = true
            entry.work?.cancel()
            entry.timer?.cancel()
        }
        running = [:]
    }

    private func answer(_ id: String, _ entry: Running, _ frame: [String: Any]) {
        guard !entry.answered else { return }
        entry.answered = true
        entry.timer?.cancel()
        if running[id] === entry { running[id] = nil }
        send(frame)
    }
}

// MARK: - The link

/// Keeps the one connection to Aiva while the link is on and this Mac is
/// linked: reports presence, plays her voice, opens what she shows, and sends
/// what's said with the Aiva key. With the setting off it holds no connection
/// and makes no requests.
@MainActor
final class AivaLink: NSObject, ObservableObject {
    static let shared = AivaLink()

    enum Status: Equatable {
        case off, notLinked, connecting, connected
        case unreachable(String)
    }

    @Published private(set) var status: Status = .off
    let speaker = AivaSpeaker()

    private let presence = AivaPresenceReporter()
    private var socket: URLSessionWebSocketTask?
    private var session: URLSession?
    private var generation = 0                  // bumps on every (re)connect, so stale tasks stand down
    private var retryDelay: TimeInterval = 2
    private var retryWork: Task<Void, Never>?
    private var lastHeard = Date()
    private var lastLoggedLoss: String?
    private var watchdog: Timer?
    private var sleepObservers: [NSObjectProtocol] = []
    private var home: AivaHomeRelay?
    private lazy var actions = AivaActions(send: { [weak self] in self?.send($0) })

    override private init() {
        super.init()
        speaker.onDone = { [weak self] id, ok, error in
            self?.send(AivaLinkFrame.done(id: id, ok: ok, error: error))
        }
        speaker.onSentence = { AivaLight.shared.sentenceStarting(first: $0.index == 0) }
        speaker.onQuiet = { AivaLight.shared.handle(.quiet) }
        speaker.wantsLevel = { AivaLight.shared.allowed }
        speaker.use(AivaSettings.shared.voice)
        presence.onReport = { [weak self] report in
            self?.send(report.frame)
        }
        let center = NSWorkspace.shared.notificationCenter
        sleepObservers.append(center.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // A sleep usually kills the socket without telling us; start over.
            MainActor.assumeIsolated { self?.reconnectNow() }
        })
    }

    /// Start, stop or restart to match the settings. Called at launch and on
    /// every settings change.
    func refresh() {
        let settings = AivaSettings.shared
        disconnect()
        guard settings.enabled else { status = .off; return }
        guard settings.isLinked, let server = settings.serverURL else { status = .notLinked; return }
        // So the rest of the Mac can go quieter while she speaks.
        AivaAudioCapture.askIfNeeded()
        retryDelay = 2
        connect(server)
    }

    private func reconnectNow() {
        guard AivaSettings.shared.enabled, AivaSettings.shared.isLinked else { return }
        refresh()
    }

    private func connect(_ server: URL) {
        generation += 1
        let gen = generation
        status = .connecting
        guard let key = AivaDeviceKey.load(),
              let token = try? key.token(method: "GET", path: "/api/assistant/link") else {
            status = .notLinked
            return
        }
        var parts = URLComponents(url: server.appendingPathComponent("/api/assistant/link"),
                                  resolvingAgainstBaseURL: false)
        parts?.scheme = server.scheme == "https" ? "wss" : "ws"
        guard let url = parts?.url else { status = .unreachable("bad address"); return }

        let session = URLSession(configuration: .ephemeral)
        let socket = session.webSocketTask(with: url)
        self.session = session
        self.socket = socket
        socket.resume()
        lastHeard = Date()
        send(AivaLinkFrame.auth(token))
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        // Read on every connect, so a helper installed since is picked up.
        let helper = AivaHomeHelper.load().flatMap { $0.appURL == nil ? nil : $0 }
        home = AivaHomeRelay(host: helper.map(AivaHomeSocketHost.init),
                             answer: { [weak self] in self?.sendText($0) })
        send(AivaLinkFrame.hello(version: version, can: AivaLinkFrame.abilities(homeHelper: helper != nil)))
        presence.start()   // reports at once, then on change and every 30 s
        startWatchdog(gen)
        receive(gen)
    }

    private func disconnect() {
        generation += 1
        retryWork?.cancel(); retryWork = nil
        watchdog?.invalidate(); watchdog = nil
        presence.stop()
        speaker.interrupt()
        home?.reset()
        home = nil
        actions.cancelAll()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        session?.invalidateAndCancel()
        session = nil
    }

    private func receive(_ gen: Int) {
        socket?.receive { [weak self] result in
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                switch result {
                case .success(let message):
                    if case .string(let text) = message { self.handle(text) }
                    self.receive(gen)
                case .failure(let error):
                    self.lost(gen, reason: self.closeReason() ?? error.localizedDescription)
                }
            }
        }
    }

    private func handle(_ text: String) {
        lastHeard = Date()
        if status != .connected { status = .connected; retryDelay = 2; lastLoggedLoss = nil }
        switch AivaLinkCommand.parse(text) {
        case .welcome(let every):
            if let every, every > 0 { presence.reportEvery = TimeInterval(every) }
        case .ping:
            send(AivaLinkFrame.pong)
        case .speak(let speech):
            speaker.enqueue(speech)
        case .stop(let id):
            speaker.stop(id: id)
        case .open(let id, let url, let path):
            let result = AivaOpener.open(url: url, path: path)
            send(AivaLinkFrame.done(id: id, ok: result == nil, error: result))
        case .openApp(let id, let name):
            actions.run(id, within: .seconds(28), late: "The app didn't open in time.") {
                AivaLinkFrame.done(id: id, app: await AivaAppOpener.open(name))
            }
        case .mac(let id, let command):
            send(AivaLinkFrame.done(id: id, sound: AivaMacControl.run(command, on: AivaCoreAudioOutput())))
        case .home(let id, let frame):
            if let home { home.relay(id: id, frame: frame) }
        case .runShortcut(let id, let name):
            // The server waits 60 seconds for a Shortcut.
            actions.run(id, within: .seconds(58), late: "The Shortcut didn't finish in time.") {
                AivaLinkFrame.done(id: id, shortcut: await AivaShortcuts.run(name))
            }
        case .turn(let turn):
            AivaLight.shared.handle(turn.answering
                ? .answering(channel: turn.channel, replyTo: turn.replyTo)
                : .idle(replyTo: turn.replyTo))
        case nil:
            break
        }
    }

    private func closeReason() -> String? {
        switch socket?.closeCode.rawValue {
        case 4001, 4002: "Aiva didn’t accept this Mac’s key. Link it again."
        default: nil
        }
    }

    /// The server pings every 25 s; 90 s of nothing means the link is dead
    /// even if the socket hasn't noticed (Wi-Fi changes, sleep).
    private func startWatchdog(_ gen: Int) {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, gen == self.generation else { return }
                if Date().timeIntervalSince(self.lastHeard) > 90 { self.lost(gen, reason: "no answer for 90 seconds") }
            }
        }
    }

    private func lost(_ gen: Int, reason: String) {
        guard gen == generation else { return }
        if reason != lastLoggedLoss { voiceKeyLog("Aiva link lost: \(reason)") }   // once, not every retry
        lastLoggedLoss = reason
        disconnect()
        AivaLight.shared.handle(.linkLost)   // no answer can come now
        status = .unreachable(reason)
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 60)
        retryWork = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self,
                  let server = AivaSettings.shared.serverURL,
                  AivaSettings.shared.enabled, AivaSettings.shared.isLinked else { return }
            self.connect(server)
        }
    }

    private func send(_ frame: [String: Any]) {
        sendText(AivaLinkFrame.encode(frame))
    }

    private func sendText(_ text: String) {
        socket?.send(.string(text)) { _ in }
    }

    // MARK: Sending what was said

    /// Send the words said with the Aiva key as James's message, channel `f1`.
    /// Her reply comes back on the link, out loud. Retries reuse the same
    /// `client_id`, so the server never saves the message twice.
    func sendSpoken(_ text: String) async -> Bool {
        let settings = AivaSettings.shared
        let path = "/api/assistant/messages"
        let body: [String: Any] = ["text": text, "channel": "f1", "client_id": UUID().uuidString.lowercased()]
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(Double(attempt))) }
            // Checked before every try: turning the link off or unlinking
            // while a retry waits means nothing more is sent.
            guard settings.enabled, settings.isLinked, let server = settings.serverURL,
                  let key = AivaDeviceKey.load(), key.keyId == settings.linkedKeyId else { return false }
            guard let token = try? key.token(method: "POST", path: path),
                  let data = try? JSONSerialization.data(withJSONObject: body) else { return false }
            var request = URLRequest(url: server.appendingPathComponent(path))
            request.httpMethod = "POST"
            request.timeoutInterval = 10
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("AivaSig \(token)", forHTTPHeaderField: "Authorization")
            request.httpBody = data
            if let (_, response) = try? await URLSession.shared.data(for: request),
               let status = (response as? HTTPURLResponse)?.statusCode {
                if (200..<300).contains(status) { return true }
                voiceKeyLog("Aiva refused the message: HTTP \(status)")
                if (400..<500).contains(status) { return false }   // retrying won't help
            }
        }
        return false
    }
}
