import AppKit

// MARK: - Palette

enum Palette {
    static let green = NSColor.systemGreen, yellow = NSColor.systemYellow, orange = NSColor.systemOrange,
               red = NSColor.systemRed, blue = NSColor.systemBlue, purple = NSColor.systemPurple,
               pink = NSColor.systemPink, teal = NSColor.systemTeal, indigo = NSColor.systemIndigo, gray = NSColor.systemGray

    /// Green → yellow → orange → red as a load/temperature value rises.
    static func level(_ v: Double, warn: Double = 0.6, bad: Double = 0.85) -> NSColor {
        v >= bad ? red : v >= warn ? orange : v >= warn * 0.75 ? yellow : green
    }
    static func temp(_ t: Double?) -> NSColor {
        guard let t else { return .secondaryLabelColor }
        return t >= 90 ? red : t >= 80 ? orange : t >= 65 ? yellow : green
    }
}

// MARK: - Raycast-style icon tile

enum Icon {
    private static var cache: [String: NSImage] = [:]

    /// A rounded square in `color` with a white SF Symbol, like Raycast's command icons.
    static func tile(_ symbol: String, _ color: NSColor, size: CGFloat = 20) -> NSImage {
        let key = "\(symbol)|\(color.description)|\(size)"
        if let i = cache[key] { return i }
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
            let path = NSBezierPath(roundedRect: r, xRadius: size * 0.24, yRadius: size * 0.24)
            let g = NSGradient(starting: color.blended(withFraction: 0.18, of: .white) ?? color, ending: color)
            g?.draw(in: path, angle: -90)
            let cfg = NSImage.SymbolConfiguration(pointSize: size * 0.52, weight: .semibold)
                .applying(.init(paletteColors: [.white]))
            if let s = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
                let sz = s.size
                s.draw(in: NSRect(x: (size - sz.width) / 2, y: (size - sz.height) / 2, width: sz.width, height: sz.height))
            }
            return true
        }
        cache[key] = img
        return img
    }

    static func symbol(_ name: String, _ color: NSColor = .secondaryLabelColor, size: CGFloat = 13, weight: NSFont.Weight = .regular) -> NSImage? {
        let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: weight).applying(.init(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
    }
}

// MARK: - Labels

func label(_ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = .labelColor, mono: Bool = false) -> NSTextField {
    let l = NSTextField(labelWithString: text)
    l.font = mono ? .monospacedDigitSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
    l.textColor = color
    l.lineBreakMode = .byTruncatingTail
    return l
}

func wrappingLabel(_ text: String, size: CGFloat = 12, color: NSColor = .secondaryLabelColor) -> NSTextField {
    let l = NSTextField(wrappingLabelWithString: text)
    l.font = .systemFont(ofSize: size)
    l.textColor = color
    l.isSelectable = false
    return l
}

/// A key cap such as "⌘K" or "↵", drawn like Raycast's footer hints.
final class KeyCap: NSView {
    var text: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    init(_ text: String) { self.text = text; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    private var attrs: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor]
    }
    override var intrinsicContentSize: NSSize {
        let w = (text as NSString).size(withAttributes: attrs).width
        return NSSize(width: max(20, ceil(w) + 10), height: 20)
    }
    override func draw(_ r: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.08).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5).fill()
        let s = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: NSPoint(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2), withAttributes: attrs)
    }
}

/// Small rounded tag ("Critical", "Running", "4.2 GB") with a tinted background.
final class TagView: NSView {
    var text: String; var color: NSColor
    init(_ text: String, color: NSColor) { self.text = text; self.color = color; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    private var attrs: [NSAttributedString.Key: Any] { [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: color] }
    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil((text as NSString).size(withAttributes: attrs).width) + 14, height: 18)
    }
    override func draw(_ r: NSRect) {
        color.withAlphaComponent(0.16).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        let s = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: NSPoint(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2), withAttributes: attrs)
    }
}

// MARK: - Charts

