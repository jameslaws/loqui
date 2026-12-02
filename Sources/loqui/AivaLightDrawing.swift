import AppKit
import QuartzCore

// The Fireflies look from the plan (plans/aiva-presence-orb, mockups/presence.html):
// a loose cloud of small lights that gathers out of nothing, swells with your
// voice, circles in rings while she thinks, pulses with her words and scatters.

/// One colour, 0…255 a channel.
struct AivaRGB: Equatable, Hashable {
    var r: Double, g: Double, b: Double

    init(_ hex: UInt32) {
        r = Double((hex >> 16) & 0xff); g = Double((hex >> 8) & 0xff); b = Double(hex & 0xff)
    }

    init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }

    func cg(_ alpha: Double) -> CGColor {
        CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: min(1, max(0, alpha)))
    }
}

enum AivaFireflies {
    /// How much bigger than the plan's drawing it is: James asked for two to
    /// three times.
    static let size = 2.5
    /// The window's side and the cloud's radius, in points.
    static let side = CGFloat(260 * size)
    static let radius = 34 * size
    /// How far from its middle the light reaches at its biggest, swollen with
    /// a loud voice: what has to stay on screen.
    static let reach = CGFloat(radius * 2)

    /// Her colours: listening in the app's pink, thinking violet, speaking the
    /// app's green. Three of each, for light and dark.
    static let palette: [Bool: [[AivaRGB]]] = [
        true: [[AivaRGB(0xff2f7d), AivaRGB(0xff7eb0), AivaRGB(0xffa27a)],
               [AivaRGB(0x8466ff), AivaRGB(0x4f8dff), AivaRGB(0xcc6bff)],
               [AivaRGB(0x16d6a2), AivaRGB(0x3ccaff), AivaRGB(0x8df2c9)]],
        false: [[AivaRGB(0xe91e63), AivaRGB(0xff4f86), AivaRGB(0xff7a4d)],
                [AivaRGB(0x6544ff), AivaRGB(0x2f74ff), AivaRGB(0xa845f2)],
                [AivaRGB(0x0aa97e), AivaRGB(0x169fe0), AivaRGB(0x2fc596)]],
    ]

    /// Colour `i` (0…2) of this moment: the states' colours, mixed by how
    /// much of each is showing.
    static func colour(_ m: AivaLightMoment, dark: Bool, _ i: Int) -> AivaRGB {
        let set = palette[dark]!
        let w = [m.listen, m.think, m.speak]
        let sum = w.reduce(0, +)
        let total = sum > 0 ? sum : 1
        let weights = sum > 0 ? w : [1, 0, 0]
        func channel(_ k: KeyPath<AivaRGB, Double>) -> Double {
            (0..<3).reduce(0) { $0 + set[$1][i][keyPath: k] * weights[$1] } / total
        }
        return AivaRGB(r: channel(\.r).rounded(), g: channel(\.g).rounded(), b: channel(\.b).rounded())
    }

    private struct Mote {
        let sx, sy, sz: Double      // home on a sphere
        let ring: Int, ra: Double   // home on one of three rings while she thinks
        let seed, dx, dy: Double
        let c: Int
    }

    private static let motes: [Mote] = (0..<170).map { i in
        let n = 170.0, d = Double(i)
        let y = 1 - (2 * (d + 0.5)) / n, r = (1 - y * y).squareRoot(), th = d * 2.399963
        let ring = i % 3
        return Mote(sx: cos(th) * r, sy: y, sz: sin(th) * r,
                    ring: ring, ra: (d / n) * .pi * 2 * 3 + Double(ring),
                    seed: AivaNoise.hash(d * 3.3), dx: AivaNoise.hash(d * 7.1) * 2 - 1,
                    dy: AivaNoise.hash(d * 5.9) * 2 - 1, c: i % 3)
    }

    private static let tilts: [(Double, Double)] = [(0.5, 0.2), (-0.6, 1.1), (0.15, 2.2)]

