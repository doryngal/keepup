import AppKit
import Combine

// MARK: - Tiles

/// Two columns of live metrics, used by the overview and the desktop widget.
final class TileGrid: NSStackView {
    private var tiles: [Page: Tile] = [:]

    init(_ pages: [Page], open: @escaping (Page) -> Void) {
        super.init(frame: .zero)
        orientation = .vertical
        spacing = 8
        let colors: [Page: NSColor] = [
            .cpu: Theme.blue, .gpu: Theme.purple, .memory: Theme.green, .disk: Theme.teal,
            .network: Theme.green, .sensors: Theme.orange, .battery: Theme.green,
            .clock: Theme.blue,
        ]
        for start in stride(from: 0, to: pages.count, by: 2) {
            let row = NSStackView()
            row.spacing = 8
            for page in pages[start..<min(start + 2, pages.count)] {
                let title = page == .sensors ? "Нагрев" : page.title
                let tile = Tile(
                    title, colors[page] ?? Theme.blue, isWide: start + 1 == pages.count
                ) { open(page) }
                tiles[page] = tile
                row.addArrangedSubview(tile)
            }
            addArrangedSubview(row)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(_ m: Monitor) {
        let s = m.now
        func set(
            _ page: Page, _ value: String, _ note: String = "",
            _ graphs: [(values: [Double], color: NSColor)] = [], _ maximum: Double = 1
        ) {
            guard let tile = tiles[page] else { return }
            tile.value = value
            tile.note = note
            tile.graphs = graphs
            tile.maximum = maximum
            tile.needsDisplay = true
        }
        set(.cpu, Format.percent(s.cpu), "", [(m.history["cpu"], Theme.blue)])
        set(.gpu, s.gpu.map(Format.percent) ?? "—", "", [(m.history["gpu"], Theme.purple)])
        set(
            .memory, Format.percent(s.ram), Format.bytes(s.ramUsed),
            [(m.history["ram"], Theme.green)])
        let read = m.history["read"]
        let write = m.history["write"]
        set(
            .disk, s.volumes.first.map { Format.disk($0.free) } ?? "—", "свободно",
            [(read, Theme.blue), (write, Theme.orange)], max(1_048_576, (read + write).max() ?? 0))
        let received = m.history["in"]
        let sent = m.history["out"]
        set(
            .network, "↓\(Format.short(s.netIn)) ↑\(Format.short(s.netOut))", "",
            [(received, Theme.green), (sent, Theme.blue)],
            max(102_400, (received + sent).max() ?? 0))
        set(
            .sensors, s.cpuTemperature.map { "\(Int($0.rounded()))°" } ?? "—",
            s.fans.first.map { $0.rpm < 1 ? "вент. стоит" : "\(Int($0.rpm)) об/мин" } ?? "",
            [(m.history["temp"], Theme.orange)], 110)
        if let b = s.battery {
            set(
                .battery, "\(b.level)%",
                b.minutesLeft.map(Format.minutes) ?? (b.onAC ? "от сети" : "от батареи"))
        }
        let time = DateFormatter()
        time.locale = Locale(identifier: "ru_RU")
        time.dateFormat = "HH:mm"
        let clock = time.string(from: Date())
        time.dateFormat = "d MMMM"
        set(.clock, clock, time.string(from: Date()))
    }
}

// MARK: - Overview

final class OverviewPage: PageView {
    private let state: AppState
    private var cancellables = Set<AnyCancellable>()

    // Sleep
    private let sleepTitle = label("Обычный режим", size: 15, weight: .semibold)
    private let sleepSub = label("Крышка → сон", size: 12, color: Theme.secondary)
    private let sleepToggle = SleepToggle(frame: NSRect(x: 0, y: 0, width: 46, height: 27))
    private let cancelBtn = HoverButton(frame: NSRect(x: 0, y: 0, width: 36, height: 28))

    private let tiles: TileGrid
    private let player: MiniPlayer

    // Clipboard
    private let clipStack = NSStackView()

    init(state: AppState, open: @escaping (Page) -> Void) {
        self.state = state
        tiles = TileGrid(
            [.cpu, .gpu, .memory, .disk, .network, .sensors, .battery, .clock]
                .filter { !$0.isHidden }, open: open)
        player = MiniPlayer { open(.music) }
        super.init()
        spacing = 14
        var sections = [sleepSection(), player, tiles]
        if !Prefs.hidden.contains("clipboard") { sections.append(clipboardSection()) }
        for section in sections {
            addArrangedSubview(section)
            section.widthAnchor.constraint(equalToConstant: Theme.inner).isActive = true
        }
        bind()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func update(_ m: Monitor) {
        tiles.update(m)
        if Page.music.isHidden { player.isHidden = true } else { player.update() }
    }

    // MARK: - Sleep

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
            btn.contentTintColor = NSColor.white.withAlphaComponent(0.8)
            btn.target = self
            btn.tag = h
            btn.action = #selector(timerTap(_:))
            btn.heightAnchor.constraint(equalToConstant: 28).isActive = true
            btn.translatesAutoresizingMaskIntoConstraints = false
            row.addArrangedSubview(btn)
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

    // MARK: - Clipboard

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

    // MARK: - Bind

    private func bind() {
        state.$isSleepPrevented.combineLatest(state.$lidAwake, state.$sleepTimerLabel)
            .receive(on: RunLoop.main)
            .sink { [weak self] on, _, timer in
                guard let self else { return }
                sleepToggle.isOn = on
                sleepTitle.stringValue = on ? "Режим без сна" : "Обычный режим"
                sleepSub.stringValue = timer.map { "Осталось: \($0)" } ?? state.sleepStatus
                cancelBtn.isHidden = timer == nil
            }
            .store(in: &cancellables)
        state.$clipHistory.receive(on: RunLoop.main)
            .sink { [weak self] items in self?.updateClip(items) }.store(in: &cancellables)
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
        for (i, text) in items.prefix(5).enumerated() {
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
}

// MARK: - PanelContentView

/// Tab bar plus the current page.
final class PanelContentView: NSStackView {
    var onResize: (() -> Void)?
    private(set) var page = Page.overview
    private let state: AppState
    private let monitor: Monitor
    private var tabs: [HoverButton] = []
    private var bar = NSView()
    private let title = label("", size: 15, weight: .semibold)
    private var pages: [Page: PageView] = [:]
    private var lastHeight: CGFloat = 0
    private var cancellables = Set<AnyCancellable>()

    init(state: AppState, monitor: Monitor) {
        self.state = state
        self.monitor = monitor
        super.init(frame: NSRect(x: 0, y: 0, width: Theme.width, height: 100))
        orientation = .vertical
        alignment = .left
        spacing = 12
        edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 16, right: 16)
        widthAnchor.constraint(equalToConstant: Theme.width).isActive = true
        bar = tabBar()
        addArrangedSubview(bar)
        addArrangedSubview(title)
        open(.overview)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .map { _ in Prefs.hidden }.prepend(Prefs.hidden).receive(on: RunLoop.main)
            .removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.rebuild() }
            .store(in: &cancellables)
        monitor.$now.map { _ in }.merge(with: monitor.$details.map { _ in })
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.refresh() }
            .store(in: &cancellables)
        state.$clipHistory.map { _ in }
            .merge(
                with: Music.shared.$track.map { _ in }, Music.shared.$artwork.map { _ in },
                Shelf.shared.$items.map { _ in }
            )
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.refresh() }
            .store(in: &cancellables)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// After a page has been hidden or brought back.
    private func rebuild() {
        tabs = []
        bar.removeFromSuperview()
        bar = tabBar()
        insertArrangedSubview(bar, at: 0)
        pages.removeValue(forKey: .overview)?.removeFromSuperview()
        open(page.isHidden ? .overview : page)
    }

    /// One row while the pages fit into it.
    private func tabBar() -> NSView {
        let bar = NSStackView()
        bar.orientation = .vertical
        bar.spacing = 4
        let shown = Page.allCases.filter { !$0.isHidden }
        let columns = shown.count <= 8 ? shown.count : (shown.count + 1) / 2
        let width = ((Theme.inner - CGFloat(columns - 1) * 2) / CGFloat(columns)).rounded(.down)
        for start in stride(from: 0, to: shown.count, by: columns) {
            let row = NSStackView()
            row.spacing = 2
            for page in shown[start..<min(start + columns, shown.count)] {
                let button = HoverButton()
                button.image = NSImage(
                    systemSymbolName: page.symbol, accessibilityDescription: page.title)
                button.imagePosition = .imageOnly
                button.toolTip = page.title
                button.tag = page.rawValue
                if page.canHide {
                    let menu = NSMenu()
                    let item = NSMenuItem(
                        title: "Скрыть «\(page.title)»", action: #selector(hideTab(_:)),
                        keyEquivalent: "")
                    item.target = self
                    item.representedObject = page.key
                    menu.addItem(item)
                    button.menu = menu
                }
                button.target = self
                button.action = #selector(tabTap(_:))
                button.translatesAutoresizingMaskIntoConstraints = false
                button.widthAnchor.constraint(equalToConstant: width).isActive = true
                button.heightAnchor.constraint(equalToConstant: 26).isActive = true
                row.addArrangedSubview(button)
                tabs.append(button)
            }
            bar.addArrangedSubview(row)
        }
        return bar
    }

    @objc private func hideTab(_ item: NSMenuItem) {
        (item.representedObject as? String).map(Prefs.toggleHidden)
    }

    @objc private func tabTap(_ sender: NSButton) {
        Page(rawValue: sender.tag).map(open)
    }

    func open(_ page: Page) {
        pages[self.page]?.removeFromSuperview()
        self.page = page
        let view =
            pages[page]
            ?? (page == .overview
                ? OverviewPage(state: state) { [weak self] in self?.open($0) } : page.makeView())
        pages[page] = view
        addArrangedSubview(view)
        title.stringValue = page.title
        title.isHidden = page == .overview
        for tab in tabs {
            let selected = tab.tag == page.rawValue
            tab.normalBg = selected ? .white.withAlphaComponent(0.18) : .clear
            tab.contentTintColor = selected ? .white : Theme.secondary
        }
        if monitor.page != nil { monitor.page = page }
        refresh()
    }

    /// Hidden pages are not redrawn.
    func refresh() {
        guard monitor.page != nil else { return }
        pages[page]?.update(monitor)
        layoutSubtreeIfNeeded()
        if fittingSize.height != lastHeight {
            lastHeight = fittingSize.height
            onResize?()
        }
    }
}
