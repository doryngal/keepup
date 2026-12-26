import Foundation

/// The part of KeepUp that runs as root, started by `Admin` after the password prompt.
/// It obeys only the KeepUp process that started it and undoes everything when that one is gone.
///
/// Commands, one per line: `lid 0|1`, `fan auto|<percent>`, `power 0|1`.
/// Replies: `lid 0|1`, `fan auto|<percent>|failed|hot`, `watts <cpu> <gpu> <ane>`.
final class Helper {
    private static var stopped = false
    private let socket: Int32
    private let fans = FanControl()
    private var lid = false
    private var metrics: (task: Process, pipe: Pipe)?
    private var input = LineBuffer()
    private var metricsInput = LineBuffer()
    private var watts: [String: Double] = [:]

    static func main(path: String, owner: pid_t) -> Never {
        guard getuid() == 0, let socket = UnixSocket.connect(path),
            UnixSocket.peer(socket).pid == owner
        else { exit(1) }
        signal(SIGPIPE, SIG_IGN)
        // No SA_RESTART, so `poll` returns at once.
        var action = sigaction()
        action.__sigaction_u.__sa_handler = { _ in Helper.stopped = true }
        for number in [SIGTERM, SIGINT, SIGHUP] { sigaction(number, &action, nil) }
        Helper(socket).run()
    }

    private init(_ socket: Int32) { self.socket = socket }

    private func run() -> Never {
        while !Helper.stopped {
            var files = [pollfd(fd: socket, events: Int16(POLLIN), revents: 0)]
            if let metrics {
                files.append(
                    pollfd(
                        fd: metrics.pipe.fileHandleForReading.fileDescriptor,
                        events: Int16(POLLIN), revents: 0))
            }
            guard poll(&files, nfds_t(files.count), 2000) >= 0 else { continue }
            if files[0].revents != 0 {
                guard let lines = input.read(socket) else { break }
                lines.forEach(obey)
            }
            if files.count > 1, files[1].revents != 0, let metrics {
                if let lines = metricsInput.read(metrics.pipe.fileHandleForReading.fileDescriptor) {
                    lines.forEach(parseMetrics)
                } else {
                    stopMetrics()
                }
            }
            if fans.guardHeat() { reply("fan hot") }
        }
        fans.restore()
        if lid { _ = setLid(false) }
        stopMetrics()
        exit(0)
    }

    private func reply(_ line: String) { UnixSocket.send(socket, line) }

    private func obey(_ line: String) {
        let words = line.split(separator: " ")
        guard words.count == 2 else { return }
        switch (words[0], words[1]) {
        case ("lid", let value):
            let on = value == "1"
            if setLid(on) { lid = on }
            reply("lid \(lid ? 1 : 0)")
        case ("fan", "auto"):
            fans.restore()
            reply("fan auto")
        case ("fan", let value):
            guard let percent = Int(value), (0...100).contains(percent) else { return }
            if fans.force(percent) {
                reply("fan \(percent)")
            } else {
                fans.restore()
                reply("fan failed")
            }
        case ("power", let value):
            value == "1" ? startMetrics() : stopMetrics()
        default: break
        }
    }

    /// Power assertions do not stop lid-close sleep; only `disablesleep` does.
    private func setLid(_ awake: Bool) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        task.arguments = ["-a", "disablesleep", awake ? "1" : "0"]
        guard (try? task.run()) != nil else { return false }
        task.waitUntilExit()
        return task.terminationStatus == 0
    }

    // MARK: - Power

    private func startMetrics() {
        guard metrics == nil else { return }
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/powermetrics")
        task.arguments = ["-b", "1", "-i", "2000", "--samplers", "cpu_power,gpu_power,ane_power"]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return }
        // Otherwise the pipe never reports the end after powermetrics quits.
        try? pipe.fileHandleForWriting.close()
        metricsInput = LineBuffer()
        metrics = (task, pipe)
    }

    private func stopMetrics() {
        metrics?.task.terminate()
        metrics?.task.waitUntilExit()
        metrics = nil
    }

    /// Lines look like `CPU Power: 312 mW`; ANE is the last of the three.
    private func parseMetrics(_ line: String) {
        let words = line.split(separator: " ")
        guard words.count == 4, words[1] == "Power:", words[3] == "mW",
            let milliwatts = Double(words[2])
        else { return }
        watts[String(words[0])] = milliwatts / 1000
        guard words[0] == "ANE" else { return }
        reply("watts \(watts["CPU"] ?? 0) \(watts["GPU"] ?? 0) \(watts["ANE"] ?? 0)")
    }
}

