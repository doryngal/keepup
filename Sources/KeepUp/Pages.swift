import AppKit
import ServiceManagement

enum Page: Int, CaseIterable {
    case overview, files, music, trackpad, cpu, gpu, memory, disk, network, battery, sensors,
        bluetooth,
        clock, phone, cabinet, settings

    var key: String { String(describing: self) }
    /// The overview and the settings always stay, there would be no way back otherwise.
    var canHide: Bool { self != .overview && self != .settings }
    var isHidden: Bool { Prefs.hidden.contains(key) }

    var title: String {
        switch self {
        case .overview: return "Обзор"
        case .files: return "Файлы"
        case .music: return "Музыка"
        case .trackpad: return "Тачпад"
        case .cpu: return "Процессор"
        case .gpu: return "Графика"
        case .memory: return "Память"
        case .disk: return "Диск"
        case .network: return "Сеть"
        case .battery: return "Батарея"
        case .sensors: return "Датчики"
        case .bluetooth: return "Bluetooth"
        case .clock: return "Часы"
        case .phone: return "С телефона"
        case .cabinet: return "Комп в кабинете"
        case .settings: return "Настройки"
        }
    }

    var symbol: String {
        switch self {
        case .overview: return "square.grid.2x2.fill"
        case .files: return "tray.full.fill"
        case .music: return "music.note"
        case .trackpad: return "hand.point.up.left.fill"
        case .cpu: return "cpu"
        case .gpu: return "display"
        case .memory: return "memorychip"
        case .disk: return "internaldrive"
        case .network: return "network"
        case .battery: return "battery.75"
        case .sensors: return "thermometer.medium"
        case .bluetooth: return "headphones"
        case .clock: return "clock"
        case .phone: return "iphone"
        case .cabinet: return "desktopcomputer"
        case .settings: return "gearshape.fill"
        }
    }

    func makeView() -> PageView {
        switch self {
        case .overview: fatalError("The overview needs the app state, PanelContentView builds it")
        case .files: return ShelfPage()
        case .music: return MusicPage()
        case .trackpad: return TrackpadPage()
        case .cpu: return CPUPage()
        case .gpu: return GPUPage()
        case .memory: return MemoryPage()
        case .disk: return DiskPage()
        case .network: return NetworkPage()
        case .battery: return BatteryPage()
        case .sensors: return SensorsPage()
        case .bluetooth: return BluetoothPage()
        case .clock: return ClockPage()
        case .phone: return PhonePage()
        case .cabinet: return RemotePCPage()
        case .settings: return SettingsPage()
        }
    }
}

class PageView: NSStackView {
    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .left
        spacing = 10
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Theme.inner).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(_: Monitor) {}

    func add(_ views: NSView...) { views.forEach(addArrangedSubview) }
    func section(_ title: String) {
        if let last = arrangedSubviews.last { setCustomSpacing(16, after: last) }
        addArrangedSubview(label(title, size: 11, weight: .semibold, color: Theme.secondary))
    }
}

final class CPUPage: PageView {
    private let graph = Graph()
    private let cores = CoreBars()
    private let table = Table()
    private let processes = ProcessTable()

    override init() {
        super.init()
        add(graph, cores, table)
        section("Больше всего нагружают")
        add(processes)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func update(_ m: Monitor) {
        let s = m.now
        graph.series = [(m.history["cpu"], Theme.blue)]
        cores.cores = s.cores
        var rows = [
            Row("Программы", Format.percent(s.cpuUser), Theme.blue),
            Row("Система", Format.percent(s.cpuSystem), Theme.red),
            Row(
                "Средняя нагрузка",
                s.load.map { String(format: "%.2f", $0) }.joined(separator: "  ")),
        ]
        if let t = s.cpuTemperature { rows.append(Row("Температура", "\(Int(t.rounded()))°")) }
        let f = m.details.frequency
        if let p = f.p { rows.append(Row("Частота P-ядер", String(format: "%.2f ГГц", p / 1000))) }
        if let e = f.e { rows.append(Row("Частота E-ядер", String(format: "%.2f ГГц", e / 1000))) }
        rows.append(
            Row("Мак включён", Format.minutes(Int(-CPUInfo.booted.timeIntervalSinceNow / 60))))
        table.rows = rows
        processes.update(m.details.processes[.cpu])
    }
}

final class GPUPage: PageView {
    private let graph = Graph()
    private let table = Table()