    /// Draw one frame, centred on `center`, in a top-down context.
    @MainActor
    static func draw(_ ctx: CGContext, center: CGPoint, frame f: AivaLightFrame, dark: Bool) {
        let m = f.moment
        let p = m.p
        guard p > 0.001 else { return }
        let R = radius, cx = Double(center.x), cy = Double(center.y)
        // Reduce Motion: the shape and place hold still; colour and fading
        // change, and it swells gently with the talking, never pulsing.
        let t = f.still ? 5 : f.t
        let spin = f.still ? 2 : f.spin
        let think = f.still ? 0 : m.think
        let lvl = f.still ? 0 : m.mic * m.listen + m.voice * m.speak
        let leaving = f.still ? 0 : m.leaving
        let gather = f.still ? 1 : aivaSmooth(0, 1, p)
        // It swells with the voice it speaks, a third bigger at its loudest,
        // and further with yours, so each syllable you say visibly pushes it.
        let swell = f.still ? 1 + 0.12 * m.calm * (m.listen + m.speak)
            : 1 + 0.32 * m.voice * m.speak + 0.6 * m.mic * m.listen
        // Silence is dimmer than talking while it listens or speaks; thinking keeps its light.
        let bright = 0.75 + 0.45 * lvl - 0.15 * (m.listen + m.speak) * (1 - lvl)

        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setBlendMode(dark ? .plusLighter : .normal)

        // A faint glow at the middle so the cloud reads as one thing.
        let glow = colour(m, dark: dark, 0)
        let glowAlpha = (dark ? 0.2 : 0.1) * p * (1 - m.leaving) * (0.8 + 0.6 * lvl)
        if let gradient = CGGradient(colorsSpace: nil, colors: [glow.cg(glowAlpha), glow.cg(0)] as CFArray,
                                     locations: [0, 1]) {
            ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                   endCenter: center, endRadius: R * 1.9 * swell, options: [])
        }

        let cr = cos(spin), sr = sin(spin)
        let colours = (0..<3).map { colour(m, dark: dark, $0) }
        for q in motes {
            // Home: on a sphere, or on one of three tilted rings while she thinks.
            let (tx, tz) = tilts[q.ring]
            let turn = q.ra + t * 0.9 * (q.ring % 2 == 1 ? 1 : -1)
            let rx = cos(turn), ry = sin(turn)
            var hx = rx, hy = ry * cos(tx), hz = ry * sin(tx)
            let hx2 = hx * cos(tz) - hy * sin(tz), hy2 = hx * sin(tz) + hy * cos(tz)
            hx = mix(q.sx, hx2 * 1.05, think); hy = mix(q.sy, hy2 * 1.05, think); hz = mix(q.sz, hz, think)
            // It turns slowly.
            let x = hx * cr + hz * sr, z = -hx * sr + hz * cr, y = hy
            // The whole cloud swells with the voice. Speaking, waves also run
            // out from the middle with her words; listening, the lights stir
            // as they hear yours.
            let wave = 1 + (f.still ? 0 : m.speak * m.voice) * 0.3 * (0.5 + 0.5 * sin(t * 9 - abs(y) * 5 + q.seed * 2))
            let drift = R * (0.1 + 0.9 * (1 - gather) + 2.6 * leaving)
            let wob = 0.18 * R * (1 + (f.still ? 0 : 0.7 * m.listen * m.mic))
            let px = cx + x * R * wave * swell + (AivaNoise.value(t * 0.6 + q.seed * 40) - 0.5) * wob + q.dx * drift
            let py = cy + y * R * wave * swell + (AivaNoise.value(t * 0.6 + q.seed * 70) - 0.5) * wob
                + q.dy * drift - leaving * R * 0.8 * q.seed
            let depth = (z + 1) / 2
            let twinkle = 0.65 + 0.35 * sin(t * (2 + q.seed * 3) + q.seed * 20)
            let a = p * (0.25 + 0.75 * depth) * twinkle * bright * (1 - 0.9 * m.leaving)
            let s = ((dark ? 4.2 : 3.6) + 4.8 * depth + 3 * lvl * depth) * size
            ctx.setAlpha(min(1, max(0, a)))
            ctx.draw(sprite(colours[q.c], dark: dark), in: CGRect(x: px - s / 2, y: py - s / 2, width: s, height: s))
        }
    }

    private static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

    // One small soft dot per colour, drawn once and reused.
    @MainActor private static var sprites: [AivaRGB: CGImage] = [:]
    @MainActor private static var darkSprites: [AivaRGB: CGImage] = [:]

    @MainActor
    private static func sprite(_ c: AivaRGB, dark: Bool) -> CGImage {
        if let image = dark ? darkSprites[c] : sprites[c] { return image }
        // Colours crossfade through many in-between values; keep only the recent ones.
        if sprites.count + darkSprites.count > 96 { sprites = [:]; darkSprites = [:] }
        let size = 32
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let heart = dark ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            : AivaRGB(r: c.r * 0.7, g: c.g * 0.7, b: c.b * 0.7).cg(1)
        let gradient = CGGradient(colorsSpace: space,
                                  colors: [heart, c.cg(1), c.cg(0.28), c.cg(0)] as CFArray,
                                  locations: [0, 0.22, 0.55, 1])!
        let mid = CGPoint(x: 16, y: 16)
        ctx.drawRadialGradient(gradient, startCenter: mid, startRadius: 0, endCenter: mid, endRadius: 16, options: [])
        let image = ctx.makeImage()!
        if dark { darkSprites[c] = image } else { sprites[c] = image }
        return image
    }
}

