import Foundation

enum MenuItem: String, CaseIterable {
    case cpu, gpu, memory, disk, temperature, fan, power, network, battery

    var title: String {
        switch self {
        case .cpu: return "Процессор"
        case .gpu: return "Графика"
        case .memory: return "Память"
        case .disk: return "Диск"
        case .temperature: return "Температура"
        case .fan: return "Вентилятор"
        case .power: return "Мощность"
        case .network: return "Сеть"
        case .battery: return "Батарея"
        }
    }
}

enum Alert: String, CaseIterable {
    case cpu, memory, disk, heat, battery

    var title: String {
        switch self {
        case .cpu: return "Процессор > 90%"
        case .memory: return "Мало памяти"
        case .disk: return "Диск < 10 ГБ"
        case .heat: return "Нагрев > 95°"
        case .battery: return "Батарея ≤ 20%"
        }
    }
}

enum Prefs {
    private static let store = UserDefaults.standard

    private static func saved(_ key: String, _ fallback: [String]) -> Set<String> {
        Set(store.stringArray(forKey: key) ?? fallback)
    }
    private static func toggled(_ item: String, in set: Set<String>) -> [String] {
        Array(set.symmetricDifference([item])).sorted()
    }

    static var menu: Set<String> { saved("menu", ["cpu", "memory", "temperature", "network"]) }
    static func toggleMenu(_ key: String) { store.set(toggled(key, in: menu), forKey: "menu") }

    static var alerts: Set<String> { saved("alerts", ["memory", "disk", "heat", "battery"]) }
    static func toggleAlert(_ key: String) { store.set(toggled(key, in: alerts), forKey: "alerts") }

    static var cities: Set<String> { saved("cities", ["Europe/London", "America/New_York"]) }
    static func toggleCity(_ key: String) { store.set(toggled(key, in: cities), forKey: "cities") }

    /// Pages removed from the panel, by `Page.key`, and `clipboard`.
    static var hidden: Set<String> { saved("hidden", []) }
    static func toggleHidden(_ key: String) {
        store.set(toggled(key, in: hidden), forKey: "hidden")
    }

    /// Bookmarks of the files on the shelf.
    static var shelf: [Data] {
        get { store.array(forKey: "shelf") as? [Data] ?? [] }
        set { store.set(newValue, forKey: "shelf") }
    }

    static var touchBar: Bool {
        get { store.bool(forKey: "touchBar") }
        set { store.set(newValue, forKey: "touchBar") }
    }

    static var widget: Bool {
        get { store.bool(forKey: "widget") }
        set { store.set(newValue, forKey: "widget") }
    }

    /// Key in the link to the phone page, nil while the page is off.
    static var remoteKey: String? {
        get { store.string(forKey: "remoteKey") }
        set { store.set(newValue, forKey: "remoteKey") }
    }

    static var trackpad: Bool {
        get { store.bool(forKey: "trackpad") }
        set { store.set(newValue, forKey: "trackpad") }
    }

    /// Taps with three and four fingers are off: a hesitant swipe between spaces looks the same.
    private static let defaultGestures = [
        "left": "brightness", "right": "volume", "top": "tracks",
        "topLeft": "missionControl", "topRight": "mute",
        "bottomLeft": "showDesktop", "bottomRight": "screenshot",
    ]
    private static var gestures: [String: String] {
        store.dictionary(forKey: "gestures") as? [String: String] ?? [:]
    }
    /// Raw value of `SlideControl` for an `Edge`, of `TapAction` for a `Tap`, nil when off.
    static func gesture(_ key: String) -> String? {
        let value = gestures[key] ?? defaultGestures[key]
        return value == "" ? nil : value
    }
    static func setGesture(_ key: String, _ value: String) {
        store.set(gestures.merging([key: value]) { $1 }, forKey: "gestures")
    }

    static var graphs: Bool {
        get { store.bool(forKey: "graphs") }
        set { store.set(newValue, forKey: "graphs") }
    }

    /// SSH address for the "Комп в кабинете" page, e.g. "render-pc" (an alias from
    /// `~/.ssh/config`) or "user@host". Empty means the page is unconfigured.
    static var remotePCHost: String {
        get { store.string(forKey: "remotePCHost") ?? "" }
        set { store.set(newValue, forKey: "remotePCHost") }
    }
}