    override init() {
        super.init()
        add(graph, table)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func update(_ m: Monitor) {
        let s = m.now
        graph.series = [(m.history["gpu"], Theme.purple)]
        var rows = [
            Row("Модель", s.gpuName), Row("Загрузка", s.gpu.map(Format.percent) ?? "нет данных"),
            Row("Отрисовка", Format.percent(s.gpuRender)),
            Row("Геометрия", Format.percent(s.gpuTiler)),
            Row("Занято памяти", Format.bytes(s.gpuMemory)),
        ]
        if let t = s.gpuTemperature { rows.append(Row("Температура", "\(Int(t.rounded()))°")) }
        rows.append(Row("Мощность", String(format: "%.2f Вт", s.power.gpu)))
        table.rows = rows
    }
}

final class MemoryPage: PageView {
    private let graph = Graph()
    private let bar = SplitBar()
    private let table = Table()
    private let processes = ProcessTable()

    override init() {
        super.init()
        add(graph, bar, table)
        section("Больше всего занимают")
        add(processes)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func update(_ m: Monitor) {
        let s = m.now
        graph.series = [(m.history["ram"], Theme.green)]
        bar.parts = [
            (s.ramApp / s.ramTotal, Theme.blue), (s.ramWired / s.ramTotal, Theme.orange),
            (s.ramCompressed / s.ramTotal, Theme.purple),
        ]
        let pressure = [2: ("повышенная", Theme.orange), 4: ("критическая", Theme.red)][s.pressure]
        table.rows = [
            Row("Занято", "\(Format.bytes(s.ramUsed)) из \(Format.bytes(s.ramTotal))"),
            Row("Программы", Format.bytes(s.ramApp), Theme.blue),
            Row("Система", Format.bytes(s.ramWired), Theme.orange),
            Row("Сжато", Format.bytes(s.ramCompressed), Theme.purple),
            Row("Кэш", Format.bytes(s.ramCache)),
            Row("Подкачка на диске", Format.bytes(s.swap)),
            Row("Нехватка памяти", pressure?.0 ?? "нет", pressure?.1 ?? Theme.green),
        ]
        processes.update(m.details.processes[.memory])
    }
}

final class DiskPage: PageView {
    private let graph = Graph()
    private let bar = SplitBar()
    private let table = Table()
    private let processes = ProcessTable()

    override init() {
        super.init()
        graph.maximum = nil
        graph.scaleText = { Format.bytes($0) + "/с" }
        add(graph, bar, table)
        section("Читают и пишут сейчас")
        add(processes)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func update(_ m: Monitor) {
        let s = m.now
        graph.series = [
            (m.history["read"], Theme.blue), (m.history["write"], Theme.orange),
        ]
        if let main = s.volumes.first {
            bar.parts = [(1 - main.free / main.total, Theme.teal)]
        }
        var rows = [
            Row("Чтение", Format.bytes(s.diskRead) + "/с", Theme.blue),
            Row("Запись", Format.bytes(s.diskWrite) + "/с", Theme.orange),
        ]
        rows += s.volumes.map {
            Row($0.name, "свободно \(Format.disk($0.free)) из \(Format.disk($0.total))")
        }
        if let h = m.details.diskHealth {
            rows += [
                Row("Ресурс SSD", "\(h.life)%", h.life > 20 ? Theme.green : Theme.red),
                Row("Температура SSD", "\(h.temperature)°"),
                Row("Записано за всё время", Format.disk(h.written)),
                Row("Прочитано за всё время", Format.disk(h.read)),
            ]
        }
        table.rows = rows
        processes.update(m.details.processes[.disk])
    }
}

final class NetworkPage: PageView {
    private let graph = Graph()
    private let table = Table()
    private lazy var publicIP = WideButton("Показать внешний IP") { [weak self] in
        self?.loadPublicIP()
    }
    private let wifiName = WideButton("Показывать имя сети Wi-Fi") { WiFiAccess.shared.request() }
    private let processes = ProcessTable()

