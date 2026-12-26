import AppKit
import Combine

// MARK: - SleepToggle (custom animated toggle)

class SleepToggle: NSView {
    var isOn = false { didSet { animate() } }
    var onToggle: ((Bool) -> Void)?
    private let track = CALayer()
    private let knob = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        track.cornerRadius = frame.height / 2
        track.frame = bounds
        layer?.addSublayer(track)
        let ks = frame.height - 6
        knob.backgroundColor = NSColor.white.cgColor
        knob.cornerRadius = ks / 2
        knob.shadowOpacity = 0.3
        knob.shadowRadius = 2
        knob.frame = CGRect(x: 3, y: 3, width: ks, height: ks)
        layer?.addSublayer(knob)
        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(tap)))
        animate()
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func tap() {
        isOn.toggle()
        onToggle?(isOn)
    }

    private func animate() {
        let ks = bounds.height - 6
        let onX = bounds.width - ks - 3
        let blue = NSColor(red: 0.04, green: 0.52, blue: 1, alpha: 1).cgColor
        let off = NSColor.white.withAlphaComponent(0.15).cgColor
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.26)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        track.backgroundColor = isOn ? blue : off
        knob.frame = CGRect(x: isOn ? onX : 3, y: 3, width: ks, height: ks)
        CATransaction.commit()
    }
}

// MARK: - HoverButton (rounded button with hover tint)

class HoverButton: NSButton {
    var normalBg: NSColor = NSColor.white.withAlphaComponent(0.08) {
        didSet { layer?.backgroundColor = normalBg.cgColor }
    }
    var hoverBg: NSColor = NSColor.white.withAlphaComponent(0.16)
    private var tracking: NSTrackingArea?

    override func awakeFromNib() {
        super.awakeFromNib()
        styleMe()
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        styleMe()
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        styleMe()
    }

    private func styleMe() {
        title = ""
        isBordered = false
        bezelStyle = .regularSquare
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.backgroundColor = normalBg.cgColor
    }

    // Rows put labels on top of the button; clicks on them must still reach it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        tracking = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(tracking!)
    }
    override func mouseEntered(with e: NSEvent) {
        super.mouseEntered(with: e)
        layer?.backgroundColor = hoverBg.cgColor
    }
    override func mouseExited(with e: NSEvent) {
        super.mouseExited(with: e)
        layer?.backgroundColor = normalBg.cgColor
    }
}

// MARK: - Helpers

func label(
    _ text: String, size: CGFloat, weight: NSFont.Weight = .regular,
    color: NSColor = .white, mono: Bool = false
) -> NSTextField {
    let f = NSTextField(labelWithString: text)
    f.font =
        mono
        ? NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        : NSFont.systemFont(ofSize: size, weight: weight)
    f.textColor = color
    f.lineBreakMode = .byTruncatingTail
    f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    f.isEditable = false
    f.drawsBackground = false
    return f
}

enum Theme {
    static let width: CGFloat = 340
    static let inner: CGFloat = 308
    static let blue = NSColor(red: 0.25, green: 0.56, blue: 1, alpha: 1)
    static let green = NSColor(red: 0.25, green: 0.80, blue: 0.51, alpha: 1)
    static let purple = NSColor(red: 0.70, green: 0.48, blue: 1, alpha: 1)
    static let orange = NSColor(red: 1, green: 0.62, blue: 0.26, alpha: 1)
    static let red = NSColor(red: 1, green: 0.38, blue: 0.36, alpha: 1)
    static let teal = NSColor(red: 0.29, green: 0.79, blue: 0.86, alpha: 1)
    static let secondary = NSColor.white.withAlphaComponent(0.6)
    static let faint = NSColor.white.withAlphaComponent(0.08)

    static func heat(_ celsius: Double) -> NSColor {
        celsius >= 90 ? red : celsius >= 75 ? orange : green
    }
}

func draw(
    _ text: String, in rect: NSRect, size: CGFloat, weight: NSFont.Weight = .regular,
    color: NSColor = .white, align: NSTextAlignment = .left
) {
    let style = NSMutableParagraphStyle()
    style.alignment = align
    style.lineBreakMode = .byTruncatingTail
    (text as NSString).draw(
        with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
        attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight),
            .foregroundColor: color, .paragraphStyle: style,
        ])
}

