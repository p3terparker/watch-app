import AppKit

// 3.28 — the "it's playing" mark on the panel's Now Playing row: three thin bars that bob like a level meter while the
// media plays (the look of Music's and Control Center's own indicator) and rest low and dimmed while it's paused. One
// repeating Core Animation per bar, no timer; with Reduce Motion they stand still at mixed heights.
final class PlayingBarsView: NSView {
    static let size = NSSize(width: 12, height: 12)
    private static let barWidth: CGFloat = 2.5, gap: CGFloat = 2
    private static let durations: [CFTimeInterval] = [0.55, 0.42, 0.68]   // out of step, so it reads as sound
    private static let still: [CGFloat] = [0.55, 1, 0.75]                 // Reduce Motion: a fixed "playing" shape
    private var bars: [CALayer] = []

    var playing = false { didSet { if playing != oldValue { refresh() } } }
    private(set) var isAnimating = false

    override init(frame: NSRect) {
        super.init(frame: NSRect(origin: frame.origin, size: Self.size))
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Self.size.width).isActive = true
        heightAnchor.constraint(equalToConstant: Self.size.height).isActive = true
        for i in 0..<3 {
            let bar = CALayer()
            bar.anchorPoint = CGPoint(x: 0.5, y: 0)
            bar.cornerRadius = Self.barWidth / 2
            bar.frame = CGRect(x: CGFloat(i) * (Self.barWidth + Self.gap), y: 0, width: Self.barWidth, height: Self.size.height)
            layer?.addSublayer(bar)
            bars.append(bar)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refresh() }

    private func refresh() {
        let colour = (playing ? NSColor.controlAccentColor : NSColor.tertiaryLabelColor)
        var cg = colour.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { cg = colour.cgColor }
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        isAnimating = playing && !still
        setAccessibilityLabel(playing ? "Playing" : "Paused")
        toolTip = playing ? "Playing" : "Paused"
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            bar.backgroundColor = cg
            bar.removeAnimation(forKey: "level")
            let rest: CGFloat = playing ? Self.still[i] : 0.3
            bar.transform = CATransform3DMakeScale(1, rest, 1)
            guard isAnimating else { continue }
            let bob = CABasicAnimation(keyPath: "transform.scale.y")
            bob.fromValue = 0.25; bob.toValue = 1
            bob.duration = Self.durations[i]
            bob.autoreverses = true
            bob.repeatCount = .infinity
            bob.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            bob.beginTime = CACurrentMediaTime() - Double(i) * 0.17
            bar.add(bob, forKey: "level")
        }
        CATransaction.commit()
    }
}