    override init() {
        super.init()
        graph.maximum = nil
        graph.scaleText = { Format.bytes($0) + "/с" }
        publicIP.toolTip = "Отправит один запрос на api.ipify.org"
        wifiName.toolTip = "macOS даёт имя сети только с доступом к геолокации"
        add(graph, table, wifiName, publicIP)
        section("Используют сеть сейчас")
        add(processes)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func update(_ m: Monitor) {
        let s = m.now
        wifiName.isHidden = WiFiAccess.shared.granted
        graph.series = [(m.history["in"], Theme.green), (m.history["out"], Theme.blue)]
        var rows = [
            Row("Загрузка", Format.bytes(s.netIn) + "/с", Theme.green),
            Row("Отдача", Format.bytes(s.netOut) + "/с", Theme.blue),
            Row(
                "С запуска KeepUp", "↓ \(Format.bytes(s.totalIn))  ↑ \(Format.bytes(s.totalOut))"),
        ]
        if let latency = m.details.connection.latency { rows.append(Row("Пинг", latency)) }
        rows += m.details.connection.rows.map { Row($0.0, $0.1) }
        table.rows = rows
        processes.update(m.details.processes[.network])
    }

    private func loadPublicIP() {
        publicIP.title = "Узнаю…"
        URLSession.shared.dataTask(with: URL(string: "https://api.ipify.org")!) {
            [weak self] data, _, _ in
            let ip = data.map { String(decoding: $0, as: UTF8.self) }
            DispatchQueue.main.async {
                self?.publicIP.title =
                    ip.map { "Внешний IP: \($0)" } ?? "Не получилось, нажми ещё раз"
            }
        }.resume()
    }
}

final class BatteryPage: PageView {
    private let bar = SplitBar()
    private let table = Table()
    private let processes = ProcessTable()

    override init() {
        super.init()
        add(bar, table)
        section("Больше всего тратят энергию")
        add(processes)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func update(_ m: Monitor) {
        processes.update(m.details.processes[.battery])
        guard let b = m.now.battery else {
            table.rows = [Row("Батарея", "не найдена")]
            return
        }
        let color = b.level <= 20 && !b.onAC ? Theme.red : Theme.green
        bar.parts = [(Double(b.level) / 100, color)]
        let state = b.charging ? "заряжается" : b.onAC ? "от сети" : "от батареи"
        var rows = [Row("Заряд", "\(b.level)%, \(state)", color)]
        if let left = b.minutesLeft {
            rows.append(Row(b.onAC ? "До полного заряда" : "Хватит на", Format.minutes(left)))
        }
        rows += [
            Row("Здоровье", "\(b.health)%"), Row("Циклы", "\(b.cycles)"),
            Row("Ёмкость", "\(b.capacity) из \(b.designCapacity) мА·ч"),
            Row("Температура", String(format: "%.1f°", b.temperature)),
            Row("Напряжение", String(format: "%.2f В", b.voltage)),
            Row(
                b.amperage < 0 ? "Расход" : "Заряд батареи",
                String(format: "%.1f Вт", abs(Double(b.amperage)) / 1000 * b.voltage)),
        ]
        if let watts = b.adapterWatts { rows.append(Row("Зарядка", "\(watts) Вт")) }
        table.rows = rows
    }
}

final class SensorsPage: PageView {
    private let graph = Graph()
    private let table = Table()
    private let power = Table()
    private let fanTitle = label(
        "Скорость вентилятора", size: 11, weight: .semibold, color: Theme.secondary)
    private let fan = Chips(
        [("auto", "Авто"), ("30", "30%"), ("60", "60%"), ("100", "Макс.")], columns: 4,
        isOn: { Admin.shared.fan == $0 }, toggle: Admin.shared.setFan)
    private let powerAccess = WideButton("Показать мощность процессора") { Admin.shared.request() }

    override init() {
        super.init()
        graph.maximum = 110
        graph.scaleText = { "\(Int($0))°" }
        add(graph, table, fanTitle, fan)
        section("Мощность")
        add(power, powerAccess)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func update(_ m: Monitor) {
        let s = m.now
        graph.series = [(m.history["temp"], Theme.orange)]
        func degrees(_ name: String, _ value: Double?) -> [Row] {
            value.map { [Row(name, String(format: "%.0f°", $0), Theme.heat($0))] } ?? []
        }
        table.rows =
            degrees("Процессор", s.cpuTemperature)
            + degrees("Самое горячее ядро", s.cpuTemperatures.max())
            + degrees("Графика", s.gpuTemperature)
            + s.otherTemperatures.flatMap { degrees($0.name, $0.value) }
            + s.fans.enumerated().map { i, fan in
                Row(
                    s.fans.count > 1 ? "Вентилятор \(i + 1)" : "Вентилятор",
                    fan.rpm < 1 ? "стоит" : "\(Int(fan.rpm)) из \(Int(fan.max)) об/мин")
            }
        fanTitle.isHidden = s.fans.isEmpty
        fan.isHidden = s.fans.isEmpty
        fan.refresh()
        let measured = Admin.shared.watts ?? (s.power.cpu, s.power.gpu, s.power.ane)
        powerAccess.isHidden = measured.cpu > 0 || Admin.shared.access != .off
        var watts = [
            ("Процессор", measured.cpu), ("Графика", measured.gpu), ("Нейромодуль", measured.ane),
            ("Память", s.power.ram),
        ]
        if let system = s.power.system { watts.insert(("Весь мак", system), at: 0) }
        // Recent macOS versions report zero for the parts they no longer measure.
        power.rows = watts.filter { $0.1 > 0 }.map { Row($0.0, String(format: "%.2f Вт", $0.1)) }
    }
}

final class BluetoothPage: PageView {
    private let table = Table()

