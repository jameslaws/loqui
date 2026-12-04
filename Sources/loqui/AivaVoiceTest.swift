import Foundation

/// Settings → Aiva → Test voice: a short line in her own voice, through her
/// own chain (made louder, then her volume) on her chosen speaker, so you
/// hear where and how loud she'll be. The line is her server's voice sample
/// ("Hi James. This is how I sound."), made exactly as her replies are; if
/// the server can't be reached, the last sentence she said on this Mac, kept
/// in memory only. It uses its own engine, so it never gets in the way of a
/// reply, and turns nothing else down.
@MainActor
final class AivaVoiceTest: ObservableObject {
    static let shared = AivaVoiceTest()
    static let samplePath = "/api/assistant/voice-sample"

    @Published private(set) var playing = false
    @Published private(set) var problem: String?

    var output: AivaVoiceOutput = AivaVoiceEngine()
    /// The signed request for her voice sample; nil while the link is off or not linked.
    var request: () -> URLRequest? = {
        let settings = AivaSettings.shared
        guard settings.enabled, settings.isLinked, let key = AivaDeviceKey.load(),
              key.keyId == settings.linkedKeyId else { return nil }
        return AivaVoiceTest.sampleRequest(server: settings.serverURL, key: key)
    }
    /// The network, faked in tests.
    var fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { try await AivaVoiceTest.session.data(for: $0) }
    /// The longest her sample may take to arrive in full, however it trickles in.
    var limit: Duration = .seconds(20)
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration)
    }()
    /// Her last sentence on this Mac, when the server can't be reached.
    var lastSentence: () -> AivaVoiceSound? = { AivaLink.shared.speaker.lastSound }
    /// The sample being fetched and started, for tests to wait on.
    private(set) var starting: Task<Void, Never>?
    /// Bumps on every play and stop, so a sample fetched for a stopped test stands down.
    private var turn = 0

    func play(_ setting: AivaVoiceSetting) {
        guard !playing else { return }
        playing = true
        problem = nil
        turn += 1
        let mine = turn
        starting = Task { [weak self] in
            guard let self else { return }
            let sound = await self.herVoice()
            guard self.turn == mine, !Task.isCancelled else { return }
            guard let sound else {
                return self.finish("Couldn’t get her voice from Aiva. Check the link, or try again after she has spoken.")
            }
            self.output.use(setting)
            let started = self.output.play(sound, after: 0) { [weak self] ok in
                guard let self, self.turn == mine else { return }
                self.finish(ok ? nil : "The sample stopped part way.")
            }
            if !started { self.finish("Couldn't play on that speaker.") }
        }
    }

    /// Talk to Aiva was turned off: silence the test now, or before it starts.
    func stop() {
        turn += 1
        starting?.cancel()
        guard playing else { return }
        output.close()
        playing = false
    }

    private func finish(_ problem: String?) {
        output.close()
        playing = false
        self.problem = problem
        if let problem { voiceKeyLog("Aiva: test voice: \(problem)") }
    }

    /// Her voice sample from the server, made louder by her chain as her
    /// replies are; else her last sentence; nil when there's neither.
    func herVoice() async -> AivaVoiceSound? {
        if let request = request() {
            do {
                let (data, response) = try await Self.within(limit) { [fetch] in try await fetch(request) }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 200 {
                    let format = Self.format(of: response.mimeType)
                    if let sound = await Task.detached(priority: .userInitiated, operation: {
                        AivaVoiceSound(audio: data, format: format)
                    }).value { return sound }
                    voiceKeyLog("Aiva: test voice: couldn't read her sample (\(format))")
                } else {
                    voiceKeyLog("Aiva: test voice: her sample answered HTTP \(status)")
                }
            } catch {
                voiceKeyLog("Aiva: test voice: couldn't reach her: \(error.localizedDescription)")
            }
        }
        return lastSentence()
    }

    /// The fetch, or a timeout once `limit` has passed, whichever comes first.
    nonisolated static func within(_ limit: Duration,
                                   _ fetch: @escaping @Sendable () async throws -> (Data, URLResponse)) async throws -> (Data, URLResponse) {
        try await withThrowingTaskGroup(of: (Data, URLResponse)?.self) { group in
            group.addTask { try await fetch() }
            group.addTask { try await Task.sleep(for: limit); return nil }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let answer = first else { throw URLError(.timedOut) }
            return answer
        }
    }

    /// `GET /api/assistant/voice-sample`, signed by this Mac's key.
    nonisolated static func sampleRequest(server: URL?, key: AivaDeviceKey) -> URLRequest? {
        guard let server, let token = try? key.token(method: "GET", path: samplePath) else { return nil }
        var request = URLRequest(url: server.appendingPathComponent(samplePath))
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("AivaSig \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// Her server sends AAC; the type says so if that ever changes.
    nonisolated static func format(of mimeType: String?) -> String {
        switch mimeType?.lowercased() {
        case "audio/wav", "audio/x-wav", "audio/wave": "wav"
        case "audio/mpeg", "audio/mp3": "mp3"
        default: "aac"
        }
    }
}
