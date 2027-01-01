import AppKit
import SwiftUI

// MARK: - Floating HUD

/// JamesLaws.com magenta (#E91E63).
private let hudMagenta = Color.loquiMagenta

private enum VoiceKeyHUDPhase { case listening, finishing, done }

/// Non-activating borderless panel pinned bottom-center. Presence-forward: a
/// magenta dot + a live waveform driven by the mic level while listening, then
/// a brief checkmark + the cleaned, pasted text. Never takes focus, so the
/// frontmost app keeps it and receives the synthesized ⌘V.
@MainActor
final class VoiceKeyHUD {
    private var panel: NSPanel?
    private let model = VoiceKeyHUDModel()
    private var hideWork: Task<Void, Never>?

    /// `destination` names where the words will go ("To Aiva", "Typing"); nil
    /// shows none.
    func show(destination: String?) {
        hideWork?.cancel()
        model.reset()
        model.destination = destination ?? ""
        model.phase = .listening
        ensurePanel()
        position()
        panel?.orderFrontRegardless()
    }

    func push(level: Double) { model.push(level) }

    /// A small warning beside the waveform while you speak. The dictation goes on.
    func warn(_ message: String) { model.warning = message }

    func finishing() {
        hideWork?.cancel()
        model.phase = .finishing
        ensurePanel()
        panel?.orderFrontRegardless()
    }

    /// Confirm the dictation. When it pasted into a real text field, the text is
    /// already on screen — so just a quick checkmark, no redundant copy. Only
    /// when there was no paste target do we surface the text (it's on the
    /// clipboard) so it isn't lost.
    func finished(label: String = "Pasted") {
        present(text: "", label: label, error: false, seconds: 0.9)
    }

    /// A brief notice (e.g. a permission problem), then fade.
    func notice(_ message: String, seconds: Double = 1.8) {
        present(text: message, label: "", error: true, seconds: seconds)
    }

    private func present(text: String, label: String, error: Bool, seconds: Double) {
        hideWork?.cancel()
        model.resultText = text
        model.doneLabel = label
        model.doneIsError = error
        model.phase = .done
        ensurePanel()
        position()
        panel?.orderFrontRegardless()
        hideWork = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            hide()
        }
    }

    func hide() { panel?.orderOut(nil) }

    private func ensurePanel() {
        guard panel == nil else { return }
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 260),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = NSHostingView(rootView: VoiceKeyHUDView(model: model))
        panel = p
    }

    private func position() {
        guard let panel, let screen = NSScreen.main else { return }
        let frame = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(
            x: frame.midX - panel.frame.width / 2,
            y: frame.minY + 56
        ))
    }
}

@MainActor
private final class VoiceKeyHUDModel: ObservableObject {
    static let barCount = 21   // odd, so there's a true center

    @Published var phase: VoiceKeyHUDPhase = .listening
    @Published var level: Double = 0
    @Published var resultText = ""      // shown only when there's no paste target
    @Published var doneLabel = ""       // "Pasted" / "On clipboard"
    @Published var doneIsError = false
    @Published var destination = ""     // where the words in progress will go
    @Published var warning = ""         // a problem that doesn't stop the dictation

    func reset() {
        level = 0
        resultText = ""
        warning = ""
    }

    /// Latest mic amplitude (0…1), lightly smoothed so the waveform swells and
    /// settles instead of snapping frame to frame.
    func push(_ newLevel: Double) {
        let l = min(1, max(0, newLevel))
        level = level * 0.25 + l * 0.75   // responsive, only light smoothing
    }
}

private struct VoiceKeyHUDView: View {
    @ObservedObject var model: VoiceKeyHUDModel
    @State private var pulse = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            pill
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .environment(\.colorScheme, .dark)
    }

    private var pill: some View {
        HStack(spacing: 14) {
            switch model.phase {
            case .listening, .finishing:
                // Brand-cohesive: the live waveform sits between magenta quote
                // marks — your voice, captured as a quote (echoes the app icon).
                Image(systemName: "quote.opening")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(hudMagenta)
                    .opacity(pulse ? 0.5 : 1)
                    .onAppear {
                        withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) {
                            pulse = true
                        }
                    }
                if model.phase == .finishing {
                    // Distinct "processing" look so it doesn't read as still-listening.
                    ProgressView().controlSize(.small).tint(hudMagenta).frame(width: 56, height: 28)
                } else {
                    waveform
                }
                Image(systemName: "quote.closing")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(hudMagenta)
                    .opacity(pulse ? 0.5 : 1)
                if !model.destination.isEmpty {
                    Text(model.destination.uppercased())
                        .font(.system(size: 11, weight: .bold))
                        .tracking(2)
                        .foregroundStyle(.white.opacity(0.92))
                }
                if !model.warning.isEmpty {
                    Label(model.warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                }
            case .done:
                Image(systemName: model.doneIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(hudMagenta)
                if !model.resultText.isEmpty {
                    Text(model.resultText)
                        .font(.system(size: 15, design: .serif))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(8)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 480, alignment: .leading)
                }
                if !model.doneLabel.isEmpty {
                    Text(model.doneLabel.uppercased())
                        .font(.system(size: 10, weight: .bold))
                        .tracking(2)
                        .foregroundStyle(hudMagenta.opacity(0.85))
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 13)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(hudMagenta.opacity(0.22), lineWidth: 1)
        )
        .fixedSize()
    }

    private var waveform: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<VoiceKeyHUDModel.barCount, id: \.self) { i in
                    Capsule()
                        .fill(hudMagenta)
                        .frame(width: 3.5, height: barHeight(i, t))
                }
            }
            .frame(height: 32)
        }
    }

    /// Symmetric, center-weighted waveform: a bell envelope (tallest in the
    /// middle, shorter at the edges) whose overall amplitude swells with your
    /// live mic level, plus a per-bar oscillation so it shimmers like a real
    /// voice instead of scrolling past. 3pt floor reads as a baseline at rest.
    private func barHeight(_ i: Int, _ t: Double) -> CGFloat {
        let n = Double(VoiceKeyHUDModel.barCount)
        let c = (n - 1) / 2
        let d = abs(Double(i) - c) / c                  // 0 at center → 1 at edges
        let env = 0.3 + 0.7 * cos(d * .pi / 2)          // bell: 1 center, 0.3 edges
        let osc = 0.2 + 0.8 * (0.5 + 0.5 * sin(t * 9 + Double(i) * 0.85))
        let amp = pow(model.level, 0.45)                // gamma-boosted live level
        return CGFloat(3 + 33 * env * (0.05 + amp * 0.95) * osc)
    }
}