/// Filled line chart for a 0…1 series (CPU history) or any series with a fixed max.
final class SparklineView: NSView {
    var values: [Double] = [] { didSet { needsDisplay = true } }
    var maxValue: Double = 1
    var minValue: Double = 0
    var color: NSColor = Palette.blue
    var capacity = 90
    override func draw(_ r: NSRect) {
        let b = bounds
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        NSBezierPath(roundedRect: b, xRadius: 6, yRadius: 6).fill()
        NSColor.labelColor.withAlphaComponent(0.06).setStroke()
        for f in [0.25, 0.5, 0.75] {
            let p = NSBezierPath(); p.move(to: NSPoint(x: 0, y: b.height * f)); p.line(to: NSPoint(x: b.width, y: b.height * f))
            p.lineWidth = 1; p.stroke()
        }
        guard values.count > 1 else { return }
        let step = b.width / CGFloat(max(capacity - 1, 1))
        let x0 = b.width - step * CGFloat(values.count - 1)
        func y(_ v: Double) -> CGFloat { CGFloat((min(max(v, minValue), maxValue) - minValue) / max(maxValue - minValue, 0.0001)) * (b.height - 4) + 2 }
        let line = NSBezierPath()
        for (i, v) in values.enumerated() {
            let p = NSPoint(x: x0 + CGFloat(i) * step, y: y(v))
            i == 0 ? line.move(to: p) : line.line(to: p)
        }
        let fill = line.copy() as! NSBezierPath
        fill.line(to: NSPoint(x: b.width, y: 0)); fill.line(to: NSPoint(x: x0, y: 0)); fill.close()
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: b, xRadius: 6, yRadius: 6).addClip()
        NSGradient(starting: color.withAlphaComponent(0.35), ending: color.withAlphaComponent(0.02))?.draw(in: fill, angle: -90)
        color.setStroke(); line.lineWidth = 1.5; line.lineJoinStyle = .round; line.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Horizontal stacked bar: segments of (value, color) out of `total`.
final class StackBar: NSView {
    var segments: [(Double, NSColor)] = [] { didSet { needsDisplay = true } }
    var total: Double = 1
    override func draw(_ r: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor.labelColor.withAlphaComponent(0.08).setFill(); path.fill()
        NSGraphicsContext.saveGraphicsState(); path.addClip()
        var x: CGFloat = 0
        for (v, c) in segments {
            let w = CGFloat(v / max(total, 1)) * bounds.width
            c.setFill(); NSRect(x: x, y: 0, width: w, height: bounds.height).fill()
            x += w
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// A row of vertical bars, one per logical core (or per sensor), with optional labels underneath.
final class BarsView: NSView {
    var values: [Double] = [] { didSet { needsDisplay = true } }
    var colorFor: (Double) -> NSColor = { Palette.level($0) }
    var labels: [String] = []
    override func draw(_ r: NSRect) {
        guard !values.isEmpty else { return }
        let labelH: CGFloat = labels.isEmpty ? 0 : 13
        let gap: CGFloat = 4
        let w = (bounds.width - gap * CGFloat(values.count - 1)) / CGFloat(values.count)
        let h = bounds.height - labelH
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular),
                                                     .foregroundColor: NSColor.tertiaryLabelColor]
        for (i, v) in values.enumerated() {
            let x = CGFloat(i) * (w + gap)
            let bg = NSRect(x: x, y: labelH, width: w, height: h)
            NSColor.labelColor.withAlphaComponent(0.07).setFill()
            NSBezierPath(roundedRect: bg, xRadius: 2.5, yRadius: 2.5).fill()
            let fh = max(2, CGFloat(min(max(v, 0), 1)) * h)
            colorFor(v).setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: labelH, width: w, height: fh), xRadius: 2.5, yRadius: 2.5).fill()
            if i < labels.count {
                let s = (labels[i] as NSString).size(withAttributes: attrs)
                (labels[i] as NSString).draw(at: NSPoint(x: x + (w - s.width) / 2, y: 0), withAttributes: attrs)
            }
        }
    }
}