// MARK: - The window

/// The light's window: borderless, never takes focus or clicks, on every Space
/// and over full-screen apps. It shows in screen shares and recordings like
/// any window: people can see you're talking to her.
/// It draws only while shown.
@MainActor
final class AivaLightWindow: NSObject {
    let panel: NSPanel
    private let view = AivaLightView(frame: NSRect(x: 0, y: 0, width: AivaFireflies.side, height: AivaFireflies.side))
    private var link: CADisplayLink?
    private let onFrame: (CFTimeInterval) -> AivaLightFrame?
    private(set) var framesDrawn = 0

    var isShowing: Bool { link != nil }

    init(onFrame: @escaping (CFTimeInterval) -> AivaLightFrame?) {
        self.onFrame = onFrame
        panel = NSPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        super.init()
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = view
    }

    /// Show on the screen in use, where Settings says.
    func show(at place: AivaLightPlace) {
        let screen = NSScreen.main ?? NSScreen.screens.first
        if let screen {
            panel.setFrame(place.frame(side: AivaFireflies.side, reach: AivaFireflies.reach,
                                       visible: screen.visibleFrame), display: false)
        }
        framesDrawn = 0
        view.current = nil
        panel.orderFrontRegardless()
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func hide() {
        link?.invalidate()
        link = nil
        panel.orderOut(nil)
        view.current = nil
        view.redraw()           // nothing left over for next time
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let frame = onFrame(link.timestamp) else { return }
        let dark = panel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        // Held still (Reduce Motion), an unchanged frame isn't drawn again.
        if frame.still, let shown = view.current, shown.stillLook == frame.stillLook, view.dark == dark { return }
        view.current = frame
        view.dark = dark
        view.redraw()
        framesDrawn += 1
    }
}

/// Draws the light into its own layer at one pixel a point. Its lights are
/// soft, so on a Retina screen this looks the same as full resolution and
/// takes about a third of the work at this size.
private final class AivaLightView: NSView {
    var current: AivaLightFrame? { get { painter.current } set { painter.current = newValue } }
    var dark: Bool { get { painter.dark } set { painter.dark = newValue } }
    private let canvas = CALayer()
    private let painter = Painter()

    override init(frame: NSRect) {
        super.init(frame: frame)
        canvas.frame = bounds
        canvas.contentsScale = 1
        canvas.isOpaque = false
        canvas.delegate = painter
        layer = canvas          // the view hosts this layer, so AppKit leaves its scale alone
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func redraw() { canvas.setNeedsDisplay() }

    private final class Painter: NSObject, CALayerDelegate {
        var current: AivaLightFrame?
        var dark = true

        func draw(_ layer: CALayer, in ctx: CGContext) {
            ctx.clear(layer.bounds)
            guard let current else { return }
            // Top-down, as the plan's drawing is.
            ctx.translateBy(x: 0, y: layer.bounds.height)
            ctx.scaleBy(x: 1, y: -1)
            MainActor.assumeIsolated {
                AivaFireflies.draw(ctx, center: CGPoint(x: layer.bounds.midX, y: layer.bounds.midY),
                                   frame: current, dark: dark)
            }
        }

        /// Each frame replaces the last at once, with no fade between them.
        func action(for layer: CALayer, forKey event: String) -> CAAction? { NSNull() }
    }
}