    override init() {
        super.init()
        add(table)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func update(_ m: Monitor) {
        guard let devices = m.details.bluetooth else {
            table.rows = [Row("Ищу устройства…", "")]
            return
        }
        table.rows =
            (devices.isEmpty
                ? [Row("Нет подключённых устройств", "")]
                : devices.map { Row($0.name, $0.battery, Theme.green) })
            + m.details.bluetoothPaired.map { Row($0, "не подключено") }
    }
}

final class ClockPage: PageView {
    private static let cities: [(key: String, title: String)] = [
        ("Asia/Almaty", "Алматы"), ("Europe/Moscow", "Москва"), ("Europe/Istanbul", "Стамбул"),
        ("Europe/London", "Лондон"), ("Europe/Berlin", "Берлин"), ("Asia/Dubai", "Дубай"),
        ("America/New_York", "Нью-Йорк"), ("America/Los_Angeles", "Лос-Анджелес"),
        ("Asia/Seoul", "Сеул"), ("Asia/Tokyo", "Токио"), ("Asia/Shanghai", "Пекин"),
        ("Asia/Kolkata", "Дели"),
    ]
    private let time = label("", size: 34, weight: .semibold)
    private let date = label("", size: 13, color: Theme.secondary)
    private let table = Table()
    private let calendar = MonthView()

    override init() {
        super.init()
        spacing = 6
        time.font = .monospacedDigitSystemFont(ofSize: 34, weight: .semibold)
        add(time, date)
        section("Календарь")
        add(calendar)
        section("Время в городах")
        add(table)
        add(
            Chips(ClockPage.cities, columns: 3, isOn: { Prefs.cities.contains($0) }) {
                [weak self] key in
                Prefs.toggleCity(key)
                self?.refresh()
            })
    }
    required init?(coder: NSCoder) { fatalError() }

    override func update(_: Monitor) { refresh() }

    private func text(_ format: String, _ zone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.timeZone = zone
        f.dateFormat = format
        return f.string(from: Date())
    }

    private func refresh() {
        time.stringValue = text("HH:mm")
        let day = text("EEEE, d MMMM yyyy")
        date.stringValue = day.prefix(1).uppercased() + day.dropFirst()
        table.rows = ClockPage.cities.filter { Prefs.cities.contains($0.key) }.compactMap { city in
            TimeZone(identifier: city.key).map { zone in
                let hours = Double(zone.secondsFromGMT() - TimeZone.current.secondsFromGMT()) / 3600
                let shift = hours == 0 ? "" : String(format: "  %+g ч", hours)
                return Row(city.title, text("HH:mm", zone) + shift)
            }
        }
        calendar.needsDisplay = true
    }
}

final class MonthView: Canvas {
    init() { super.init(height: 22 * 7) }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_: NSRect) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        let today = Date()
        let parts = calendar.dateComponents([.year, .month], from: today)
        guard let first = calendar.date(from: parts),
            let days = calendar.range(of: .day, in: .month, for: today)
        else { return }
        let offset = (calendar.component(.weekday, from: first) + 5) % 7
        let current = calendar.component(.day, from: today)
        let width = bounds.width / 7
        for (i, name) in ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"].enumerated() {
            Kit.text(
                name, NSRect(x: CGFloat(i) * width, y: 3, width: width, height: 16), 10, .medium,
                Theme.secondary, .center)
        }
        for day in days {
            let cell = day - 1 + offset
            let rect = NSRect(
                x: CGFloat(cell % 7) * width, y: CGFloat(cell / 7 + 1) * 22, width: width,
                height: 22)
            if day == current {
                Theme.blue.setFill()
                NSBezierPath(
                    roundedRect: NSRect(x: rect.midX - 13, y: rect.minY + 1, width: 26, height: 20),
                    xRadius: 8, yRadius: 8
                ).fill()
            }
            let color: NSColor =
                day == current
                ? .white : cell % 7 >= 5 ? Theme.orange : .white.withAlphaComponent(0.85)
            Kit.text("\(day)", rect.offsetBy(dx: 0, dy: 3), 12, .medium, color, .center)
        }
    }
}

final class PhonePage: PageView {
    private let image = NSImageView()
    private let address = label("", size: 12, color: Theme.secondary)
    private let note = label(
        "Открой страницу камерой телефона. Нужна та же сеть Wi-Fi. "
            + "Ссылку не публикуй: по ней видны показатели мака. Если выключить, она перестанет работать.",
        size: 11, color: Theme.secondary)
    private lazy var toggle = Chips(
        [("remote", "Показывать мак на телефоне")], columns: 1,
        isOn: { _ in Prefs.remoteKey != nil }
    ) { [weak self] _ in
        RemoteServer.shared.setEnabled(Prefs.remoteKey == nil)
        self?.refresh()
    }
    private lazy var copy = WideButton("Скопировать ссылку") {
        guard let link = RemoteServer.shared.link else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
    }
    private var shown: String?