/// Filled line graph, newest sample on the right.
func drawGraph(_ values: [Double], in rect: NSRect, maximum: Double, color: NSColor) {
    guard values.count > 1, maximum > 0 else { return }
    let step = rect.width / CGFloat(History.length - 1)
    let line = NSBezierPath()
    for (i, value) in values.enumerated() {
        let point = NSPoint(
            x: rect.maxX - CGFloat(values.count - 1 - i) * step,
            y: rect.maxY - CGFloat(min(1, value / maximum)) * rect.height)
        i == 0 ? line.move(to: point) : line.line(to: point)
    }
    let area = line.copy() as! NSBezierPath
    area.line(to: NSPoint(x: rect.maxX, y: rect.maxY))
    area.line(to: NSPoint(x: rect.maxX - CGFloat(values.count - 1) * step, y: rect.maxY))
    area.close()
    color.withAlphaComponent(0.18).setFill()
    area.fill()
    color.setStroke()
    line.lineWidth = 1.5
    line.lineJoinStyle = .round
    line.stroke()
}

/// Top-left origin, fixed size, reacts to the first click even though KeepUp is never active.
class Canvas: NSView {
    private let fixed: NSSize
    init(width: CGFloat = Theme.inner, height: CGFloat) {
        fixed = NSSize(width: width, height: height)
        super.init(frame: NSRect(origin: .zero, size: fixed))
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { fixed }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

    func trackMouse() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: self))
    }
}

/// Overview tile: opens the page with details.
final class Tile: Canvas {
    var value = "—"
    var note = ""
    var graphs: [(values: [Double], color: NSColor)] = []
    var maximum = 1.0
    private let title: String
    private let color: NSColor
    private let onClick: () -> Void
    private var hovered = false { didSet { needsDisplay = true } }

    init(
        _ title: String, _ color: NSColor, isWide: Bool = false, onClick: @escaping () -> Void
    ) {
        self.title = title
        self.color = color
        self.onClick = onClick
        super.init(width: isWide ? Theme.inner : (Theme.inner - 8) / 2, height: 74)
        trackMouse()
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityLabel() -> String? { "\(title) \(value) \(note)" }
    override func accessibilityPerformPress() -> Bool {
        onClick()
        return true
    }
    override func draw(_: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12)
        shape.addClip()
        color.withAlphaComponent(hovered ? 0.2 : 0.11).setFill()
        shape.fill()
        for graph in graphs {
            drawGraph(
                graph.values, in: NSRect(x: 0, y: 46, width: bounds.width, height: 26),
                maximum: maximum, color: graph.color.withAlphaComponent(0.75))
        }
        Kit.text(title, NSRect(x: 10, y: 8, width: 72, height: 14), 11, .medium, Theme.secondary)
        Kit.text(
            note, NSRect(x: 70, y: 8, width: bounds.width - 80, height: 14), 10, .regular,
            Theme.secondary, .right)
        Kit.text(
            value, NSRect(x: 10, y: 22, width: bounds.width - 20, height: 22), 16, .semibold, .white)
    }
    override func mouseEntered(with _: NSEvent) { hovered = true }
    override func mouseExited(with _: NSEvent) { hovered = false }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }
}

/// `draw` clashes with NSView.draw inside views, so they call it through here.
enum Kit {
    static func text(
        _ text: String, _ rect: NSRect, _ size: CGFloat, _ weight: NSFont.Weight = .regular,
        _ color: NSColor = .white, _ align: NSTextAlignment = .left
    ) {
        draw(text, in: rect, size: size, weight: weight, color: color, align: align)
    }
}

final class Graph: Canvas {
    var series: [(values: [Double], color: NSColor)] = [] { didSet { needsDisplay = true } }
    /// Nil scales to the highest visible value.
    var maximum: Double? = 1
    var scaleText: (Double) -> String = Format.percent

    init(height: CGFloat = 78) { super.init(height: height) }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10)
        shape.addClip()
        Theme.faint.setFill()
        shape.fill()
        let top = maximum ?? max(1, series.flatMap(\.values).max() ?? 1)
        for item in series {
            drawGraph(
                item.values, in: bounds.insetBy(dx: 0, dy: 4), maximum: top, color: item.color)
        }
        Kit.text(
            scaleText(top), NSRect(x: 8, y: 5, width: 120, height: 12), 9, .regular, Theme.secondary)
    }
}

