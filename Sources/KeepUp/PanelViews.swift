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

func divider() -> NSView {
    let v = NSView()
    v.wantsLayer = true
    v.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.1).cgColor
    v.translatesAutoresizingMaskIntoConstraints = false
    v.widthAnchor.constraint(equalToConstant: 284).isActive = true
    v.heightAnchor.constraint(equalToConstant: 1).isActive = true
    return v
}

// MARK: - PanelContentView

class PanelContentView: NSStackView {
    private let state: AppState
    private var cancellables = Set<AnyCancellable>()

    // Sleep
    private let sleepTitle = label("Обычный режим", size: 15, weight: .semibold)
    private let sleepSub = label("Крышка → сон", size: 12, color: .white.withAlphaComponent(0.45))
    private let sleepToggle = SleepToggle(frame: NSRect(x: 0, y: 0, width: 46, height: 27))

    // Timer
    private var timerBtns: [HoverButton] = []
    private let cancelBtn = HoverButton(frame: NSRect(x: 0, y: 0, width: 36, height: 28))

    // Network
    private let netInVal = label("—", size: 14, weight: .semibold, mono: true)
    private let netOutVal = label("—", size: 14, weight: .semibold, mono: true)

    // Clipboard
    private let clipStack = NSStackView()

    // Battery
    private let battIcon = NSImageView()
    private let battPct = label("—%", size: 13, weight: .semibold, mono: true)
    private let battLabel = label("На батарее", size: 11, color: .white.withAlphaComponent(0.38))
    private let battTrack = NSView()
    private let battFill = NSView()

    init(state: AppState) {
        self.state = state
        super.init(frame: NSRect(x: 0, y: 0, width: 316, height: 100))
        orientation = .vertical
        alignment = .left
        spacing = 0
        edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        build()
        bind()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Build UI

    private func build() {
        widthAnchor.constraint(equalToConstant: 316).isActive = true
        let sections = [
            sleepSection(), paddedDivider(), networkSection(), paddedDivider(),
            clipboardSection(), paddedDivider(), batterySection(),
        ]
        for section in sections {
            addArrangedSubview(section)
            section.widthAnchor.constraint(equalToConstant: 284).isActive = true
        }
    }

    private func sleepSection() -> NSView {
        let box = NSStackView()
        box.orientation = .vertical
        box.spacing = 10
        box.alignment = .left

        let top = NSStackView()
        top.orientation = .horizontal
        top.spacing = 8
        top.alignment = .centerY
        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.spacing = 3
        textStack.alignment = .left
        textStack.addArrangedSubview(sleepTitle)
        textStack.addArrangedSubview(sleepSub)
        top.addArrangedSubview(textStack)
        top.addArrangedSubview(NSView())  // spacer
        top.addArrangedSubview(sleepToggle)
        sleepToggle.widthAnchor.constraint(equalToConstant: 46).isActive = true
        sleepToggle.heightAnchor.constraint(equalToConstant: 27).isActive = true
        sleepToggle.translatesAutoresizingMaskIntoConstraints = false
        sleepToggle.onToggle = { [weak self] on in
            if on { self?.state.enableSleep() } else { self?.state.disableSleep() }
        }
        box.addArrangedSubview(top)
        top.translatesAutoresizingMaskIntoConstraints = false
        top.leadingAnchor.constraint(equalTo: box.leadingAnchor).isActive = true
        top.trailingAnchor.constraint(equalTo: box.trailingAnchor).isActive = true

        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 6
        row.distribution = .fillEqually
        for h in [1, 2, 4, 8] {
            let btn = HoverButton()
            btn.title = "\(h)ч"
            btn.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            btn.contentTintColor = NSColor.white.withAlphaComponent(0.65)
            btn.target = self
            btn.tag = h
            btn.action = #selector(timerTap(_:))
            btn.heightAnchor.constraint(equalToConstant: 28).isActive = true
            btn.translatesAutoresizingMaskIntoConstraints = false
            row.addArrangedSubview(btn)
            timerBtns.append(btn)
        }
        cancelBtn.title = "✕"
        cancelBtn.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        cancelBtn.contentTintColor = NSColor(red: 1, green: 0.27, blue: 0.23, alpha: 0.8)
        cancelBtn.normalBg = NSColor.red.withAlphaComponent(0.1)
        cancelBtn.hoverBg = NSColor.red.withAlphaComponent(0.2)
        cancelBtn.target = self
        cancelBtn.action = #selector(cancelTimer)
        cancelBtn.heightAnchor.constraint(equalToConstant: 28).isActive = true
        cancelBtn.widthAnchor.constraint(equalToConstant: 36).isActive = true
        cancelBtn.translatesAutoresizingMaskIntoConstraints = false
        cancelBtn.isHidden = true
        row.addArrangedSubview(cancelBtn)
        box.addArrangedSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        row.leadingAnchor.constraint(equalTo: box.leadingAnchor).isActive = true
        row.trailingAnchor.constraint(equalTo: box.trailingAnchor).isActive = true
        return box
    }

    @objc private func timerTap(_ s: NSButton) { state.startTimer(hours: s.tag) }
    @objc private func cancelTimer() { state.disableSleep() }

    private func networkSection() -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        row.distribution = .fillEqually
        row.addArrangedSubview(
            netTile(
                icon: "↓", label: "Загрузка",
                val: netInVal, color: NSColor(red: 0.18, green: 0.78, blue: 0.47, alpha: 1)))
        row.addArrangedSubview(
            netTile(
                icon: "↑", label: "Отдача",
                val: netOutVal, color: NSColor(red: 0.04, green: 0.52, blue: 1.0, alpha: 1)))
        return row
    }

