import CryptoKit
import Foundation

/// The optional link to Aiva, a personal assistant server you run yourself.
/// Off by default: while it's off Loqui opens no connection to it, F1 keeps its
/// normal job, and nothing here runs. The server address and the link live only
/// on this Mac (UserDefaults and the key file below), never in the app.
@MainActor
final class AivaSettings: ObservableObject {
    static let shared = AivaSettings()

    nonisolated static let enabledKey = "loqui.aiva.enabled"
    nonisolated static let serverKey = "loqui.aiva.server"
    nonisolated static let linkedKeyIdKey = "loqui.aiva.linkedKeyId"
    nonisolated static let showLightKey = "loqui.aiva.showLight"
    nonisolated static let lightPlaceKey = "loqui.aiva.lightPlace"
    nonisolated static let voicePlaceKey = "loqui.aiva.voicePlace"
    nonisolated static let voiceVolumeKey = "loqui.aiva.voiceVolume"

    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            if !enabled { AivaVoiceTest.shared.stop() }
            AivaLink.shared.refresh()
            AivaLight.shared.settingsChanged()
        }
    }

    /// Show Aiva on screen: her light while she listens, thinks and speaks.
    /// On unless turned off; it only ever shows with the link on.
    @Published var showLight: Bool {
        didSet {
            UserDefaults.standard.set(showLight, forKey: Self.showLightKey)
            AivaLight.shared.settingsChanged()
        }
    }

    @Published var lightPlace: AivaLightPlace {
        didSet { UserDefaults.standard.set(lightPlace.rawValue, forKey: Self.lightPlaceKey) }
    }

    /// Her speaker and her own volume. Each change reaches her voice at once.
    @Published var voice: AivaVoiceSetting {
        didSet {
            Self.save(voice, to: .standard)
            AivaLink.shared.speaker.use(voice)
        }
    }

    @Published var server: String {
        didSet {
            UserDefaults.standard.set(server, forKey: Self.serverKey)
            // Typed a letter at a time: reconnect once typing pauses.
            pendingRefresh?.cancel()
            pendingRefresh = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { AivaLink.shared.refresh() }
            }
        }
    }
    private var pendingRefresh: Task<Void, Never>?

    /// The key id the server accepted when this Mac was linked. A key file
    /// without it (or with a different id) isn't a link.
    @Published private(set) var linkedKeyId: String?

    private init() {
        let defaults = UserDefaults.standard
        enabled = defaults.bool(forKey: Self.enabledKey)
        server = defaults.string(forKey: Self.serverKey) ?? ""
        (showLight, lightPlace) = Self.lightChoices(defaults)
        voice = Self.voiceChoices(defaults)
        let saved = defaults.string(forKey: Self.linkedKeyIdKey)
        linkedKeyId = saved != nil && AivaDeviceKey.load()?.keyId == saved ? saved : nil
    }

    /// Show Aiva on screen and Where, as saved: on and above the Dock until changed.
    nonisolated static func lightChoices(_ defaults: UserDefaults) -> (show: Bool, place: AivaLightPlace) {
        (defaults.object(forKey: showLightKey) as? Bool ?? true,
         defaults.string(forKey: lightPlaceKey).flatMap(AivaLightPlace.init) ?? .aboveDock)
    }

    /// Speaker and Volume, as saved: the Mac's speakers at 70% until changed.
    nonisolated static func voiceChoices(_ defaults: UserDefaults) -> AivaVoiceSetting {
        var setting = AivaVoiceSetting()
        if let saved = defaults.data(forKey: voicePlaceKey),
           let place = try? JSONDecoder().decode(AivaVoicePlace.self, from: saved) { setting.place = place }
        if let volume = defaults.object(forKey: voiceVolumeKey) as? Double, (0...1).contains(volume) {
            setting.volume = volume
        }
        return setting
    }

    nonisolated static func save(_ voice: AivaVoiceSetting, to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(voice.place), forKey: voicePlaceKey)
        defaults.set(voice.volume, forKey: voiceVolumeKey)
    }

    var serverURL: URL? { Self.normalize(server) }
    var isLinked: Bool { linkedKeyId != nil && serverURL != nil }

    func markLinked(_ keyId: String) {
        linkedKeyId = keyId
        UserDefaults.standard.set(keyId, forKey: Self.linkedKeyIdKey)
        AivaLink.shared.refresh()
    }

    func unlink() {
        AivaDeviceKey.forget()
        linkedKeyId = nil
        UserDefaults.standard.removeObject(forKey: Self.linkedKeyIdKey)
        AivaLink.shared.refresh()
    }

    /// "my-server:5060" → http://my-server:5060. Only http and https; no path.
    nonisolated static func normalize(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil,
              url.path.isEmpty, url.query == nil else { return nil }
        return url
    }
}