/// Ring gauge with a value in the middle.
final class RingView: NSView {
    var value: Double = 0 { didSet { needsDisplay = true } }
    var color: NSColor = Palette.blue
    var text = "" { didSet { needsDisplay = true } }
    var caption = ""
    override func draw(_ r: NSRect) {
        let d = min(bounds.width, bounds.height) - 6
        let c = NSPoint(x: bounds.midX, y: bounds.midY)
        let bg = NSBezierPath(); bg.appendArc(withCenter: c, radius: d / 2, startAngle: 0, endAngle: 360)
        bg.lineWidth = 5; NSColor.labelColor.withAlphaComponent(0.08).setStroke(); bg.stroke()
        let fg = NSBezierPath()
        fg.appendArc(withCenter: c, radius: d / 2, startAngle: 90, endAngle: 90 - 360 * CGFloat(min(max(value, 0), 1)), clockwise: true)
        fg.lineWidth = 5; fg.lineCapStyle = .round; color.setStroke(); fg.stroke()
        let a1: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: d * 0.22, weight: .semibold), .foregroundColor: NSColor.labelColor]
        let a2: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor]
        let s1 = (text as NSString).size(withAttributes: a1), s2 = (caption as NSString).size(withAttributes: a2)
        let total = s1.height + (caption.isEmpty ? 0 : s2.height - 2)
        (text as NSString).draw(at: NSPoint(x: c.x - s1.width / 2, y: c.y - total / 2 + (caption.isEmpty ? 0 : s2.height - 2)), withAttributes: a1)
        if !caption.isEmpty { (caption as NSString).draw(at: NSPoint(x: c.x - s2.width / 2, y: c.y - total / 2), withAttributes: a2) }
    }
}

/// Rounded card used on the Vitals dashboard.
final class CardView: NSView {
    let titleLabel: NSTextField
    let valueLabel: NSTextField
    init(title: String, symbol: String, color: NSColor) {
        titleLabel = label(title.uppercased(), size: 10.5, weight: .semibold, color: .secondaryLabelColor)
        valueLabel = label("", size: 11, weight: .medium, color: .secondaryLabelColor, mono: true)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.045).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
        let icon = NSImageView(image: Icon.tile(symbol, color, size: 16))
        for v in [icon, titleLabel, valueLabel] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        valueLabel.alignment = .right
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            icon.topAnchor.constraint(equalTo: topAnchor, constant: 11),
            icon.widthAnchor.constraint(equalToConstant: 16), icon.heightAnchor.constraint(equalToConstant: 16),
            titleLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            titleLabel.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            valueLabel.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            valueLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 8),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.045).cgColor
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
    }
    /// Content area below the card header.
    var contentTop: NSLayoutYAxisAnchor { titleLabel.bottomAnchor }
}

/// "Key ........ value" line used in cards and detail panes.
final class KVRow: NSView {
    let key: NSTextField, value: NSTextField
    init(_ k: String, _ v: String, valueColor: NSColor = .labelColor, size: CGFloat = 12) {
        key = label(k, size: size, color: .secondaryLabelColor)
        value = label(v, size: size, weight: .medium, color: valueColor, mono: true)
        value.alignment = .right
        super.init(frame: .zero)
        for v in [key, value] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        key.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            key.leadingAnchor.constraint(equalTo: leadingAnchor), key.centerYAnchor.constraint(equalTo: centerYAnchor),
            value.trailingAnchor.constraint(equalTo: trailingAnchor), value.centerYAnchor.constraint(equalTo: centerYAnchor),
            value.leadingAnchor.constraint(greaterThanOrEqualTo: key.trailingAnchor, constant: 10),
            heightAnchor.constraint(equalToConstant: size + 7),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    func set(_ v: String, color: NSColor = .labelColor) { value.stringValue = v; value.textColor = color }
}

func separatorLine() -> NSView {
    let v = NSBox(); v.boxType = .separator; v.translatesAutoresizingMaskIntoConstraints = false
    v.heightAnchor.constraint(equalToConstant: 1).isActive = true   // never let a separator absorb free space
    return v
}
