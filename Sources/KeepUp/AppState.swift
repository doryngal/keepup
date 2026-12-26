import AppKit
import Combine
import IOKit.pwr_mgt
import UserNotifications

class AppState: ObservableObject {
    @Published var isSleepPrevented = false
    @Published var lidAwake = false
    @Published var sleepTimerLabel: String? = nil
    @Published var clipHistory: [String] = []

    var assertionID: IOPMAssertionID = 0

    init() { Admin.shared.$lid.assign(to: &$lidAwake) }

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

    private func keepAwakeWithLidClosed() {
        Admin.shared.request { [weak self] granted in
            guard let self, isSleepPrevented else { return }
            if granted {
                Admin.shared.setLid(true)
            } else {
                notify(title: "KeepUp", body: "Без пароля мак уснёт при закрытии крышки")
            }
        }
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
        Admin.shared.setLid(false)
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
