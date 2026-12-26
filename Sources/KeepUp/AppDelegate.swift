import AppKit
import Combine
import Foundation
import IOKit.pwr_mgt
import UserNotifications

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var floatingPanel: FloatingPanel!
    let state = AppState()

    private var mouseMonitor: Any?
    private var showTimer: Timer?
    private var hideTimer: Timer?
    private var isShowing = false
    private var cancellables = Set<AnyCancellable>()

    // Network
    private var netTimer: Timer?
    private var prevBytesIn: UInt64 = 0
    private var prevBytesOut: UInt64 = 0

    // Clipboard
    private var clipTimer: Timer?
    private var clipLastCount = 0

    // Battery
    private var batteryTimer: Timer?
    private var batteryWarned = false

    func applicationDidFinishLaunching(_: Notification) {
        setupStatusItem()
        floatingPanel = FloatingPanel(state: state)
        startMonitors()
        startMouseTracking()
        UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound]) { _, _ in }

        // Sync status bar when state changes
        state.$isSleepPrevented.combineLatest(state.$netIn, state.$netOut)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _, _ in self?.updateStatusBar() }
            .store(in: &cancellables)
    }

    // MARK: - Status bar

    func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let btn = statusItem.button else { return }
        btn.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        btn.action = #selector(buttonClicked)
        btn.target = self
        updateStatusBar()
    }

    func updateStatusBar() {
        let icon = state.isSleepPrevented ? "☕" : "💤"
        statusItem.button?.title = "\(icon) ↓\(state.netIn) ↑\(state.netOut)"
    }

    @objc func buttonClicked() {
        isShowing ? hidePanel() : showPanel()
    }

    // MARK: - Panel

    func showPanel() {
        guard let rect = statusItemScreenRect() else { return }
        isShowing = true
        floatingPanel.positionBelow(buttonRect: rect)
        floatingPanel.showAnimated()
    }

    func hidePanel() {
        guard isShowing else { return }
        isShowing = false
        hideTimer = nil
        floatingPanel.hideAnimated()
    }

    func statusItemScreenRect() -> NSRect? {
        guard let btn = statusItem.button, let win = btn.window else { return nil }
        return win.convertToScreen(btn.convert(btn.bounds, to: nil))
    }

    // MARK: - Hover detection

    func startMouseTracking() {
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            DispatchQueue.main.async { self?.checkMouse() }
        }
    }

    func checkMouse() {
        let mouse = NSEvent.mouseLocation
        guard let btnRect = statusItemScreenRect() else { return }
        let hoverZone = btnRect.insetBy(dx: -6, dy: -6)
        let panelZone = isShowing ? floatingPanel.frame.insetBy(dx: -20, dy: -20) : .zero

        if hoverZone.contains(mouse) {
            hideTimer?.invalidate()
            hideTimer = nil
            if !isShowing {
                if showTimer == nil {
                    showTimer = Timer.scheduledTimer(withTimeInterval: 0.18, repeats: false) {
                        [weak self] _ in
                        self?.showTimer = nil
                        self?.showPanel()
                    }
                }
            }
        } else if isShowing && panelZone.contains(mouse) {
            showTimer?.invalidate()
            showTimer = nil
            hideTimer?.invalidate()
            hideTimer = nil
        } else {
            showTimer?.invalidate()
            showTimer = nil
            if isShowing && hideTimer == nil {
                hideTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) {
                    [weak self] _ in
                    self?.hideTimer = nil
                    self?.hidePanel()
                }
            }
        }
    }

    // MARK: - Network

    func startMonitors() {
        netTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.updateNetwork()
        }
        netTimer?.tolerance = 0.5

        clipTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.checkClipboard()
        }

        batteryTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.checkBattery()
        }
        checkBattery()
    }

    func updateNetwork() {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return }
        var inB: UInt64 = 0
        var outB: UInt64 = 0
        var ptr = first
        repeat {
            let f = Int32(ptr.pointee.ifa_flags)
            if f & IFF_LOOPBACK == 0, f & IFF_UP != 0,
                ptr.pointee.ifa_addr.pointee.sa_family == UInt8(AF_LINK)
            {
                let d = unsafeBitCast(ptr.pointee.ifa_data, to: UnsafeMutablePointer<if_data>.self)
                inB += UInt64(d.pointee.ifi_ibytes)
                outB += UInt64(d.pointee.ifi_obytes)
            }
            if ptr.pointee.ifa_next == nil { break }
            ptr = ptr.pointee.ifa_next
        } while true
        freeifaddrs(ifaddr)

        if prevBytesIn > 0 {
            state.netIn = fmt(Double(inB - prevBytesIn) / 2 / 1024)
            state.netOut = fmt(Double(outB - prevBytesOut) / 2 / 1024)
        }
        prevBytesIn = inB
        prevBytesOut = outB
    }

    func fmt(_ kb: Double) -> String {
        kb >= 1024 ? String(format: "%.1fМ", kb / 1024) : String(format: "%.0fК", kb)
    }

    // MARK: - Clipboard

    func checkClipboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != clipLastCount else { return }
        clipLastCount = pb.changeCount
        guard let str = pb.string(forType: .string),
            !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        state.clipHistory.insert(str, at: 0)
        if state.clipHistory.count > 20 { state.clipHistory.removeLast() }
    }

    // MARK: - Battery

    func checkBattery() {
        let t = Process()
        t.launchPath = "/usr/bin/pmset"
        t.arguments = ["-g", "batt"]
        let p = Pipe()
        t.standardOutput = p
        t.launch()
        t.waitUntilExit()
        let out = String(data: p.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        state.isCharging = out.contains("AC Power") || out.contains("charging")
        if let r = out.range(of: #"(\d+)%"#, options: .regularExpression),
            let cap = Int(out[r].dropLast())
        {
            state.batteryPercent = cap
            if cap <= 20, !state.isCharging, !batteryWarned {
                batteryWarned = true
                state.notify(title: "🔋 KeepUp", body: "Батарея \(cap)%. Подключи зарядку!")
            } else if cap > 25 {
                batteryWarned = false
            }
        }
    }
}
