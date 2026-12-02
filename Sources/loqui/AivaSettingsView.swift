import SwiftUI

/// Settings → Aiva. Everything here is off until the switch is turned on.
struct AivaSettingsView: View {
    @ObservedObject private var settings = AivaSettings.shared
    @ObservedObject private var link = AivaLink.shared
    @ObservedObject private var aivaKey = ShortcutStore.aiva
    @ObservedObject private var dictationKey = ShortcutStore.shared
    @State private var code = ""
    @State private var working = false
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Toggle("Talk to Aiva", isOn: $settings.enabled.animation())
                Text("Press the Aiva key and speak: your words go to Aiva, your own assistant server, instead of the cursor. She can answer out loud and open things on this Mac. While this is off, Loqui makes no connection to it.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if settings.enabled {
                Section("Server") {
                    TextField("Address", text: $settings.server, prompt: Text("my-server:5060"))
                    LabeledContent("Status") { Text(statusText).foregroundStyle(.secondary) }
                }

                Section("This Mac") {
                    if settings.isLinked {
                        LabeledContent("Linked") {
                            Button("Unlink", role: .destructive) { settings.unlink() }
                        }
                    } else {
                        HStack {
                            TextField("Code", text: $code, prompt: Text("Code"))
                                .onSubmit(linkNow)
                            Button("Link", action: linkNow).disabled(working || code.isEmpty)
                        }
                        Button("Text me a code", action: askForCode).disabled(working)
                        Text("Aiva texts a 6-digit code to its owner. A setup code read on the server works too.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let message {
                        Text(message).font(.caption).foregroundStyle(.orange)
                    }
                }

                Section("Shortcut") {
                    ShortcutRecorderView(
                        store: .aiva, title: "Aiva shortcut",
                        help: "Works like your dictation key: tap to start and tap again to send, or hold, speak and let go. Nothing is pasted. Press the other key while one is recording and it stops without sending or typing anything: your words go on the clipboard. With Talk to Aiva off, the key keeps its normal job.",
                        other: { ShortcutStore.shared.shortcut })
                    if aivaKey.shortcut.sameKey(as: dictationKey.shortcut) {
                        Text("This is also your dictation shortcut, so it dictates. Pick another key.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }

                Section("On screen") {
                    Toggle("Show Aiva on screen", isOn: $settings.showLight)
                    Picker("Where", selection: $settings.lightPlace) {
                        ForEach(AivaLightPlace.allCases) { Text($0.label).tag($0) }
                    }
                    .disabled(!settings.showLight)
                    LabeledContent("See it once") {
                        Button("Preview") { AivaLight.shared.preview() }
                            .disabled(!settings.showLight)
                    }
                    Text("A soft light shows on the screen you're using while you hold the Aiva key, while she works out her answer and while she speaks on this Mac, then fades away. It never takes a click or the keyboard, and it hides during a Zoom meeting or a Zencastr recording.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("What Aiva gets") {
                    Text("Only the words you say with the Aiva key (heard on this Mac; the sound never leaves it), and whether you're at this Mac: awake, locked, screensaver, how long since you last typed or moved the mouse, sound muted and volume, a Zoom meeting, a zencastr.com tab open, and whether another app is using the microphone. Never your dictation, what's on screen, or which sites you visit.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
    }

    private var statusText: String {
        switch link.status {
        case .off: "Off"
        case .notLinked: settings.serverURL == nil ? "Enter the server’s address" : "Not linked yet"
        case .connecting: "Connecting…"
        case .connected: "Connected"
        case .unreachable(let why): "Can’t reach it: \(why)"
        }
    }

    private func askForCode() {
        guard let server = settings.serverURL else { message = "Enter the server’s address first."; return }
        working = true
        message = nil
        Task {
            do {
                try await AivaEnrollment.requestCode(server: server)
                message = "Code sent. Enter it above."
            } catch {
                message = error.localizedDescription
            }
            working = false
        }
    }

    private func linkNow() {
        guard let server = settings.serverURL else { message = "Enter the server’s address first."; return }
        working = true
        message = nil
        Task {
            do {
                settings.markLinked(try await AivaEnrollment.link(server: server, code: code))
                code = ""
            } catch {
                message = error.localizedDescription
            }
            working = false
        }
    }
}
