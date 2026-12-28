import AppKit

/// Picture of the trackpad: assigned edges and corners, and the fingers on it right now.
final class TrackpadMap: Canvas {
    var fingers: [Finger] = [] { didSet { needsDisplay = true } }

    init() { super.init(height: 188) }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        fingers = []
        if window != nil {
            Trackpad.shared.viewer = self
        } else if Trackpad.shared.viewer === self {
            Trackpad.shared.viewer = nil
        }
    }

    override func draw(_: NSRect) {
        let alpha: CGFloat = Prefs.trackpad ? 1 : 0.4
        let shape = NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14)
        Theme.faint.setFill()
        shape.fill()

        let w = bounds.width
        let h = bounds.height
        let strips: [(Edge, NSRect, NSPoint, NSColor)] = [
            (.left, NSRect(x: 6, y: 46, width: 6, height: h - 92), NSPoint(x: 28, y: h / 2), Theme.orange),
            (.right, NSRect(x: w - 12, y: 46, width: 6, height: h - 92), NSPoint(x: w - 28, y: h / 2), Theme.blue),
            (.top, NSRect(x: 60, y: 6, width: w - 120, height: 6), NSPoint(x: w / 2, y: 28), Theme.purple),
        ]
        for (edge, strip, center, color) in strips {
            let control = Prefs.gesture(edge.rawValue).flatMap(SlideControl.init)
            (control == nil ? Theme.faint : color.withAlphaComponent(0.8 * alpha)).setFill()
            NSBezierPath(roundedRect: strip, xRadius: 3, yRadius: 3).fill()
            if let control { symbol(control.symbol, center, color.withAlphaComponent(alpha)) }
        }
        let corners: [(Tap, NSPoint)] = [
            (.topLeft, NSPoint(x: 22, y: 22)), (.topRight, NSPoint(x: w - 22, y: 22)),
            (.bottomLeft, NSPoint(x: 22, y: h - 22)), (.bottomRight, NSPoint(x: w - 22, y: h - 22)),
        ]
        for (tap, center) in corners {
            let isOn = Prefs.gesture(tap.rawValue) != nil
            let ring = NSBezierPath(
                ovalIn: NSRect(x: center.x - 8, y: center.y - 8, width: 16, height: 16))
            ring.lineWidth = 1.5
            NSColor.white.withAlphaComponent(isOn ? 0.6 * alpha : 0.1).setStroke()
            ring.stroke()
        }
        if fingers.isEmpty {
            Kit.text(
                Prefs.trackpad ? "Коснись тачпада: здесь видно пальцы" : "Жесты выключены",
                NSRect(x: 50, y: h / 2 - 8, width: w - 100, height: 16), 11, .regular,
                Theme.secondary, .center)
        }
        Theme.green.setFill()
        for finger in fingers {
            let center = NSPoint(x: finger.x * w, y: (1 - finger.y) * h)
            NSBezierPath(
                ovalIn: NSRect(x: center.x - 9, y: center.y - 9, width: 18, height: 18)).fill()
        }
    }

    private func symbol(_ name: String, _ center: NSPoint, _ color: NSColor) {
        let style = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            .applying(.init(paletteColors: [color]))
        guard
            let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(style)
        else { return }
        image.draw(
            in: NSRect(
                x: center.x - image.size.width / 2, y: center.y - image.size.height / 2,
                width: image.size.width, height: image.size.height),
            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

/// Name of a gesture and a menu with everything it can do.
private final class GestureRow: NSStackView {
    private let key: String
    private let choice = NSPopUpButton()

    init(_ title: String, _ key: String, _ options: [(key: String, title: String)]) {
        self.key = key
        super.init(frame: .zero)
        let name = label(title, size: 12, color: Theme.secondary)
        name.widthAnchor.constraint(equalToConstant: Theme.inner - 180 - spacing).isActive = true
        for option in [("", "Ничего")] + options {
            choice.addItem(withTitle: option.1)
            choice.lastItem?.representedObject = option.0
        }
        choice.selectItem(
            at: choice.indexOfItem(withRepresentedObject: Prefs.gesture(key) ?? ""))
        choice.font = .systemFont(ofSize: 12)
        choice.target = self
        choice.action = #selector(choose)
        choice.setAccessibilityLabel(title)
        choice.translatesAutoresizingMaskIntoConstraints = false
        choice.widthAnchor.constraint(equalToConstant: 180).isActive = true
        addArrangedSubview(name)
        addArrangedSubview(choice)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Theme.inner).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func choose() {
        Prefs.setGesture(key, choice.selectedItem?.representedObject as? String ?? "")
    }
}

final class TrackpadPage: PageView {
    private let map = TrackpadMap()

    override init() {
        super.init()
        let slides = SlideControl.allCases.map { ($0.rawValue, $0.title) }
        let actions = TapAction.allCases.map { ($0.rawValue, $0.title) }
        add(
            Chips(
                [("trackpad", "Жесты на тачпаде")], columns: 1, isOn: { _ in Prefs.trackpad }
            ) { _ in Prefs.trackpad.toggle() }, map)
        spacing = 6
        section("Провести одним пальцем вдоль края")
        add(
            GestureRow("Левый край", Edge.left.rawValue, slides),
            GestureRow("Правый край", Edge.right.rawValue, slides),
            GestureRow("Верхний край", Edge.top.rawValue, slides))
        section("Коснуться, не нажимая")
        add(
            GestureRow("Тремя пальцами", Tap.three.rawValue, actions),
            GestureRow("Четырьмя", Tap.four.rawValue, actions))
        section("Дважды коснуться угла")
        add(
            GestureRow("Левый верхний", Tap.topLeft.rawValue, actions),
            GestureRow("Правый верхний", Tap.topRight.rawValue, actions),
            GestureRow("Левый нижний", Tap.bottomLeft.rawValue, actions),
            GestureRow("Правый нижний", Tap.bottomRight.rawValue, actions))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func update(_: Monitor) { map.needsDisplay = true }
}