// MARK: - The device key

/// This Mac's signing key for Aiva. Aiva knows each linked device by its public
/// key and accepts a request only with a short-lived ES256 token signed by it
/// (`Authorization: AivaSig <token>`), bound to the request's method and path.
///
/// Where the Mac has a Secure Enclave the private key is made inside it and
/// can't be copied off the Mac; the file then holds only the enclave's
/// wrapped handle. Elsewhere it's a software key. Either way the file is
/// readable by this user only.
struct AivaDeviceKey {
    private enum Kind: String, Codable { case secureEnclave = "secure-enclave", software }
    private struct Stored: Codable { var kind: Kind; var key: Data }

    private let stored: Stored
    let publicKey: P256.Signing.PublicKey

    static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Loqui", isDirectory: true)
            .appendingPathComponent("aiva-device-key.json")
    }

    static func load() -> AivaDeviceKey? {
        guard let data = try? Data(contentsOf: fileURL),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return nil }
        return try? AivaDeviceKey(stored)
    }

    static func loadOrCreate() throws -> AivaDeviceKey {
        if let key = load() { return key }
        let stored: Stored
        if SecureEnclave.isAvailable {
            stored = Stored(kind: .secureEnclave,
                            key: try SecureEnclave.P256.Signing.PrivateKey().dataRepresentation)
        } else {
            stored = Stored(kind: .software, key: P256.Signing.PrivateKey().rawRepresentation)
        }
        let key = try AivaDeviceKey(stored)
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(stored).write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        return key
    }

    static func forget() { try? FileManager.default.removeItem(at: fileURL) }

    /// A software key, for tests.
    init(software key: P256.Signing.PrivateKey) {
        stored = Stored(kind: .software, key: key.rawRepresentation)
        publicKey = key.publicKey
    }

    private init(_ stored: Stored) throws {
        self.stored = stored
        switch stored.kind {
        case .secureEnclave:
            publicKey = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: stored.key).publicKey
        case .software:
            publicKey = try P256.Signing.PrivateKey(rawRepresentation: stored.key).publicKey
        }
    }

    /// First 16 hex characters of SHA-256 over the DER public key: the id Aiva
    /// files this device under (`key_id_from_pem` on the server).
    var keyId: String {
        SHA256.hash(data: publicKey.derRepresentation).map { String(format: "%02x", $0) }
            .joined().prefix(16).description
    }

    var publicKeyPEM: String {
        let lines = publicKey.derRepresentation.base64EncodedString()
            .chunked(64).joined(separator: "\n")
        return "-----BEGIN PUBLIC KEY-----\n\(lines)\n-----END PUBLIC KEY-----\n"
    }

    /// A token for one request: ES256, valid 60 seconds, bound to the method
    /// and the exact path (no query).
    func token(method: String, path: String, now: Date = Date()) throws -> String {
        let iat = Int(now.timeIntervalSince1970)
        let header: [String: Any] = ["alg": "ES256", "kid": keyId, "typ": "JWT"]
        let claims: [String: Any] = [
            "iat": iat, "exp": iat + 60,
            "nonce": UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
            "method": method.uppercased(), "path": path,
        ]
        let input = try Self.b64url(JSONSerialization.data(withJSONObject: header, options: .sortedKeys))
            + "." + Self.b64url(JSONSerialization.data(withJSONObject: claims, options: .sortedKeys))
        return input + "." + Self.b64url(try sign(Data(input.utf8)))
    }

    /// Raw r‖s signature, which is what JOSE's ES256 wants.
    private func sign(_ data: Data) throws -> Data {
        switch stored.kind {
        case .secureEnclave:
            try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: stored.key)
                .signature(for: data).rawRepresentation
        case .software:
            try P256.Signing.PrivateKey(rawRepresentation: stored.key)
                .signature(for: data).rawRepresentation
        }
    }

    static func b64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

