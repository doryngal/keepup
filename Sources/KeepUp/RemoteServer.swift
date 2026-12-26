import AppKit
import CoreImage.CIFilterBuiltins
import Network

/// Read-only page with the metrics for a phone on the same Wi-Fi. Off until the user turns it on;
/// the link carries a random key and turning the page off makes old links useless.
/// Main thread only.
final class RemoteServer {
    static let shared = RemoteServer()
    private static let port: NWEndpoint.Port = 8787
    var monitor: Monitor?
    private(set) var problem: String?
    private var listener: NWListener?
    private var open = 0

    var link: String? {
        guard let key = Prefs.remoteKey, let address = lanAddress() else { return nil }
        return "http://\(address):\(RemoteServer.port)/\(key)/"
    }

    func setEnabled(_ on: Bool) {
        Prefs.remoteKey = on ? (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined() : nil
        start()
    }

    /// Follows the saved setting.
    func start() {
        listener?.cancel()
        listener = nil
        problem = nil
        guard Prefs.remoteKey != nil else { return }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters, on: RemoteServer.port) else {
            problem = "Порт \(RemoteServer.port) занят"
            return
        }
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state { self?.problem = error.localizedDescription }
        }
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        listener.start(queue: .main)
        self.listener = listener
    }

    private func accept(_ connection: NWConnection) {
        guard open < 20 else { return connection.cancel() }
        open += 1
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed: connection.cancel()
            case .cancelled:
                self?.open -= 1
                connection.stateUpdateHandler = nil
            default: break
            }
        }
        connection.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { connection.cancel() }
        receive(connection, Data())
    }

    private func receive(_ connection: NWConnection, _ data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) {
            [weak self] chunk, _, done, error in
            let data = data + (chunk ?? Data())
            if data.range(of: Data("\r\n\r\n".utf8)) != nil {
                self?.answer(connection, String(decoding: data, as: UTF8.self))
            } else if done || error != nil || data.count > 8192 {
                connection.cancel()
            } else {
                self?.receive(connection, data)
            }
        }
    }

    private func answer(_ connection: NWConnection, _ request: String) {
        let words = request.prefix { $0 != "\r\n" }.split(separator: " ")
        var status = "404 Not Found"
        var type = "text/plain"
        var body = Data()
        if let key = Prefs.remoteKey, words.count == 3, words[0] == "GET" {
            if words[1] == "/\(key)/" {
                (status, type, body) = ("200 OK", "text/html", Data(remotePage.utf8))
            } else if words[1] == "/\(key)/data", let monitor {
                (status, type, body) = ("200 OK", "application/json", json(monitor))
            }
        }
        let head = """
            HTTP/1.1 \(status)\r
            Content-Type: \(type); charset=utf-8\r
            Content-Length: \(body.count)\r
            Cache-Control: no-store\r
            Referrer-Policy: no-referrer\r
            X-Content-Type-Options: nosniff\r
            Connection: close\r
            \r

            """
        connection.send(
            content: Data(head.utf8) + body, contentContext: .finalMessage, isComplete: true,
            completion: .contentProcessed { _ in connection.cancel() })
    }

    private func json(_ m: Monitor) -> Data {
        let s = m.now
        func tile(_ name: String, _ value: String, _ note: String, _ share: Double) -> [String: Any] {
            ["name": name, "value": value, "note": note, "share": max(0, min(1, share))]
        }
        var tiles = [
            tile("Процессор", Format.percent(s.cpu), "", s.cpu),
            tile("Память", Format.percent(s.ram), Format.bytes(s.ramUsed), s.ram),
        ]
        if let gpu = s.gpu { tiles.append(tile("Графика", Format.percent(gpu), "", gpu)) }
        if let t = s.cpuTemperature {
            let fan = s.fans.first.map { $0.rpm < 1 ? "вент. стоит" : "\(Int($0.rpm)) об/мин" } ?? ""
            tiles.append(tile("Нагрев", "\(Int(t.rounded()))°", fan, t / 110))
        }
        if let disk = s.volumes.first {
            tiles.append(tile("Диск", Format.disk(disk.free), "свободно", 1 - disk.free / disk.total))
        }
        if let b = s.battery {
            let note = b.minutesLeft.map(Format.minutes) ?? (b.onAC ? "от сети" : "от батареи")
            tiles.append(tile("Батарея", "\(b.level)%", note, Double(b.level) / 100))
        }
        tiles.append(tile("Загрузка", Format.bytes(s.netIn) + "/с", "", 0))
        tiles.append(tile("Отдача", Format.bytes(s.netOut) + "/с", "", 0))
        return (try? JSONSerialization.data(withJSONObject: tiles)) ?? Data()
    }
}

/// First address of a physical interface; a VPN address would be useless for the phone.
func lanAddress() -> String? {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0 else { return nil }
    defer { freeifaddrs(head) }
    return sequence(first: head, next: { $0?.pointee.ifa_next }).lazy.compactMap { $0 }
        .compactMap { item -> String? in
            guard String(cString: item.pointee.ifa_name).hasPrefix("en"),
                let address = item.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET)
            else { return nil }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(
                address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0,
                NI_NUMERICHOST)
            let ip = String(cString: text)
            return ip.hasPrefix("169.254.") ? nil : ip
        }.first
}

func qrImage(_ text: String, side: CGFloat) -> NSImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    guard let code = filter.outputImage else { return nil }
    let scale = (side * 2 / code.extent.width).rounded(.down)
    let image = NSImage(size: NSSize(width: side, height: side))
    image.addRepresentation(
        NSCIImageRep(ciImage: code.transformed(by: CGAffineTransform(scaleX: scale, y: scale))))
    image.representations.first?.size = image.size
    return image
}

private let remotePage = """
    <!doctype html><html lang="ru"><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <title>KeepUp</title><style>
    body{margin:0;padding:20px 16px;background:#1c1c1e;color:#fff;font:16px -apple-system,sans-serif}
    h1{font-size:20px;margin:0 0 4px}#state{color:#a5a5aa;font-size:14px;margin:0 0 16px}
    main{display:grid;grid-template-columns:1fr 1fr;gap:10px;max-width:560px}
    section{background:#2c2c2e;border-radius:14px;padding:12px}
    b{display:block;font-size:24px;margin:4px 0;font-variant-numeric:tabular-nums}
    small{color:#a5a5aa;font-size:13px}
    i{display:block;height:5px;border-radius:3px;background:#3a3a3c;margin-top:8px;overflow:hidden}
    i u{display:block;height:100%;background:#408fff}
    </style></head><body><h1>KeepUp</h1><p id="state">Подключаюсь…</p><main></main><script>
    const main=document.querySelector('main'),state=document.getElementById('state');
    function el(tag,text){const e=document.createElement(tag);e.textContent=text||'';return e}
    async function load(){
      try{
        const r=await fetch('data');if(!r.ok)throw 0;
        main.replaceChildren(...(await r.json()).map(t=>{
          const s=el('section'),bar=el('i'),fill=el('u');
          s.append(el('small',t.name),el('b',t.value),el('small',t.note));
          if(t.share){fill.style.width=t.share*100+'%';bar.append(fill);s.append(bar)}
          return s}));
        state.textContent='Обновлено в '+new Date().toLocaleTimeString('ru');
      }catch(e){state.textContent='Мак не отвечает. Он спит, KeepUp закрыт или другая сеть Wi-Fi.'}
      setTimeout(load,2000)}
    load()</script></body></html>
    """