    override init() {
        super.init()
        image.translatesAutoresizingMaskIntoConstraints = false
        image.wantsLayer = true
        image.layer?.backgroundColor = .white
        image.layer?.cornerRadius = 12
        image.widthAnchor.constraint(equalToConstant: 180).isActive = true
        image.heightAnchor.constraint(equalToConstant: 180).isActive = true
        note.lineBreakMode = .byWordWrapping
        note.maximumNumberOfLines = 0
        note.preferredMaxLayoutWidth = Theme.inner
        add(toggle, image, address, copy, note)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func update(_: Monitor) { refresh() }

    private func refresh() {
        let server = RemoteServer.shared
        let link = server.problem == nil ? server.link : nil
        if link != shown { image.image = link.flatMap { qrImage($0, side: 160) } }
        shown = link
        image.isHidden = link == nil
        copy.isHidden = link == nil
        address.stringValue =
            link ?? server.problem ?? (Prefs.remoteKey == nil ? "Выключено" : "Нет сети Wi-Fi")
    }
}

final class RemotePCPage: PageView {
    private let status = label("Подключаюсь…", size: 13, color: Theme.secondary)
    private let table = Table()
    private let hostField: NSTextField = {
        let f = NSTextField()
        f.placeholderString = "render-pc или user@host"
        f.font = .systemFont(ofSize: 13)
        f.textColor = .white
        f.drawsBackground = true
        f.backgroundColor = Theme.faint
        f.isBordered = false
        f.focusRingType = .none
        f.wantsLayer = true
        f.layer?.cornerRadius = 9
        f.translatesAutoresizingMaskIntoConstraints = false
        f.widthAnchor.constraint(equalToConstant: Theme.inner).isActive = true
        f.heightAnchor.constraint(equalToConstant: 30).isActive = true
        return f
    }()
    private lazy var save = WideButton("Сохранить адрес") { [weak self] in
        guard let field = self?.hostField else { return }
        Prefs.remotePCHost = field.stringValue
        RemotePC.shared.stop()
        RemotePC.shared.start()
    }

    override init() {
        super.init()
        hostField.stringValue = Prefs.remotePCHost
        add(status, table)
        section("Подключение")
        add(
            hostField, save,
            label(
                "Комп должен быть включён и в той же сети Tailscale, с установленным OpenSSH.",
                size: 11, color: Theme.secondary))
        RemotePC.shared.onUpdate = { [weak self] in self?.refresh() }
        RemotePC.shared.start()
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { RemotePC.shared.stop() }

    override func update(_: Monitor) {}

    private func refresh() {
        guard let s = RemotePC.shared.last else { return }
        if let error = s.error {
            status.stringValue = error
            status.textColor = Theme.orange
            table.rows = []
            return
        }
        status.stringValue = "Ответил за \(s.pingMS) мс"
        status.textColor = Theme.secondary
        var rows = [
            Row("Процессор", Format.percent(Double(s.cpu) / 100), Theme.blue),
            Row("Ядер", "\(s.cores)"),
            Row(
                "Память", "\(s.ramTotalMB - s.ramFreeMB) из \(s.ramTotalMB) МБ",
                s.ramFreeMB < s.ramTotalMB / 10 ? Theme.red : Theme.green),
            Row(
                "Диск C:", "свободно \(Int(s.diskFreeGB)) из \(Int(s.diskTotalGB)) ГБ",
                Theme.teal),
        ]
        if let minutes = s.bootedMinutesAgo { rows.append(Row("Включён", Format.minutes(minutes))) }
        table.rows = rows
    }
}

final class SettingsPage: PageView {
    private let admin = WideButton("") { Admin.shared.request() }
    private let wifi = WideButton("") { WiFiAccess.shared.request() }
    private let loginNote = label("", size: 11, color: Theme.orange)

