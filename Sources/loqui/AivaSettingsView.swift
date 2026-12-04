import SwiftUI

/// Settings → Aiva. Everything here is off until the switch is turned on.
struct AivaSettingsView: View {
    @ObservedObject private var settings = AivaSettings.shared
    @ObservedObject private var link = AivaLink.shared
    @ObservedObject private var aivaKey = ShortcutStore.aiva
    @ObservedObject private var dictationKey = ShortcutStore.shared
    @ObservedObject private var voiceTest = AivaVoiceTest.shared
    @StateObject private var outputs = AivaOutputList()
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
                    Text("A soft light shows on the screen you're using while you hold the Aiva key, while she works out her answer and while she speaks on this Mac, then fades away. It never takes a click or the keyboard.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("Her voice") {
                    Picker("Speaker", selection: $settings.voice.place) {
                        Text(outputs.speakers?.name ?? "The Mac’s speakers (not available now)")
                            .tag(AivaVoicePlace.macSpeakers)
                        Text("Same as the Mac").tag(AivaVoicePlace.sameAsMac)
                        if !outputs.others.isEmpty || missingChoice != nil { Divider() }
                        ForEach(outputs.others, id: \.uid) { device in
                            Text(device.name).tag(AivaVoicePlace.device(uid: device.uid, name: device.name))
                        }
                        if let missingChoice {
                            Text("\(missingChoice) (not connected)").tag(settings.voice.place)
                        }
                    }
                    LabeledContent("Volume") {
                        HStack(spacing: 8) {
                            Image(systemName: "speaker.fill").foregroundStyle(.secondary).accessibilityHidden(true)
                            Slider(value: $settings.voice.volume, in: 0...1)
                                .accessibilityLabel("Her volume")
                                .accessibilityValue(volumeText)
                            Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary).accessibilityHidden(true)
                            Text(volumeText).monospacedDigit().foregroundStyle(.secondary)
                                .frame(width: 40, alignment: .trailing)
                        }
                    }
                    LabeledContent("Hear it once") {
                        Button(voiceTest.playing ? "Playing…" : "Test voice") { voiceTest.play(settings.voice) }
                            .disabled(voiceTest.playing)
                    }
                    if let problem = voiceTest.problem {
                        Text(problem).font(.caption).foregroundStyle(.orange)
                    }
                    Text("She speaks on this speaker at her own volume. The Mac’s sound output, its volume and whatever is playing stay as they are; other sound still goes quieter while she speaks. If this speaker isn’t the one the Mac is playing through, it’s unmuted and set to a steady level while she speaks, then put back. If this speaker isn’t there (the lid closed, unplugged), she speaks wherever the Mac’s sound goes. Test voice plays a short line in a Mac voice at this volume on this speaker.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .onAppear { outputs.start() }
                .onDisappear { outputs.stop() }

                Section("What Aiva gets") {
                    Text("Only the words you say with the Aiva key (heard on this Mac; the sound never leaves it), and whether you're at this Mac: awake, locked, screensaver, how long since you last typed or moved the mouse, sound muted and volume, a Zoom meeting, a zencastr.com tab open, and whether another app is using the microphone. Never your dictation, what's on screen, or which sites you visit.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
    }

    private var volumeText: String { "\(Int((settings.voice.volume * 100).rounded()))%" }

    /// The chosen speaker's name while it isn't connected, so the choice still shows.
    private var missingChoice: String? {
        guard case .device(let uid, let name) = settings.voice.place,
              !outputs.others.contains(where: { $0.uid == uid }) else { return nil }
        return name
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

/// The Mac's outputs, kept up to date while Settings shows them.
@MainActor
final class AivaOutputList: ObservableObject {
    @Published private(set) var speakers: AivaOutputDevice?
    @Published private(set) var others: [AivaOutputDevice] = []
    private var stopWatching: (() -> Void)?

    init() { refresh() }

    func start() {
        refresh()
        guard stopWatching == nil else { return }
        stopWatching = AivaSystem.watchDevices { [weak self] in self?.refresh() }
    }

    func stop() {
        stopWatching?()
        stopWatching = nil
    }

    private func refresh() {
        let all = AivaSystem.outputDevices()
        speakers = all.first(where: \.isMacSpeakers)
        others = AivaVoiceRoute.others(all)
    }
}
