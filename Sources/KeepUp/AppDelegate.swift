import AppKit
import Combine
import UserNotifications

class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var statusItem: NSStatusItem!
    var floatingPanel: FloatingPanel!
    let state = AppState()
    let monitor = Monitor()

    private var widget: DesktopWidget?
    private let limits = LimitsTouchBar()

    private var showTimer: Timer?
    private var hideTimer: Timer?
    private var isShowing = false
    /// Opened by a click: stays until the next click elsewhere, wherever the cursor goes.
    private var isPinned = false
    private var cancellables = Set<AnyCancellable>()
    private var clipTimer: Timer?
    private var clipLastCount = 0
    private var alertTicks: [Alert: Int] = [:]

    func applicationDidFinishLaunching(_: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.action = #selector(buttonClicked)
        statusItem.button?.target = self
        statusItem.button?.setAccessibilityLabel("KeepUp")
        // The button itself ignores drops, its window forwards them to the delegate.
        statusItem.button?.window?.registerForDraggedTypes(Shelf.dropTypes)
        statusItem.button?.window?.delegate = self
        floatingPanel = FloatingPanel(state: state, monitor: monitor)
        startMouseTracking()
        UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound]) { _, _ in }

        clipTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.checkClipboard()
        }
        clipTimer?.tolerance = 0.3

        monitor.$now.receive(on: RunLoop.main)
            .sink { [weak self] snapshot in self?.checkAlerts(snapshot) }
            .store(in: &cancellables)
        monitor.$now.map { _ in }
            .merge(
                with: state.$isSleepPrevented.map { _ in },
                NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
                    .map { _ in }
            )
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                guard let self else { return }
                statusItem.button?.image = StatusImage.make(monitor, awake: state.isSleepPrevented)
            }
            .store(in: &cancellables)
        monitor.start()

        Admin.shared.notify = { [weak self] in self?.state.notify(title: "KeepUp", body: $0) }
        Shelf.shared.notify = { [weak self] in self?.state.notify(title: "KeepUp", body: $0) }
        RemoteServer.shared.monitor = monitor
        RemoteServer.shared.start()
        limits.start()
        Trackpad.shared.toggleAwake = { [state] in
            state.toggleSleep()
            return state.isSleepPrevented
        }
        Trackpad.shared.openPanel = { [weak self] in self?.buttonClicked() }
        Trackpad.shared.start()
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .map { _ in }.prepend(()).receive(on: RunLoop.main)
            .sink { [weak self] in self?.updateWidget() }
            .store(in: &cancellables)
        // `open -a KeepUp --args --setup` asks for every permission at once.
        if CommandLine.arguments.contains("--setup") {
            NSApp.activate(ignoringOtherApps: true)
            WiFiAccess.shared.request()
            Admin.shared.request()
        }
    }

    private func updateWidget() {
        guard Prefs.widget != (widget != nil) else { return }
        widget?.orderOut(nil)
        widget = Prefs.widget ? DesktopWidget(monitor: monitor) : nil
    }

    // MARK: - Panel

    @objc func buttonClicked() {
        if isPinned {
            hidePanel()
        } else {
            isPinned = true
            if !isShowing { showPanel() }
        }
    }

    func showPanel() {
        guard let button = statusItem.button, let window = button.window,
            let screen = window.screen
        else { return }
        isShowing = true
        floatingPanel.show(
            below: window.convertToScreen(button.convert(button.bounds, to: nil)), on: screen.frame)
    }

    func hidePanel() {
        guard isShowing else { return }
        isShowing = false
        isPinned = false
        cancelTimers()
        floatingPanel.hide()
    }

    // MARK: - Files dropped on the icon

    @objc func draggingEntered(_: NSDraggingInfo) -> NSDragOperation {
        floatingPanel.open(.files)
        if !isShowing { showPanel() }
        return .copy
    }
    @objc func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        Shelf.shared.accept(info.draggingPasteboard)
    }

    // MARK: - Hover detection

    func startMouseTracking() {
        NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            self?.checkMouse()
        }
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] _ in
            guard let self, !cursorOnButton else { return }
            hidePanel()
        }
        // Movement over KeepUp's own windows is not reported to the global monitor.
        NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
            self?.checkMouse()
            return event
        }
    }

    private var cursorOnButton: Bool {
        guard let button = statusItem.button, let window = button.window else { return false }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
            .insetBy(dx: -2, dy: -4).contains(NSEvent.mouseLocation)
    }

    private var cursorOnPanel: Bool {
        isShowing && floatingPanel.hoverArea.insetBy(dx: -12, dy: -12).contains(NSEvent.mouseLocation)
    }

    private func cancelTimers() {
        showTimer?.invalidate()
        showTimer = nil
        hideTimer?.invalidate()
        hideTimer = nil
    }

    func checkMouse() {
        if isShowing, floatingPanel.frame.contains(NSEvent.mouseLocation) {
            floatingPanel.cursorEntered()
        }
        if cursorOnButton {
            hideTimer?.invalidate()
            hideTimer = nil
            guard !isShowing, showTimer == nil else { return }
            showTimer = Timer.scheduledTimer(withTimeInterval: 0.18, repeats: false) {
                [weak self] _ in
                guard let self else { return }
                showTimer = nil
                if cursorOnButton, !isShowing { showPanel() }
            }
        } else if cursorOnPanel {
            cancelTimers()
        } else {
            showTimer?.invalidate()
            showTimer = nil
            guard isShowing, !isPinned, hideTimer == nil else { return }
            hideTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) {
                [weak self] _ in
                guard let self else { return }
                hideTimer = nil
                if !isPinned, !cursorOnPanel, !cursorOnButton { hidePanel() }
            }
        }
    }

    // MARK: - Clipboard

    func checkClipboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != clipLastCount else { return }
        clipLastCount = pb.changeCount
        // Password managers mark secrets with this type; never keep them.
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        guard pb.types?.contains(concealed) != true,
            let str = pb.string(forType: .string),
            !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        state.clipHistory.insert(str, at: 0)
        if state.clipHistory.count > 20 { state.clipHistory.removeLast() }
    }

    // MARK: - Alerts

    /// Fires once when a condition has held long enough, and again only after it cleared.
    private func checkAlerts(_ s: Snapshot) {
        let free = s.volumes.first?.free ?? .infinity
        let level = s.battery.map { $0.onAC ? 100 : $0.level } ?? 100
        let conditions: [(Alert, Bool, seconds: Double, String)] = [
            (.cpu, s.cpu > 0.9, 60, "Процессор загружен больше чем на 90% уже минуту"),
            (.memory, s.pressure >= 4, 10, "Памяти не хватает, закрой лишние программы"),
            (.disk, free < 10e9, 10, "На диске осталось \(Format.disk(free))"),
            (.heat, s.cpuTemperature ?? 0 > 95, 30, "Процессор нагрелся выше 95°"),
            (.battery, level <= 20, 0, "Батарея \(level)%. Подключи зарядку!"),
        ]
        for (alert, active, seconds, text) in conditions {
            guard active, Prefs.alerts.contains(alert.rawValue) else {
                alertTicks[alert] = 0
                continue
            }
            let ticks = alertTicks[alert, default: 0] + 1
            alertTicks[alert] = ticks
            if ticks == Int(seconds / Monitor.interval) + 1 {
                state.notify(title: "KeepUp", body: text)
            }
        }
    }
}