    private let groups: [(title: String, view: PageView)] = [
        ("Панель", PageView()), ("Строка меню", PageView()), ("Ещё", PageView()),
    ]
    private var current = "Панель"

    override init() {
        super.init()
        add(
            Chips(
                groups.map { ($0.title, $0.title) }, columns: 3,
                isOn: { [weak self] in $0 == self?.current }
            ) { [weak self] title in
                self?.current = title
                self?.showGroup()
            })
        for group in groups {
            group.view.spacing = 8
            add(group.view)
        }
        fillPanel(groups[0].view)
        fillMenuBar(groups[1].view)
        fillOther(groups[2].view)
        showGroup()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func showGroup() {
        for group in groups { group.view.isHidden = group.title != current }
    }

    private func fillPanel(_ page: PageView) {
        page.section("Что показывать")
        page.add(
            Chips(
                Page.allCases.filter(\.canHide).map { ($0.key, $0.title) }
                    + [("clipboard", "Буфер обмена")], columns: 3,
                isOn: { !Prefs.hidden.contains($0) }, toggle: Prefs.toggleHidden),
            label(
                "Быстрее: правый клик по вкладке сверху.", size: 11, color: Theme.secondary))
        page.section("Рабочий стол")
        page.add(
            Chips(
                [("widget", "Виджет на рабочем столе")], columns: 1, isOn: { _ in Prefs.widget }
            ) { _ in Prefs.widget.toggle() })
        guard LimitsTouchBar.isAvailable else { return }
        page.section("Touch Bar")
        page.add(
            Chips(
                [("touchBar", "Лимиты Claude")], columns: 1,
                isOn: { _ in Prefs.touchBar }
            ) { _ in Prefs.touchBar.toggle() })
    }

    private func fillMenuBar(_ page: PageView) {
        page.section("Показывать в строке меню")
        page.add(
            Chips(
                MenuItem.allCases.map { ($0.rawValue, $0.title) }, columns: 3,
                isOn: { Prefs.menu.contains($0) }, toggle: Prefs.toggleMenu),
            Chips(
                [("graphs", "Графики рядом с процентами")], columns: 1, isOn: { _ in Prefs.graphs }
            ) { _ in Prefs.graphs.toggle() })
    }

    private func fillOther(_ page: PageView) {
        page.section("Предупреждать")
        page.add(
            Chips(
                Alert.allCases.map { ($0.rawValue, $0.title) }, columns: 2,
                isOn: { Prefs.alerts.contains($0) }, toggle: Prefs.toggleAlert))
        page.section("Разрешения")
        admin.toolTip = "Вентилятор, сон с закрытой крышкой, мощность процессора"
        wifi.toolTip = "macOS даёт имя сети только с доступом к геолокации"
        page.add(admin, wifi)
        page.section("Программа")
        page.add(
            Chips(
                [("login", "Запускать при входе в систему")], columns: 1,
                isOn: { _ in SMAppService.mainApp.status == .enabled }
            ) { [weak self] _ in self?.toggleLogin() })
        loginNote.isHidden = true
        page.add(loginNote, WideButton("Закрыть KeepUp", color: Theme.red) { NSApp.terminate(nil) })
    }

    override func update(_: Monitor) {
        let access: [Admin.Access: String] = [
            .off: "Доступ администратора: разрешить", .asking: "Жду пароль…",
            .on: "Доступ администратора есть ✓",
        ]
        admin.title = access[Admin.shared.access] ?? ""
        wifi.title = WiFiAccess.shared.granted ? "Имя Wi-Fi доступно ✓" : "Имя Wi-Fi: разрешить"
    }

    private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
            loginNote.isHidden = true
        } catch {
            loginNote.stringValue = "Не вышло: \(error.localizedDescription)"
            loginNote.isHidden = false
        }
    }
}
