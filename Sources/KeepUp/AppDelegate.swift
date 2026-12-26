import AppKit
import Foundation
import IOKit.pwr_mgt
import UserNotifications

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var menu: NSMenu!

    // Sleep prevention
    var assertionID: IOPMAssertionID = 0
    var isSleepPrevented = false
    var timerJob: DispatchWorkItem?

    // Network monitor
    var netTimer: Timer?
    var prevBytesIn: UInt64 = 0
    var prevBytesOut: UInt64 = 0

    // Clipboard
    var clipHistory: [String] = []
    var lastChangeCount = 0

    // Battery warning
    var batteryTimer: Timer?
    var batteryWarned = false

    func applicationDidFinishLaunching(_ n: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        updateIcon()

        setupMenu()
        startNetworkMonitor()
        startClipboardMonitor()
        startBatteryMonitor()
    }

    // MARK: - Menu
    func setupMenu() {
        menu = NSMenu()

        let sleepToggle = NSMenuItem(
            title: sleepTitle(), action: #selector(toggleSleep), keyEquivalent: "s")
        sleepToggle.target = self
        sleepToggle.tag = 1
        menu.addItem(sleepToggle)

        menu.addItem(NSMenuItem.separator())

        let timerMenu = NSMenu()
        for h in [1, 2, 3, 4, 8] {
            let item = NSMenuItem(
                title: "\(h) ч", action: #selector(startTimer(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = h
            timerMenu.addItem(item)
        }
        let cancelTimer = NSMenuItem(
            title: "Отменить таймер", action: #selector(cancelTimer), keyEquivalent: "")
        cancelTimer.target = self
        timerMenu.addItem(NSMenuItem.separator())
        timerMenu.addItem(cancelTimer)

        let timerItem = NSMenuItem(title: "⏱ Таймер «не спать»", action: nil, keyEquivalent: "")
        timerItem.submenu = timerMenu
        menu.addItem(timerItem)

        menu.addItem(NSMenuItem.separator())

        // Clipboard header
        let clipHeader = NSMenuItem(title: "📋 Буфер обмена", action: nil, keyEquivalent: "")
        clipHeader.isEnabled = false
        clipHeader.tag = 10
        menu.addItem(clipHeader)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(
            title: "Выйти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    func sleepTitle() -> String {
        isSleepPrevented ? "☕ Выключить режим «не спать»" : "☕ Включить режим «не спать»"
    }

    // MARK: - Sleep Prevention
    @objc func toggleSleep() {
        isSleepPrevented ? disableSleep() : enableSleep()
        updateMenu()
        updateIcon()
    }

    func enableSleep() {
        let reason = "KeepUp: пользователь включил режим без сна" as CFString
        IOPMAssertionCreateWithName(
            kIOPMAssertionTypeNoDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason, &assertionID)
        // Предотвращаем сон при закрытии крышки
        IOPMAssertionCreateWithName(
            "PreventUserIdleSystemSleep" as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason, &assertionID)
        isSleepPrevented = true
        showNotification(title: "KeepUp", body: "☕ Режим «не спать» включён")
    }

    func disableSleep() {
        IOPMAssertionRelease(assertionID)
        assertionID = 0
        isSleepPrevented = false
        timerJob?.cancel()
        timerJob = nil
        showNotification(title: "KeepUp", body: "💤 Обычный режим сна восстановлен")
    }

    // MARK: - Timer
    @objc func startTimer(_ sender: NSMenuItem) {
        guard let hours = sender.representedObject as? Int else { return }
        timerJob?.cancel()
        if !isSleepPrevented { enableSleep() }
        let work = DispatchWorkItem { [weak self] in
            self?.disableSleep()
            self?.updateMenu()
            self?.updateIcon()
        }
        timerJob = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(hours * 3600), execute: work)
        showNotification(
            title: "KeepUp", body: "⏱ Не спать \(hours) ч. Автовыключение через \(hours) ч.")
        updateMenu()
        updateIcon()
    }

    @objc func cancelTimer() {
        timerJob?.cancel()
        timerJob = nil
        if isSleepPrevented { disableSleep() }
        updateMenu()
        updateIcon()
    }

    // MARK: - Network Monitor
    func startNetworkMonitor() {
        netTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.updateNetworkSpeed()
        }
        netTimer?.tolerance = 0.5
    }

    func updateNetworkSpeed() {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return }
        var bytesIn: UInt64 = 0
        var bytesOut: UInt64 = 0
        var ptr = first
        while true {
            let flags = Int32(ptr.pointee.ifa_flags)
            if flags & IFF_LOOPBACK == 0, flags & IFF_UP != 0 {
                if ptr.pointee.ifa_addr.pointee.sa_family == UInt8(AF_LINK) {
                    let data = unsafeBitCast(
                        ptr.pointee.ifa_data, to: UnsafeMutablePointer<if_data>.self)
                    bytesIn += UInt64(data.pointee.ifi_ibytes)
                    bytesOut += UInt64(data.pointee.ifi_obytes)
                }
            }
            if ptr.pointee.ifa_next == nil { break }
            ptr = ptr.pointee.ifa_next
        }
        freeifaddrs(ifaddr)

        if prevBytesIn > 0 {
            let inSpeed = Double(bytesIn - prevBytesIn) / 2 / 1024
            let outSpeed = Double(bytesOut - prevBytesOut) / 2 / 1024
            let inStr =
                inSpeed > 1024
                ? String(format: "%.1fМ", inSpeed / 1024) : String(format: "%.0fК", inSpeed)
            let outStr =
                outSpeed > 1024
                ? String(format: "%.1fМ", outSpeed / 1024) : String(format: "%.0fК", outSpeed)
            DispatchQueue.main.async { [weak self] in
                self?.updateIcon(netIn: inStr, netOut: outStr)
            }
        }
        prevBytesIn = bytesIn
        prevBytesOut = bytesOut
    }

    // MARK: - Clipboard
    func startClipboardMonitor() {
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.checkClipboard()
        }
    }

    func checkClipboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChangeCount else { return }
        lastChangeCount = pb.changeCount
        if let str = pb.string(forType: .string), !str.isEmpty {
            clipHistory.insert(str, at: 0)
            if clipHistory.count > 20 { clipHistory.removeLast() }
            updateClipMenu()
        }
    }

    func updateClipMenu() {
        // Удаляем старые clip-пункты (tag 20+)
        menu.items.filter { $0.tag >= 20 }.forEach { menu.removeItem($0) }

        // Вставляем после clipHeader (tag 10)
        guard let headerIdx = menu.items.firstIndex(where: { $0.tag == 10 }) else { return }
        let insertFrom = headerIdx + 1

        for (i, text) in clipHistory.prefix(10).enumerated() {
            let short = String(text.prefix(50)).replacingOccurrences(of: "\n", with: " ")
            let item = NSMenuItem(title: short, action: #selector(pasteClip(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = text
            item.tag = 20 + i
            menu.insertItem(item, at: insertFrom + i)
        }
    }

    @objc func pasteClip(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        // Вставляем в активное приложение
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            let src = CGEventSource(stateID: .hidSystemState)
            let vKey: CGKeyCode = 9  // V
            CGEvent(keyboardEventSource: src, virtualKey: vKey, keyDown: true)?.flags = .maskCommand
            CGEvent(keyboardEventSource: src, virtualKey: vKey, keyDown: true)?
                .post(tap: .cgAnnotatedSessionEventTap)
            CGEvent(keyboardEventSource: src, virtualKey: vKey, keyDown: false)?
                .post(tap: .cgAnnotatedSessionEventTap)
        }
    }

    // MARK: - Battery
    func startBatteryMonitor() {
        batteryTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.checkBattery()
        }
        checkBattery()
    }

    func checkBattery() {
        // Читаем батарею через pmset — не требует IOPowerSources framework
        let task = Process()
        task.launchPath = "/usr/bin/pmset"
        task.arguments = ["-g", "batt"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.launch()
        task.waitUntilExit()
        let output =
            String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        // Пример строки: "Now drawing from 'Battery Power'; 85%; discharging; 3:12 remaining"
        let isCharging = output.contains("AC Power") || output.contains("charging")
        if !isCharging,
            let range = output.range(of: #"(\d+)%"#, options: .regularExpression),
            let cap = Int(output[range].dropLast())
        {
            if cap <= 20 && !batteryWarned {
                batteryWarned = true
                showNotification(title: "🔋 KeepUp", body: "Батарея \(cap)%. Подключи зарядку!")
            } else if cap > 20 {
                batteryWarned = false
            }
        }
    }

    // MARK: - UI helpers
    func updateIcon(netIn: String = "—", netOut: String = "—") {
        let sleepIcon = isSleepPrevented ? "☕" : "💤"
        statusItem.button?.title = "\(sleepIcon) ↓\(netIn) ↑\(netOut)"
    }

    func updateMenu() {
        if let item = menu.item(withTag: 1) {
            item.title = sleepTitle()
        }
    }

    func showNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(
            identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }
}