/// Fan override. The unlock sequence follows Stats (MIT, see THIRD_PARTY.md).
private final class FanControl {
    /// Above this the system takes the fans back, unless they already run at full speed.
    private static let hottest = 95.0
    private let smc = SMC()
    private var percent: Int?

    private var fans: Range<Int> { 0..<Int(smc.value("FNum") ?? 0) }

    private func modeKey(_ fan: Int) -> String {
        smc.value("F\(fan)Md") != nil ? "F\(fan)Md" : "F\(fan)md"
    }

    func force(_ percent: Int) -> Bool {
        guard !fans.isEmpty else { return false }
        self.percent = percent
        return fans.allSatisfy { fan in
            guard let low = smc.value("F\(fan)Mn"), let high = smc.value("F\(fan)Mx"), high > low,
                unlock(fan)
            else { return false }
            let speed = Float(low + (high - low) * Double(percent) / 100)
            return smc.write("F\(fan)Tg", withUnsafeBytes(of: speed) { [UInt8]($0) })
        }
    }

    private func unlock(_ fan: Int) -> Bool {
        let mode = modeKey(fan)
        if smc.write(mode, [1]) { return true }
        // M1 to M4 refuse until the test flag is set and the system daemon lets go of the fan.
        guard smc.value("Ftst") != nil else { return false }
        for _ in 0..<60 {
            if smc.write("Ftst", [1]), smc.write(mode, [1]) { return true }
            usleep(100_000)
        }
        return false
    }

    func restore() {
        guard percent != nil else { return }
        percent = nil
        for fan in fans { _ = smc.write(modeKey(fan), [0]) }
        if smc.value("Ftst") == 1 { _ = smc.write("Ftst", [0]) }
    }

    /// Returns true when it had to give the fans back to the system.
    func guardHeat() -> Bool {
        guard let percent else { return false }
        let hottest = SensorKeys.cpu.compactMap(smc.value).filter { $0 >= 10 && $0 <= 130 }.max()
        if percent < 100, hottest ?? .infinity >= FanControl.hottest {
            restore()
            return true
        }
        // Sleep resets the override.
        if fans.contains(where: { smc.value(modeKey($0)) != 1 }) { _ = force(percent) }
        return false
    }
}

// MARK: - Socket

struct LineBuffer {
    private var data = Data()

    /// Complete lines received so far, nil once the other side has closed.
    mutating func read(_ file: Int32) -> [String]? {
        var chunk = [UInt8](repeating: 0, count: 4096)
        let count = Darwin.read(file, &chunk, chunk.count)
        if count < 0, errno == EINTR { return [] }
        guard count > 0 else { return nil }
        data.append(contentsOf: chunk[..<count])
        var lines: [String] = []
        while let end = data.firstIndex(of: 10) {
            lines.append(String(decoding: data[data.startIndex..<end], as: UTF8.self))
            data = Data(data[(end + 1)...])
        }
        return lines
    }
}

enum UnixSocket {
    private static func open(
        _ path: String, _ call: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32
    ) -> Int32? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let fits = withUnsafeMutableBytes(of: &address.sun_path) { target in
            let bytes = Array(path.utf8) + [0]
            guard bytes.count <= target.count else { return false }
            target.copyBytes(from: bytes)
            return true
        }
        let file = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fits, file >= 0 else { return nil }
        let status = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                call(file, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard status == 0 else {
            close(file)
            return nil
        }
        _ = fcntl(file, F_SETFD, FD_CLOEXEC)
        return file
    }

    static func connect(_ path: String) -> Int32? { open(path, Darwin.connect) }

    static func listen(_ path: String) -> Int32? {
        guard let file = open(path, Darwin.bind) else { return nil }
        guard Darwin.listen(file, 1) == 0 else {
            close(file)
            return nil
        }
        return file
    }

    static func peer(_ file: Int32) -> (user: uid_t?, pid: pid_t) {
        var user: uid_t = 0
        var group: gid_t = 0
        let known = getpeereid(file, &user, &group) == 0
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        getsockopt(file, SOL_LOCAL, LOCAL_PEERPID, &pid, &size)
        return (known ? user : nil, pid)
    }

    static func send(_ file: Int32, _ line: String) {
        let bytes = Array((line + "\n").utf8)
        _ = write(file, bytes, bytes.count)
    }
}
