import AppKit
import CPrivate
import Combine

/// Claude subscription limits as omp (https://github.com/can1357/oh-my-pi) reports them. KeepUp asks
/// the omp command line tool and never sees the credentials.
struct ClaudeAccount {
    struct Limit {
        var label: String
        var used: Double
        var resets: Date?
    }
    var name: String
    var limits: [Limit]

    static let omp: String? = [
        "/opt/homebrew/bin/omp", "/usr/local/bin/omp", NSHomeDirectory() + "/.local/bin/omp",
        NSHomeDirectory() + "/.bun/bin/omp",
    ].first(where: FileManager.default.isExecutableFile)

    /// Blocks for about a second. Nil when omp did not answer.
    static func load() -> [ClaudeAccount]? {
        guard let omp else { return nil }
        let task = Process()
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: omp)
        task.arguments = [
            "usage", "--provider", "anthropic", "--json", "--redact", "--no-extensions",
        ]
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return nil }
        let timeout = DispatchWorkItem { task.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: timeout)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        timeout.cancel()
        return parse(data)
    }

    static func parse(_ data: Data) -> [ClaudeAccount]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let reports = root["reports"] as? [[String: Any]]
        else { return nil }
        return reports.compactMap { report in
            guard report["provider"] as? String == "anthropic" else { return nil }
            let limits = (report["limits"] as? [[String: Any]] ?? []).compactMap { item -> Limit? in
                // Limits of single models have a third part in the id.
                let names = ["anthropic:5h": "5ч", "anthropic:7d": "нед"]
                guard let label = (item["id"] as? String).flatMap({ names[$0] }),
                    let used = (item["amount"] as? [String: Any])?["usedFraction"] as? Double
                else { return nil }
                let resets = (item["window"] as? [String: Any])?["resetsAt"] as? Double
                return Limit(
                    label: label, used: used,
                    resets: resets.map { Date(timeIntervalSince1970: $0 / 1000) })
            }
            guard !limits.isEmpty else { return nil }
            let plan = (report["metadata"] as? [String: Any])?["subscriptionPlan"] as? String
            return ClaudeAccount(name: plan ?? "Claude", limits: limits)
        }
    }
}

