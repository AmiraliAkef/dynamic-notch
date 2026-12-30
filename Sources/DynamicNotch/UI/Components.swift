import AppKit
import SwiftUI

/// Claude's starburst mark, drawn as rounded rays: orange while Claude is
/// working, otherwise white.
struct ClaudeMark: View {
    var working = false
    /// Turns slowly while working.
    var spins = true

    var body: some View {
        let color = working ? NotchTheme.claude : NotchTheme.textPrimary
        if working && spins && !DisplayOptions.reduceMotion {
            SpinningClaudeMark(color: NSColor(color))
        } else {
            Canvas { ctx, size in
                ctx.fill(Path(Self.path(in: size)), with: .color(color))
            }
        }
    }

    static func path(in size: CGSize) -> CGPath {
        let path = CGMutablePath()
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let radius = min(size.width, size.height) / 2
        let lengths: [CGFloat] = [1, 0.82, 0.95, 0.78, 1, 0.86, 0.92, 0.8, 0.98, 0.84, 0.9, 0.79]
        for (i, length) in lengths.enumerated() {
            let theta = (CGFloat(i) / CGFloat(lengths.count)) * 2 * .pi
            let ray = CGRect(x: -radius * 0.09, y: radius * 0.12,
                             width: radius * 0.18, height: radius * length - radius * 0.12)
            let transform = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: theta)
            path.addPath(CGPath(roundedRect: ray, cornerWidth: radius * 0.09, cornerHeight: radius * 0.09,
                                transform: nil), transform: transform)
        }
        return path
    }
}

/// The spinning mark is a Core Animation rotation, so the render server
/// animates it without waking the app every frame.
private struct SpinningClaudeMark: NSViewRepresentable {
    var color: NSColor

    func makeNSView(context: Context) -> LayerView {
        let view = LayerView()
        let shape = CAShapeLayer()
        view.layer?.addSublayer(shape)
        view.onLayout = { bounds in
            shape.frame = bounds
            shape.path = ClaudeMark.path(in: bounds.size)
            if shape.animation(forKey: "spin") == nil {
                let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                spin.fromValue = 0
                spin.toValue = -2 * Double.pi
                spin.duration = 4
                spin.repeatCount = .infinity
                spin.isRemovedOnCompletion = false
                shape.add(spin, forKey: "spin")
            }
        }
        return view
    }

    func updateNSView(_ view: LayerView, context: Context) {
        (view.layer?.sublayers?.first as? CAShapeLayer)?.fillColor = color.cgColor
    }
}

/// Layer-backed NSView that reports layout so sublayers can follow its bounds.
final class LayerView: NSView {
    var onLayout: ((CGRect) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        onLayout?(bounds)
        CATransaction.commit()
    }
}

/// Equalizer bars that follow the playing audio (see AudioVisualizer), with a
/// canned animation as fallback and flat bars when paused.
///
/// Drawn with Core Animation layers driven by a display link: animating it
/// through SwiftUI re-rendered the whole notch every frame (~10% CPU).
struct Waveform: NSViewRepresentable {
    var playing: Bool
    var color: Color
    var bars = 4

    func makeNSView(context: Context) -> WaveformView {
        WaveformView(bars: bars)
    }

    func updateNSView(_ view: WaveformView, context: Context) {
        view.color = NSColor(color)
        view.playing = playing
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: WaveformView, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }
}

final class WaveformView: NSView {
    private let barWidth: CGFloat = 3
    private let spacing: CGFloat = 2
    private let height: CGFloat = 16
    private var barLayers: [CALayer] = []
    private var link: CADisplayLink?

    var color: NSColor = .white {
        didSet { barLayers.forEach { $0.backgroundColor = color.cgColor } }
    }

    var playing = false {
        didSet {
            guard playing != oldValue else { return }
            updateLink()
            tick()
        }
    }

    init(bars: Int) {
        super.init(frame: .zero)
        wantsLayer = true
        for _ in 0..<bars {
            let bar = CALayer()
            bar.cornerRadius = barWidth / 2
            bar.backgroundColor = color.cgColor
            layer?.addSublayer(bar)
            barLayers.append(bar)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: CGFloat(barLayers.count) * (barWidth + spacing) - spacing, height: height)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateLink()
        tick()
    }

    override func layout() {
        super.layout()
        tick()
    }

    private func updateLink() {
        if playing, !DisplayOptions.reduceMotion, window != nil, link == nil {
            let link = displayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            self.link = link
        } else if !playing || window == nil {
            link?.invalidate()
            link = nil
        }
    }

    @objc private func tick() {
        let count = barLayers.count
        let live = playing ? AudioVisualizer.shared.levels.current(count: count) : nil
        let t = CACurrentMediaTime()
        let total = intrinsicContentSize.width
        var x = (bounds.width - total) / 2

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in barLayers.enumerated() {
            let level: Double = if let live {
                0.15 + 0.85 * Double(live[i])
            } else if playing {
                0.35 + 0.65 * abs(sin(t * (3.1 + Double(i) * 0.9) + Double(i) * 1.7))
            } else {
                0.2
            }
            let h = max(barWidth, height * level)
            bar.frame = CGRect(x: x, y: (bounds.height - h) / 2, width: barWidth, height: h)
            x += barWidth + spacing
        }
        CATransaction.commit()
    }
}

