import AppKit
import Combine
import IOKit.pwr_mgt
import UserNotifications

class AppState: ObservableObject {
    @Published var isSleepPrevented = false
    @Published var lidAwake = false
    @Published var sleepTimerLabel: String? = nil
    @Published var netIn = "—"
    @Published var netOut = "—"
    @Published var clipHistory: [String] = []
    @Published var batteryPercent: Int = 100
    @Published var isCharging = true

    var assertionID: IOPMAssertionID = 0
    private var lidFlag: String?

    var sleepStatus: String {
        if !isSleepPrevented { return "Крышка → сон" }
        return lidAwake ? "Не уснёт и с закрытой крышкой" : "Не уснёт, пока крышка открыта"
    }

    var sleepTimerWork: DispatchWorkItem?
    var sleepEndDate: Date?
    var countdownTimer: Timer?

    func toggleSleep() {
        isSleepPrevented ? disableSleep() : enableSleep()
    }

    func enableSleep() {
        let reason = "KeepUp: no sleep" as CFString
        IOPMAssertionCreateWithName(
            "PreventUserIdleSystemSleep" as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason, &assertionID)
        isSleepPrevented = true
        keepAwakeWithLidClosed()
    }

    /// Power assertions do not stop lid-close sleep; only `pmset disablesleep` does, and it needs
    /// root. One authorization starts a root watcher that restores normal sleep as soon as the
    /// flag file is removed or KeepUp exits for any reason, including a crash.
    private func keepAwakeWithLidClosed() {
        let flag = "/tmp/keepup-\(UUID().uuidString)"
        guard FileManager.default.createFile(atPath: flag, contents: nil) else { return }
        lidFlag = flag
        let pid = ProcessInfo.processInfo.processIdentifier
        let watcher =
            "trap 'pmset -a disablesleep 0; exit' TERM INT HUP; "
            + "while [ -e \(flag) ] && kill -0 \(pid); do sleep 1; done; pmset -a disablesleep 0"
        let command =
            "/usr/bin/pmset -a disablesleep 1 && { /bin/sh -c \\\"\(watcher)\\\" >/dev/null 2>&1 & }"
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", "do shell script \"\(command)\" with administrator privileges"]
        task.terminationHandler = { [weak self] done in
            let granted = done.terminationStatus == 0
            DispatchQueue.main.async {
                guard let self, self.lidFlag == flag else { return }
                self.lidAwake = granted
                if !granted {
                    self.releaseLid()
                    self.notify(
                        title: "KeepUp", body: "Без пароля мак уснёт при закрытии крышки")
                }
            }
        }
        do { try task.run() } catch { releaseLid() }
    }

    private func releaseLid() {
        if let flag = lidFlag { try? FileManager.default.removeItem(atPath: flag) }
        lidFlag = nil
        lidAwake = false
    }

    func disableSleep() {
        if assertionID != 0 {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
        }
        sleepTimerWork?.cancel()
        sleepTimerWork = nil
        countdownTimer?.invalidate()
        countdownTimer = nil
        sleepEndDate = nil
        sleepTimerLabel = nil
        isSleepPrevented = false
        releaseLid()
        notify(title: "KeepUp 💤", body: "Обычный режим сна восстановлен")
    }

    func startTimer(hours: Int) {
        if !isSleepPrevented { enableSleep() }
        sleepTimerWork?.cancel()
        sleepEndDate = Date().addingTimeInterval(Double(hours * 3600))
        let work = DispatchWorkItem { [weak self] in
            DispatchQueue.main.async { self?.disableSleep() }
        }
        sleepTimerWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(hours * 3600), execute: work)
        startCountdown()
        notify(title: "KeepUp ⏱", body: "Не спать \(hours) ч. Автовыключение.")
    }

    private func startCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.tick()
        }
        tick()
    }

    private func tick() {
        guard let end = sleepEndDate else {
            sleepTimerLabel = nil
            return
        }
        let r = max(0, end.timeIntervalSinceNow)
        if r == 0 {
            sleepTimerLabel = nil
            return
        }
        let h = Int(r) / 3600
        let m = (Int(r) % 3600) / 60
        let s = Int(r) % 60
        sleepTimerLabel = h > 0 ? "\(h)ч \(m)м" : "\(m)м \(s)с"
    }

    func notify(title: String, body: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        UNUserNotificationCenter.current()
            .add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}