private extension String {
    func chunked(_ size: Int) -> [String] {
        stride(from: 0, to: count, by: size).map {
            let start = index(startIndex, offsetBy: $0)
            return String(self[start..<(index(start, offsetBy: size, limitedBy: endIndex) ?? endIndex)])
        }
    }
}

// MARK: - Linking this Mac

/// Linking: this Mac's public key is registered with the server using a code.
/// A 6-digit code is one Aiva texted its owner ("Text me a code"); anything
/// longer is the one-time setup secret read on the server itself.
enum AivaEnrollment {
    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static var label: String { "Loqui on \(Host.current().localizedName ?? "this Mac")" }

    static func requestCode(server: URL) async throws {
        let (_, status) = try await post(server, "/api/devices/enroll-request", [:])
        switch status {
        case 200..<300: return
        case 429: throw Failure(message: "Too many codes asked for. Wait a few minutes.")
        default: throw Failure(message: "The server couldn’t send a code (\(status)).")
        }
    }

    /// Register this Mac's key with the code. Returns the key id it's known by.
    static func link(server: URL, code raw: String) async throws -> String {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { throw Failure(message: "Enter the code first.") }
        let key = try AivaDeviceKey.loadOrCreate()
        let isTexted = code.count == 6 && code.allSatisfy(\.isNumber)
        let (path, body): (String, [String: String]) = isTexted
            ? ("/api/devices/enroll-redeem", ["code": code])
            : ("/api/devices/enroll", ["enrollment_secret": code])
        let (_, status) = try await post(server, path, body.merging([
            "label": label, "public_key_pem": key.publicKeyPEM,
        ]) { $1 })
        switch status {
        case 200..<300, 409: return key.keyId   // 409: this key is already linked
        case 401: throw Failure(message: "That code didn’t work. Ask for a new one.")
        default: throw Failure(message: "The server said no (\(status)).")
        }
    }

    private static func post(_ server: URL, _ path: String, _ body: [String: String]) async throws -> (Data, Int) {
        var request = URLRequest(url: server.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            throw Failure(message: "Can’t reach \(server.host ?? "the server"): \(error.localizedDescription)")
        }
    }
}

/// `loqui --link-aiva <address> <code>`: the same linking as Settings, for a
/// terminal. Prints one line and returns the exit code.
enum AivaSetupCommand {
    @MainActor
    static func run(server raw: String, code: String) async -> Int32 {
        guard let server = AivaSettings.normalize(raw) else {
            print("That isn't a server address: \(raw)")
            return 2
        }
        do {
            let keyId = try await AivaEnrollment.link(server: server, code: code)
            // Straight to the stored settings: this process exits next, and the
            // app reads them when it starts.
            let defaults = UserDefaults.standard
            defaults.set(server.absoluteString, forKey: AivaSettings.serverKey)
            defaults.set(keyId, forKey: AivaSettings.linkedKeyIdKey)
            defaults.set(true, forKey: AivaSettings.enabledKey)
            defaults.synchronize()
            print("Linked to \(server.absoluteString) as \(AivaEnrollment.label), and Talk to Aiva is on.")
            return 0
        } catch {
            print("Couldn't link: \(error.localizedDescription)")
            return 1
        }
    }
}
