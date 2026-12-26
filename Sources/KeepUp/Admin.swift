import Combine
import Foundation

/// Asks for the administrator password once per launch and talks to the root `Helper`.
/// Main thread only.
final class Admin: ObservableObject {
    enum Access { case off, asking, on }

    static let shared = Admin()

    @Published private(set) var access = Access.off
    @Published private(set) var lid = false
    /// `auto` or the forced speed in percent.
    @Published private(set) var fan = "auto"
    @Published private(set) var watts: (cpu: Double, gpu: Double, ane: Double)?
    var notify: (String) -> Void = { _ in }

    /// Power readings cost CPU time, so they run only while someone looks at them.
    var wantsPower = false {
        didSet {
            guard wantsPower != oldValue else { return }
            send("power \(wantsPower ? 1 : 0)")
            if !wantsPower { watts = nil }
        }
    }

    private var socket: Int32?
    private var waiting: [(Bool) -> Void] = []

    func request(_ done: @escaping (Bool) -> Void = { _ in }) {
        if access == .on { return done(true) }
        waiting.append(done)
        guard access == .off else { return }
        access = .asking

        let path = NSTemporaryDirectory() + "keepup-\(UUID().uuidString.prefix(8)).sock"
        guard let listener = UnixSocket.listen(path), let program = Bundle.main.executablePath else {
            return finish(nil)
        }
        let prompt =
            "KeepUp просит доступ, чтобы управлять вентилятором, не засыпать с закрытой крышкой "
            + "и показывать мощность процессора. Доступ действует, пока открыт KeepUp."
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = [
            "-e", "on run argv",
            "-e", "set c to quoted form of item 1 of argv & \" --helper \" & quoted form of item 2 "
                + "of argv & \" \" & item 3 of argv & \" </dev/null >/dev/null 2>&1 &\"",
            "-e", "do shell script c with prompt (item 4 of argv) with administrator privileges",
            "-e", "end run",
            program, path, "\(ProcessInfo.processInfo.processIdentifier)", prompt,
        ]
        DispatchQueue.global().async { [self] in
            var accepted: Int32?
            if (try? task.run()) != nil {
                task.waitUntilExit()
                var file = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
                if task.terminationStatus == 0, poll(&file, 1, 10_000) > 0 {
                    let peer = accept(listener, nil, nil)
                    if peer >= 0, UnixSocket.peer(peer).user == 0 {
                        _ = fcntl(peer, F_SETFD, FD_CLOEXEC)
                        accepted = peer
                    } else if peer >= 0 {
                        close(peer)
                    }
                }
            }
            close(listener)
            unlink(path)
            DispatchQueue.main.async { [self] in finish(accepted) }
        }
    }

    private func finish(_ socket: Int32?) {
        self.socket = socket
        access = socket == nil ? .off : .on
        if let socket {
            Thread.detachNewThread { [self] in listen(socket) }
            if wantsPower { send("power 1") }
        }
        let callbacks = waiting
        waiting = []
        callbacks.forEach { $0(socket != nil) }
    }

    private func listen(_ socket: Int32) {
        var input = LineBuffer()
        while let lines = input.read(socket) {
            DispatchQueue.main.async { [self] in lines.forEach(receive) }
        }
        DispatchQueue.main.async { [self] in
            close(socket)
            self.socket = nil
            access = .off
            lid = false
            fan = "auto"
            watts = nil
        }
    }

    private func receive(_ line: String) {
        let words = line.split(separator: " ").map(String.init)
        switch words.first {
        case "lid": lid = words.last == "1"
        case "fan":
            switch words.last {
            case "failed":
                fan = "auto"
                notify("Этот мак не дал управлять вентилятором")
            case "hot":
                fan = "auto"
                notify("Процессор горячий, вентилятор снова управляется системой")
            default: fan = words.last ?? "auto"
            }
        case "watts" where words.count == 4 && wantsPower:
            let values = words.dropFirst().compactMap(Double.init)
            if values.count == 3 { watts = (values[0], values[1], values[2]) }
        default: break
        }
    }

    private func send(_ line: String) {
        if let socket { UnixSocket.send(socket, line) }
    }

    func setLid(_ awake: Bool) { send("lid \(awake ? 1 : 0)") }

    func setFan(_ value: String) {
        if value == "auto" { return send("fan auto") }
        request { [self] granted in if granted { send("fan \(value)") } }
    }
}