/// Vertical bars, one per core.
final class CoreBars: Canvas {
    var cores: [Double] = [] { didSet { needsDisplay = true } }
    init() { super.init(height: 58) }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_: NSRect) {
        guard !cores.isEmpty else { return }
        let gap: CGFloat = cores.count > 16 ? 2 : 6
        let width = (bounds.width - gap * CGFloat(cores.count - 1)) / CGFloat(cores.count)
        for (i, load) in cores.enumerated() {
            let x = CGFloat(i) * (width + gap)
            let track = NSRect(x: x, y: 0, width: width, height: 42)
            let efficient = CPUInfo.clusters.indices.contains(i) && CPUInfo.clusters[i] == "E"
            let shape = NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4)
            Theme.faint.setFill()
            shape.fill()
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            (efficient ? Theme.teal : Theme.blue).setFill()
            let height = 42 * CGFloat(load)
            NSRect(x: x, y: 42 - height, width: width, height: height).fill()
            NSGraphicsContext.restoreGraphicsState()
            if cores.count <= 16 {
                let kind = CPUInfo.clusters.indices.contains(i) ? CPUInfo.clusters[i] : ""
                Kit.text(
                    "\(kind)\(i + 1)", NSRect(x: x, y: 45, width: width, height: 12), 9, .regular,
                    Theme.secondary, .center)
            }
        }
    }
}

/// One bar split into colored parts of a whole.
final class SplitBar: Canvas {
    var parts: [(share: Double, color: NSColor)] = [] { didSet { needsDisplay = true } }
    init() { super.init(height: 10) }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5)
        shape.addClip()
        Theme.faint.setFill()
        shape.fill()
        var x: CGFloat = 0
        for part in parts {
            let width = bounds.width * CGFloat(max(0, min(1, part.share)))
            part.color.setFill()
            NSRect(x: x, y: 0, width: width, height: bounds.height).fill()
            x += width
        }
    }
}

struct Row {
    var name: String
    var value: String
    var color: NSColor?
    init(_ name: String, _ value: String, _ color: NSColor? = nil) {
        self.name = name
        self.value = value
        self.color = color
    }
}

final class Table: NSView {
    private static let height: CGFloat = 21
    var rows: [Row] = [] {
        didSet {
            if rows.count != oldValue.count { invalidateIntrinsicContentSize() }
            needsDisplay = true
        }
    }
    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        NSSize(width: Theme.inner, height: CGFloat(rows.count) * Table.height)
    }
    override func draw(_: NSRect) {
        for (i, row) in rows.enumerated() {
            let y = CGFloat(i) * Table.height + 3
            var x: CGFloat = 0
            if let color = row.color {
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: 0, y: y + 4, width: 8, height: 8)).fill()
                x = 15
            }
            let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            let size = (row.value as NSString).size(withAttributes: [.font: font])
            let value = min(bounds.width * 0.7, ceil(size.width) + 2)
            Kit.text(
                row.name, NSRect(x: x, y: y, width: bounds.width - value - x - 8, height: 16), 12,
                .regular, Theme.secondary)
            Kit.text(
                row.value, NSRect(x: bounds.width - value, y: y, width: value, height: 16), 12,
                .medium, .white, .right)
        }
    }
}