    private func netTile(
        icon: String, label lbl: String,
        val: NSTextField, color: NSColor
    ) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = color.withAlphaComponent(0.08).cgColor
        box.layer?.cornerRadius = 12
        let iconCircle = NSView()
        iconCircle.wantsLayer = true
        iconCircle.layer?.backgroundColor = color.withAlphaComponent(0.18).cgColor
        iconCircle.layer?.cornerRadius = 16
        let iconLbl = label(icon, size: 13, weight: .bold, color: color)
        iconCircle.addSubview(iconLbl)
        iconLbl.translatesAutoresizingMaskIntoConstraints = false
        iconCircle.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconCircle.widthAnchor.constraint(equalToConstant: 32),
            iconCircle.heightAnchor.constraint(equalToConstant: 32),
            iconLbl.centerXAnchor.constraint(equalTo: iconCircle.centerXAnchor),
            iconLbl.centerYAnchor.constraint(equalTo: iconCircle.centerYAnchor),
        ])
        let subtitle = label(
            lbl, size: 10, weight: .medium,
            color: .white.withAlphaComponent(0.38))
        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.spacing = 1
        textStack.alignment = .left
        textStack.addArrangedSubview(val)
        textStack.addArrangedSubview(subtitle)
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 10
        row.alignment = .centerY
        row.addArrangedSubview(iconCircle)
        row.addArrangedSubview(textStack)
        row.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
            row.topAnchor.constraint(equalTo: box.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -10),
        ])
        return box
    }

    private func clipboardSection() -> NSView {
        let box = NSStackView()
        box.orientation = .vertical
        box.spacing = 7
        box.alignment = .left

        let hdr = NSStackView()
        hdr.orientation = .horizontal
        hdr.spacing = 0
        let hdrLbl = label(
            "📋  Буфер обмена", size: 11, weight: .semibold,
            color: .white.withAlphaComponent(0.4))
        let clrBtn = HoverButton()
        clrBtn.title = "Очистить"
        clrBtn.font = NSFont.systemFont(ofSize: 11)
        clrBtn.contentTintColor = NSColor.white.withAlphaComponent(0.25)
        clrBtn.normalBg = .clear
        clrBtn.hoverBg = NSColor.white.withAlphaComponent(0.08)
        clrBtn.target = self
        clrBtn.action = #selector(clearClip)
        clrBtn.translatesAutoresizingMaskIntoConstraints = false
        hdr.addArrangedSubview(hdrLbl)
        hdr.addArrangedSubview(NSView())
        hdr.addArrangedSubview(clrBtn)
        box.addArrangedSubview(hdr)
        hdr.translatesAutoresizingMaskIntoConstraints = false
        hdr.leadingAnchor.constraint(equalTo: box.leadingAnchor).isActive = true
        hdr.trailingAnchor.constraint(equalTo: box.trailingAnchor).isActive = true

        clipStack.orientation = .vertical
        clipStack.spacing = 3
        clipStack.alignment = .left
        box.addArrangedSubview(clipStack)
        clipStack.translatesAutoresizingMaskIntoConstraints = false
        clipStack.leadingAnchor.constraint(equalTo: box.leadingAnchor).isActive = true
        clipStack.trailingAnchor.constraint(equalTo: box.trailingAnchor).isActive = true
        return box
    }

    @objc private func clearClip() { state.clipHistory.removeAll() }

    private func batterySection() -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 10
        row.alignment = .centerY

        battIcon.translatesAutoresizingMaskIntoConstraints = false
        battIcon.widthAnchor.constraint(equalToConstant: 22).isActive = true

        let txt = NSStackView()
        txt.orientation = .vertical
        txt.spacing = 1
        txt.alignment = .left
        txt.addArrangedSubview(battPct)
        txt.addArrangedSubview(battLabel)

        battTrack.wantsLayer = true
        battTrack.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
        battTrack.layer?.cornerRadius = 3
        battTrack.translatesAutoresizingMaskIntoConstraints = false
        battTrack.widthAnchor.constraint(equalToConstant: 70).isActive = true
        battTrack.heightAnchor.constraint(equalToConstant: 6).isActive = true
        battFill.wantsLayer = true
        battFill.layer?.cornerRadius = 3
        battTrack.addSubview(battFill)

        row.addArrangedSubview(battIcon)
        row.addArrangedSubview(txt)
        row.addArrangedSubview(NSView())
        row.addArrangedSubview(battTrack)
        return row
    }

    // MARK: - Bind Combine

    private func bind() {
        state.$isSleepPrevented.combineLatest(state.$lidAwake).map { $0.0 }
            .receive(on: RunLoop.main)
            .sink { [weak self] on in self?.updateSleep(on) }
            .store(in: &cancellables)

        state.$sleepTimerLabel
            .receive(on: RunLoop.main)
            .sink { [weak self] lbl in
                self?.sleepSub.stringValue =
                    lbl.map { "Осталось: \($0)" }
                    ?? (self?.state.sleepStatus ?? "")
                self?.cancelBtn.isHidden = (lbl == nil)
            }
            .store(in: &cancellables)

        state.$netIn.receive(on: RunLoop.main)
            .sink { [weak self] v in self?.netInVal.stringValue = v }.store(in: &cancellables)
        state.$netOut.receive(on: RunLoop.main)
            .sink { [weak self] v in self?.netOutVal.stringValue = v }.store(in: &cancellables)

        state.$clipHistory.receive(on: RunLoop.main)
            .sink { [weak self] items in self?.updateClip(items) }.store(in: &cancellables)

        state.$batteryPercent.combineLatest(state.$isCharging)
            .receive(on: RunLoop.main)
            .sink { [weak self] pct, charging in self?.updateBattery(pct, charging) }
            .store(in: &cancellables)
    }

    private func updateSleep(_ on: Bool) {
        sleepToggle.isOn = on
        sleepTitle.stringValue = on ? "Режим без сна" : "Обычный режим"
        if state.sleepTimerLabel == nil {
            sleepSub.stringValue = state.sleepStatus
        }
    }

    private func updateClip(_ items: [String]) {
        clipStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard !items.isEmpty else {
            let empty = label(
                "Ничего не скопировано", size: 12,
                color: .white.withAlphaComponent(0.25))
            clipStack.addArrangedSubview(empty)
            return
        }
        for (i, text) in items.prefix(7).enumerated() {
            let row = clipRow(index: i + 1, text: text)
            clipStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: clipStack.widthAnchor).isActive = true
        }
    }

    private func clipRow(index: Int, text: String) -> NSView {
        let btn = HoverButton()
        btn.normalBg = .clear
        btn.hoverBg = NSColor.white.withAlphaComponent(0.07)
        let short = String(text.prefix(55)).replacingOccurrences(of: "\n", with: " ")
        let num = label(
            "\(index)", size: 10, weight: .bold,
            color: .white.withAlphaComponent(0.25), mono: true)
        num.alignment = .center
        num.translatesAutoresizingMaskIntoConstraints = false
        num.widthAnchor.constraint(equalToConstant: 14).isActive = true
        let txt = label(short, size: 12, color: .white.withAlphaComponent(0.82))
        txt.lineBreakMode = .byTruncatingTail
        txt.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let icon = NSTextField(labelWithString: "⎘")
        icon.font = NSFont.systemFont(ofSize: 11)
        icon.textColor = .white.withAlphaComponent(0.2)
        icon.isEditable = false
        icon.drawsBackground = false
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 7, left: 10, bottom: 7, right: 10)
        row.addArrangedSubview(num)
        row.addArrangedSubview(txt)
        row.addArrangedSubview(icon)
        btn.addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: btn.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: btn.trailingAnchor),
            row.topAnchor.constraint(equalTo: btn.topAnchor),
            row.bottomAnchor.constraint(equalTo: btn.bottomAnchor),
        ])
        btn.target = self
        btn.tag = index - 1
        btn.action = #selector(copyItem(_:))
        btn.translatesAutoresizingMaskIntoConstraints = false
        return btn
    }

    @objc private func copyItem(_ s: NSButton) {
        guard s.tag < state.clipHistory.count else { return }
        let text = state.clipHistory[s.tag]
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        // Flash icon
        if let row = s.subviews.first as? NSStackView,
            let icon = row.arrangedSubviews.last as? NSTextField
        {
            icon.stringValue = "✓"
            icon.textColor = .systemGreen
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                icon.stringValue = "⎘"
                icon.textColor = .white.withAlphaComponent(0.2)
            }
        }
    }

    private func updateBattery(_ pct: Int, _ charging: Bool) {
        battPct.stringValue = "\(pct)%"
        battLabel.stringValue = charging ? "Заряжается" : "На батарее"
        let color: NSColor =
            charging
            ? .systemGreen : pct <= 20 ? .systemRed : pct <= 40 ? .systemOrange : .systemGreen
        let sym =
            charging
            ? "bolt.fill"
            : pct > 75
                ? "battery.100" : pct > 50 ? "battery.75" : pct > 25 ? "battery.50" : "battery.25"
        battIcon.image = NSImage(systemSymbolName: sym, accessibilityDescription: nil)
        battIcon.contentTintColor = color
        battFill.wantsLayer = true
        battFill.layer?.backgroundColor = color.withAlphaComponent(0.75).cgColor
        battFill.frame = CGRect(x: 0, y: 0, width: 70 * CGFloat(pct) / 100, height: 6)
    }

    private func paddedDivider() -> NSView {
        let box = NSStackView()
        box.orientation = .vertical
        box.spacing = 0
        box.edgeInsets = NSEdgeInsets(top: 10, left: 0, bottom: 10, right: 0)
        box.addArrangedSubview(divider())
        return box
    }
}
