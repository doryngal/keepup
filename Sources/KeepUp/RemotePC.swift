import Foundation

/// One reading from a Windows PC over SSH. `ok == false` means the PC didn't answer in time;
/// `error` carries a short reason to show, never a stack trace.
struct RemotePCSnapshot {
    var ok = false
    var cpu = 0
    var cores = 0
    var ramTotalMB = 0
    var ramFreeMB = 0
    var diskTotalGB = 0.0
    var diskFreeGB = 0.0
    var bootedMinutesAgo: Int?
    var pingMS = 0
    var error: String?
}

/// Polls a Windows PC over SSH (through Tailscale or plain LAN) every few seconds. Idle until a
/// page asks for it and stopped the moment that page closes, so a PC that's off or unreachable
/// never slows down the rest of the app. One request in flight at a time.
final class RemotePC {
    static let shared = RemotePC()
    private var timer: Timer?
    private var inFlight = false
    var onUpdate: (() -> Void)?
    private(set) var last: RemotePCSnapshot?

    func start() {
        guard timer == nil else { return }
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.poll()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func poll() {
        guard !inFlight else { return }
        let host = Prefs.remotePCHost.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else {
            last = RemotePCSnapshot(error: "Адрес не задан")
            onUpdate?()
            return
        }
        inFlight = true
        let start = Date()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = [
            "-o", "ConnectTimeout=6", "-o", "BatchMode=yes", "-o",
            "StrictHostKeyChecking=accept-new",
            host, Self.remoteCommand,
        ]
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice

        DispatchQueue.global(qos: .utility).async { [weak self] in
            do {
                try process.run()
            } catch {
                DispatchQueue.main.async {
                    self?.inFlight = false
                    self?.last = RemotePCSnapshot(error: "ssh недоступен на этом маке")
                    self?.onUpdate?()
                }
                return
            }
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 9, execute: timeout)
            process.waitUntilExit()
            timeout.cancel()
            let out = String(
                decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let err = String(
                decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            DispatchQueue.main.async {
                self?.inFlight = false
                self?.last = Self.parse(
                    out: out.trimmingCharacters(in: .whitespacesAndNewlines),
                    err: err.trimmingCharacters(in: .whitespacesAndNewlines),
                    status: process.terminationStatus, pingMS: ms)
                self?.onUpdate?()
            }
        }
    }

    /// Plain numbers and one ISO date only, so there's no code-page mismatch to garble Cyrillic.
    private static let remoteCommand = """
        powershell -NoProfile -Command "$o=Get-CimInstance Win32_OperatingSystem;\
        $c=Get-CimInstance Win32_Processor;\
        $d=Get-CimInstance Win32_LogicalDisk -Filter \\"DeviceID='C:'\\";\
        ($c.LoadPercentage,$c.NumberOfCores,$o.TotalVisibleMemorySize,$o.FreePhysicalMemory,\
        [int64]$d.Size,[int64]$d.FreeSpace,$o.LastBootUpTime.ToString('s') -join '|')"
        """

    private static func parse(out: String, err: String, status: Int32, pingMS: Int)
        -> RemotePCSnapshot
    {
        let parts = out.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard status == 0, parts.count >= 7,
            let cpu = Int(parts[0]), let cores = Int(parts[1]),
            let ramTotal = Int(parts[2]), let ramFree = Int(parts[3]),
            let diskTotal = Double(parts[4]), let diskFree = Double(parts[5])
        else {
            let reason = !err.isEmpty ? err : (out.isEmpty ? "Нет ответа" : out)
            return RemotePCSnapshot(pingMS: pingMS, error: String(reason.prefix(140)))
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        formatter.timeZone = TimeZone.current
        let booted = formatter.date(from: parts[6])
            .map { Int(-$0.timeIntervalSinceNow / 60) }
        return RemotePCSnapshot(
            ok: true, cpu: cpu, cores: cores, ramTotalMB: ramTotal / 1024,
            ramFreeMB: ramFree / 1024,
            diskTotalGB: diskTotal / 1_073_741_824, diskFreeGB: diskFree / 1_073_741_824,
            bootedMinutesAgo: booted, pingMS: pingMS)
    }
}