/// Busiest processes. Hover shows a cross; quitting takes a second, separate click.
final class ProcessTable: Canvas {
    static let rows = 6
    private static let height: CGFloat = 24
    private var list: [ProcessUsage]?
    private var hovered: Int? { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var armed: pid_t?
    private var disarm: DispatchWorkItem?

    init() {
        super.init(height: CGFloat(ProcessTable.rows) * ProcessTable.height)
        trackMouse()
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(_ new: [ProcessUsage]?) {
        // Rows must not move under the cursor while a confirmation is showing.
        guard armed == nil else { return }
        list = new
        needsDisplay = true
    }

    override func draw(_: NSRect) {
        guard let list else {
            Kit.text(
                "Считаю…", NSRect(x: 0, y: 4, width: 200, height: 16), 12, .regular, Theme.secondary)
            return
        }
        if list.isEmpty {
            Kit.text(
                "Сейчас тихо", NSRect(x: 0, y: 4, width: 200, height: 16), 12, .regular,
                Theme.secondary)
        }
        for (i, process) in list.enumerated() {
            let row = NSRect(
                x: 0, y: CGFloat(i) * ProcessTable.height, width: bounds.width,
                height: ProcessTable.height)
            let isArmed = armed == process.pid
            if hovered == i || isArmed {
                (isArmed ? Theme.red.withAlphaComponent(0.2) : Theme.faint).setFill()
                NSBezierPath(roundedRect: row.insetBy(dx: -4, dy: 1), xRadius: 6, yRadius: 6).fill()
            }
            NSRunningApplication(processIdentifier: process.pid)?.icon?.draw(
                in: NSRect(x: 0, y: row.minY + 4, width: 16, height: 16), from: .zero,
                operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            Kit.text(
                process.name, NSRect(x: 23, y: row.minY + 4, width: 150, height: 16), 12)
            let right = hovered == i || isArmed ? CGFloat(24) : 0
            Kit.text(
                isArmed ? "Завершить?" : process.text,
                NSRect(x: 170, y: row.minY + 4, width: bounds.width - 170 - right, height: 16), 12,
                .medium, isArmed ? Theme.red : .white, .right)
            if right > 0 {
                Kit.text(
                    "✕", NSRect(x: bounds.width - 18, y: row.minY + 4, width: 14, height: 16), 11,
                    .bold, Theme.red, .center)
            }
        }
    }

    private func index(_ event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        let i = Int(point.y / ProcessTable.height)
        return bounds.contains(point) && i < list?.count ?? 0 ? i : nil
    }
    override func mouseMoved(with event: NSEvent) { hovered = index(event) }
    override func mouseExited(with _: NSEvent) { hovered = nil }
    override func mouseUp(with event: NSEvent) {
        guard let i = index(event), let process = list?[i] else { return }
        if armed == process.pid {
            quit(process.pid)
            reset()
        } else if convert(event.locationInWindow, from: nil).x > bounds.width - 28 {
            armed = process.pid
            needsDisplay = true
            disarm?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.reset() }
            disarm = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
        } else {
            reset()
        }
    }

    private func reset() {
        disarm?.cancel()
        armed = nil
        needsDisplay = true
    }

    /// Polite quit: apps still get to ask about unsaved work.
    private func quit(_ pid: pid_t) {
        if let app = NSRunningApplication(processIdentifier: pid) {
            app.terminate()
        } else {
            kill(pid, SIGTERM)
        }
    }
}

/// Text button, as wide as the panel by default.
final class WideButton: HoverButton {
    private let onClick: () -> Void

    init(
        _ title: String, color: NSColor = .white, width: CGFloat = Theme.inner,
        onClick: @escaping () -> Void
    ) {
        self.onClick = onClick
        super.init(frame: .zero)
        self.title = title
        font = .systemFont(ofSize: 12, weight: .medium)
        contentTintColor = color
        target = self
        action = #selector(clicked)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
        heightAnchor.constraint(equalToConstant: 28).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func clicked() { onClick() }
}

/// Grid of on/off buttons.
final class Chips: NSStackView {
    private var buttons: [(key: String, button: HoverButton)] = []
    private let isOn: (String) -> Bool
    private let toggle: (String) -> Void

    init(
        _ items: [(key: String, title: String)], columns: Int, isOn: @escaping (String) -> Bool,
        toggle: @escaping (String) -> Void
    ) {
        self.isOn = isOn
        self.toggle = toggle
        super.init(frame: .zero)
        orientation = .vertical
        spacing = 6
        alignment = .left
        for start in stride(from: 0, to: items.count, by: columns) {
            let row = NSStackView()
            row.spacing = 6
            for item in items[start..<min(start + columns, items.count)] {
                let button = HoverButton()
                button.title = item.title
                button.font = .systemFont(ofSize: 12, weight: .medium)
                button.target = self
                button.action = #selector(tap(_:))
                button.tag = buttons.count
                button.translatesAutoresizingMaskIntoConstraints = false
                button.heightAnchor.constraint(equalToConstant: 28).isActive = true
                let gaps = CGFloat(columns - 1) * 6
                button.widthAnchor.constraint(
                    equalToConstant: (Theme.inner - gaps) / CGFloat(columns)
                ).isActive = true
                row.addArrangedSubview(button)
                buttons.append((item.key, button))
            }
            addArrangedSubview(row)
        }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func tap(_ sender: NSButton) {
        toggle(buttons[sender.tag].key)
        refresh()
    }
    func refresh() {
        for (key, button) in buttons {
            let on = isOn(key)
            button.normalBg = on ? Theme.blue.withAlphaComponent(0.55) : Theme.faint
            button.hoverBg =
                on ? Theme.blue.withAlphaComponent(0.7) : .white.withAlphaComponent(0.16)
            button.contentTintColor = on ? .white : Theme.secondary
            button.setAccessibilityValue(on ? "включено" : "выключено")
        }
    }
}