struct AppIcon: View {
    var bundleID: String?
    var size: CGFloat

    var body: some View {
        if let icon = Self.icon(for: bundleID) {
            Image(nsImage: icon).resizable().frame(width: size, height: size)
        }
    }

    static func icon(for bundleID: String?) -> NSImage? {
        guard let bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

struct BannerIconView: View {
    var icon: Banner.Icon
    var tint: Color
    var size: CGFloat

    var body: some View {
        switch icon {
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: size * 0.72, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
        case .hand:
            ClaudeHand(style: .disc)
        case .claude:
            // Finished, or set up: nothing is running.
            ClaudeMark().frame(width: size * 0.82, height: size * 0.82).frame(width: size, height: size)
        case .app(let bundle):
            AppIcon(bundleID: bundle, size: size)
        case .image(let image):
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        }
    }
}

/// A product image (no rounded clip, product shots have their own shape),
/// or a large symbol when there is no image for the device.
struct DeviceImageView: View {
    var icon: Banner.Icon
    var size: CGFloat

    var body: some View {
        switch icon {
        case .image(let image):
            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: 52, weight: .regular))
                .minimumScaleFactor(0.5)
                .foregroundStyle(NotchTheme.textPrimary)
                .frame(width: size, height: size)
        default:
            BannerIconView(icon: icon, tint: NotchTheme.textPrimary, size: size)
        }
    }
}

/// Three dots fading in sequence for "working" (Core Animation, no per-frame work).
struct WorkingDots: NSViewRepresentable {
    var color: Color

    func makeNSView(context: Context) -> LayerView {
        let view = LayerView()
        let dots = (0..<3).map { i -> CALayer in
            let dot = CALayer()
            dot.cornerRadius = 2.25
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.3
            fade.toValue = 1
            fade.duration = 0.45
            fade.autoreverses = true
            fade.repeatCount = .infinity
            fade.beginTime = CACurrentMediaTime() + Double(i) * 0.18
            fade.fillMode = .backwards
            fade.isRemovedOnCompletion = false
            if !DisplayOptions.reduceMotion { dot.add(fade, forKey: "fade") }
            view.layer?.addSublayer(dot)
            return dot
        }
        view.onLayout = { bounds in
            let size: CGFloat = 4.5, gap: CGFloat = 3
            var x = (bounds.width - (3 * size + 2 * gap)) / 2
            for dot in dots {
                dot.frame = CGRect(x: x, y: (bounds.height - size) / 2, width: size, height: size)
                x += size + gap
            }
        }
        return view
    }

    func updateNSView(_ view: LayerView, context: Context) {
        view.layer?.sublayers?.forEach { $0.backgroundColor = NSColor(color).cgColor }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LayerView, context: Context) -> CGSize? {
        CGSize(width: 22, height: 10)
    }
}

/// A device's battery: a ring with its letter (or a bolt), then the percentage.
struct BatteryGauge: View {
    var gauge: Banner.Gauge

    private var color: Color {
        if gauge.charging { return NotchTheme.power }
        return gauge.percent <= 20 ? NotchTheme.problem : NotchTheme.textPrimary
    }

    var body: some View {
        HStack(spacing: 7) {
            NotchRing(progress: Double(gauge.percent) / 100, size: 24, lineWidth: 3, tint: color) {
                if gauge.charging {
                    Image(systemName: "bolt.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(color)
                } else if !gauge.label.isEmpty {
                    Text(gauge.label.prefix(1)).font(.system(size: 11, weight: .bold, design: .rounded))
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("\(gauge.percent)%").font(NotchTheme.Fonts.value)
                if !gauge.label.isEmpty {
                    Text(gauge.label).font(NotchTheme.Fonts.caption).foregroundStyle(NotchTheme.textSecondary)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(gauge.label.isEmpty ? "Battery" : gauge.label) \(gauge.percent) percent\(gauge.charging ? ", charging" : "")")
    }
}

/// White arc that turns while a command runs (Core Animation, no per-frame work).
struct Spinner: NSViewRepresentable {
    func makeNSView(context: Context) -> LayerView {
        let view = LayerView()
        let arc = CAShapeLayer()
        arc.fillColor = nil
        arc.strokeColor = NSColor.white.cgColor
        arc.lineWidth = 2
        arc.lineCap = .round
        arc.strokeEnd = 0.7
        view.layer?.addSublayer(arc)
        view.onLayout = { bounds in
            arc.frame = bounds
            arc.path = CGPath(ellipseIn: bounds.insetBy(dx: 1, dy: 1), transform: nil)
            if arc.animation(forKey: "spin") == nil, !DisplayOptions.reduceMotion {
                let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                spin.fromValue = 0
                spin.toValue = -2 * Double.pi
                spin.duration = 1
                spin.repeatCount = .infinity
                spin.isRemovedOnCompletion = false
                arc.add(spin, forKey: "spin")
            }
        }
        return view
    }

    func updateNSView(_ view: LayerView, context: Context) {}
}