/// A button in the Control Strip that opens and closes the limits, whatever app is in front.
/// Main thread only.
final class LimitsTouchBar: NSObject, NSTouchBarDelegate {
    private static let button = NSTouchBarItem.Identifier("dev.daryn.keepup.limits.button")
    private static let item = NSTouchBarItem.Identifier("dev.daryn.keepup.limits")
    private static let framework = dlopen(
        "/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_NOW)

    static let isAvailable: Bool = {
        typealias ScreenSize = @convention(c) () -> CGSize
        guard ClaudeAccount.omp != nil, let framework,
            let symbol = dlsym(framework, "DFRGetScreenSize"),
            NSTouchBar.responds(
                to: #selector(NSTouchBar.presentSystemModalTouchBar(_:systemTrayItemIdentifier:))),
            NSTouchBarItem.responds(to: #selector(NSTouchBarItem.addSystemTrayItem(_:)))
        else { return false }
        return unsafeBitCast(symbol, to: ScreenSize.self)().width > 0
    }()

    private let view = LimitsView()
    private var tray: NSCustomTouchBarItem?
    private(set) var bar: NSTouchBar?
    private var visibility: NSKeyValueObservation?
    private var isLoading = false
    private var loaded = Date.distantPast
    private var timer: Timer?
    private var updates: AnyCancellable?

    func start() {
        guard LimitsTouchBar.isAvailable else { return }
        updates = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .map { _ in }.prepend(()).receive(on: RunLoop.main)
            .sink { [weak self] in self?.updateButton() }
    }

    private func updateButton() {
        guard Prefs.touchBar != (tray != nil) else { return }
        if let tray {
            close()
            setPresence(false)
            NSTouchBarItem.removeSystemTrayItem(tray)
            self.tray = nil
        } else {
            let item = NSCustomTouchBarItem(identifier: LimitsTouchBar.button)
            let image =
                NSImage(systemSymbolName: "gauge.medium", accessibilityDescription: "Лимиты Claude")
                ?? NSImage()
            item.view = NSButton(image: image, target: self, action: #selector(toggle))
            NSTouchBarItem.addSystemTrayItem(item)
            tray = item
            setPresence(true)
        }
    }

    private func setPresence(_ on: Bool) {
        typealias SetPresence = @convention(c) (CFString, Bool) -> Void
        guard
            let symbol = dlsym(
                LimitsTouchBar.framework, "DFRElementSetControlStripPresenceForIdentifier")
        else { return }
        unsafeBitCast(symbol, to: SetPresence.self)(
            LimitsTouchBar.button.rawValue as CFString, on)
    }

    @objc func toggle() {
        bar == nil ? open() : close()
    }

    private func open() {
        let bar = NSTouchBar()
        bar.delegate = self
        bar.defaultItemIdentifiers = [LimitsTouchBar.item]
        self.bar = bar
        NSTouchBar.presentSystemModalTouchBar(bar, systemTrayItemIdentifier: LimitsTouchBar.button)
        // The cross on the left hides the bar without telling us.
        visibility = bar.observe(\.isVisible, options: [.old, .new]) { [weak self] bar, change in
            guard change.oldValue == true, change.newValue == false else { return }
            // It also blinks when the app in front changes, only a lasting change counts.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if self?.bar === bar, !bar.isVisible { self?.close() }
            }
        }
        load()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.load()
        }
    }

    private func close() {
        timer?.invalidate()
        timer = nil
        visibility = nil
        if let bar { NSTouchBar.dismissSystemModalTouchBar(bar) }
        bar = nil
        // The system takes the button away when the bar opens and does not bring it back.
        setPresence(true)
    }

    private func load() {
        view.needsDisplay = true  // the time left has changed
        guard !isLoading, Date().timeIntervalSince(loaded) > 50 else { return }
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let accounts = ClaudeAccount.load()
            DispatchQueue.main.async { [self] in
                isLoading = false
                loaded = Date()
                // After a failure the previous numbers stay.
                if let accounts { view.accounts = accounts }
            }
        }
    }

    func touchBar(
        _: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier
    ) -> NSTouchBarItem? {
        let item = NSCustomTouchBarItem(identifier: identifier)
        item.view = view
        return item
    }
}

final class LimitsView: NSView {
    private static let limitWidth: CGFloat = 108
    var accounts: [ClaudeAccount]? {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 30))
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private func nameWidth(_ account: ClaudeAccount) -> CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        return ceil((account.name as NSString).size(withAttributes: [.font: font]).width) + 10
    }
    override var intrinsicContentSize: NSSize {
        let width = (accounts ?? []).reduce(0) {
            $0 + nameWidth($1) + CGFloat($1.limits.count) * LimitsView.limitWidth + 14
        }
        return NSSize(width: max(200, width), height: 30)
    }

    override func draw(_: NSRect) {
        guard let accounts, !accounts.isEmpty else {
            Kit.text(
                accounts == nil ? "Узнаю лимиты Claude…" : "Лимиты Claude неизвестны",
                NSRect(x: 0, y: 7, width: 200, height: 16), 13, .regular, Theme.secondary)
            return
        }
        var x: CGFloat = 0
        for account in accounts {
            let width = nameWidth(account)
            Kit.text(account.name, NSRect(x: x, y: 7, width: width, height: 17), 13, .semibold)
            x += width
            for limit in account.limits {
                draw(limit, x)
                x += LimitsView.limitWidth
            }
            x += 14
        }
    }

    private func draw(_ limit: ClaudeAccount.Limit, _ x: CGFloat) {
        let width = LimitsView.limitWidth - 12
        // A window that has already ended starts from zero.
        let isOver = limit.resets.map { $0 < Date() } ?? false
        let used = isOver ? 0 : max(0, min(1, limit.used))
        Kit.text(
            "\(limit.label) \(Format.percent(used))", NSRect(x: x, y: 4, width: 64, height: 15), 12,
            .semibold)
        if let resets = limit.resets, !isOver {
            Kit.text(
                LimitsView.left(resets), NSRect(x: x + 50, y: 5, width: width - 50, height: 14), 11,
                .regular, Theme.secondary, .right)
        }
        let track = NSRect(x: x, y: 22, width: width, height: 4)
        NSColor.white.withAlphaComponent(0.2).setFill()
        NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()
        guard used > 0 else { return }
        (used >= 0.85 ? Theme.red : used >= 0.6 ? Theme.orange : Theme.green).setFill()
        NSBezierPath(
            roundedRect: NSRect(x: x, y: 22, width: max(4, width * used), height: 4), xRadius: 2,
            yRadius: 2
        ).fill()
    }

    private static func left(_ date: Date) -> String {
        let minutes = Int(date.timeIntervalSinceNow / 60)
        if minutes >= 1440 { return "\(minutes / 1440)д \(minutes / 60 % 24)ч" }
        if minutes >= 600 { return "\(minutes / 60)ч" }
        return minutes >= 60 ? "\(minutes / 60)ч \(minutes % 60)м" : "\(minutes)м"
    }
}
