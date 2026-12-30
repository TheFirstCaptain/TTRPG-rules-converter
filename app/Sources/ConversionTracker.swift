import AppKit

final class ConversionTracker: NSView {
    private var stages: [ReviewStep] = []

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: stages.contains { $0.done != nil } ? 76 : 58) }

    func update(_ entries: [ReviewStep]) {
        guard stages != entries else { return }
        stages = entries
        invalidateIntrinsicContentSize()
        let description = entries.map { stage in
            "\(stage.title): \(stage.status.rawValue) · \(stage.progressLabel) · \(stage.detail ?? "")"
        }.joined(separator: "\n")
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(description)
        toolTip = description
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !stages.isEmpty, bounds.width > 0 else { return }
        let bar = bounds.insetBy(dx: 1, dy: 1)
        let segmentWidth = bar.width / CGFloat(stages.count)
        let slant = min(9, segmentWidth / 8)
        let outline = NSBezierPath(roundedRect: bar, xRadius: 16, yRadius: 16)
        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        for (index, stage) in stages.enumerated() {
            let left = bar.minX + CGFloat(index) * segmentWidth
            let right = left + segmentWidth
            let shape = NSBezierPath()
            shape.move(to: NSPoint(x: left - (index == 0 ? 0 : slant), y: bar.minY))
            shape.line(to: NSPoint(x: right - (index == stages.count - 1 ? 0 : slant), y: bar.minY))
            shape.line(to: NSPoint(x: right + (index == stages.count - 1 ? 0 : slant), y: bar.maxY))
            shape.line(to: NSPoint(x: left + (index == 0 ? 0 : slant), y: bar.maxY))
            shape.close()
            let fill: NSColor
            let foreground: NSColor
            switch stage.status {
            case .done: fill = NSColor(srgbRed: 0.13, green: 0.45, blue: 0.28, alpha: 1); foreground = .white
            case .inProgress: fill = NSColor(srgbRed: 0.12, green: 0.36, blue: 0.66, alpha: 1); foreground = .white
            case .blocked: fill = NSColor(srgbRed: 0.64, green: 0.30, blue: 0.08, alpha: 1); foreground = .white
            case .pending: fill = .quaternaryLabelColor; foreground = .labelColor
            }
            fill.setFill()
            shape.fill()
            let marker = stage.status == .done ? "✓" : stage.status == .blocked ? "!" : String(index + 1)
            let center = left + segmentWidth / 2
            let showProgress = stages.contains { $0.done != nil }
            drawLabel(marker, center: center, y: bar.midY + (showProgress ? 12 : 3), font: .systemFont(ofSize: 15, weight: .semibold), color: foreground)
            drawLabel(stage.title, center: center, y: bar.midY - (showProgress ? 7 : 17), font: .systemFont(ofSize: 13, weight: .semibold), color: foreground)
            if showProgress {
                drawLabel(stage.progressLabel, center: center, y: bar.midY - 25, font: .systemFont(ofSize: 11), color: foreground)
            }
        }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let dividerColor = dark ? NSColor(srgbRed: 0.88, green: 0.85, blue: 0.80, alpha: 1)
            : NSColor(srgbRed: 0.97, green: 0.95, blue: 0.91, alpha: 1)
        dividerColor.setStroke()
        for index in 1..<stages.count {
            let boundary = bar.minX + CGFloat(index) * segmentWidth
            let divider = NSBezierPath()
            divider.move(to: NSPoint(x: boundary - slant, y: bar.minY))
            divider.line(to: NSPoint(x: boundary + slant, y: bar.maxY))
            divider.lineWidth = 2.5
            divider.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()
        NSColor.separatorColor.setStroke()
        outline.lineWidth = 1
        outline.stroke()
    }

    private func drawLabel(_ text: String, center: CGFloat, y: CGFloat, font: NSFont, color: NSColor) {
        let label = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        label.draw(at: NSPoint(x: center - label.size().width / 2, y: y))
    }
}
