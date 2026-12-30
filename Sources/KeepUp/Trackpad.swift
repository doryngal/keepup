import AppKit
import CPrivate
import Combine

/// What a slide along an edge changes.
enum SlideControl: String, CaseIterable {
    case brightness, volume, keyboard, tracks

    var title: String {
        switch self {
        case .brightness: return "Яркость экрана"
        case .volume: return "Громкость"
        case .keyboard: return "Подсветка клавиш"
        case .tracks: return "Переключение песен"
        }
    }

    var symbol: String {
        switch self {
        case .brightness: return "sun.max.fill"
        case .volume: return "speaker.wave.2.fill"
        case .keyboard: return "light.max"
        case .tracks: return "forward.fill"
        }
    }

    /// Nil when the control has no level or the current device has no such setting.
    var level: Float? {
        switch self {
        case .brightness: return ScreenLight.value
        case .volume: return Sound.output.volume.map { Sound.output.isMuted ? 0 : $0 }
        case .keyboard: return KeyboardLight.value
        case .tracks: return nil
        }
    }

    /// Share of the scale covered by a slide along the whole edge. Volume is finer, so that one
    /// slide never goes from quiet to the maximum.
    var gain: Float { self == .volume ? 0.45 : 1.18 }

    func set(_ value: Float) {
        switch self {
        case .brightness: ScreenLight.set(value)
        case .volume:
            if value > 0, Sound.output.isMuted { _ = Sound.output.setMuted(false) }
            Sound.output.setVolume(value)
        case .keyboard: KeyboardLight.set(value)
        case .tracks: break
        }
    }
}

/// What a tap does.
enum TapAction: String, CaseIterable {
    case playPause, next, previous, mute, microphone, missionControl, showDesktop, screenshot,
        lock, displayOff, darkMode, keepAwake, panel

    var title: String {
        switch self {
        case .playPause: return "Пауза / играть"
        case .next: return "Следующая песня"
        case .previous: return "Предыдущая песня"
        case .mute: return "Звук вкл / выкл"
        case .microphone: return "Микрофон вкл / выкл"
        case .missionControl: return "Все окна"
        case .showDesktop: return "Рабочий стол"
        case .screenshot: return "Снимок экрана"
        case .lock: return "Заблокировать мак"
        case .displayOff: return "Погасить экран"
        case .darkMode: return "Тёмная тема"
        case .keepAwake: return "Режим без сна"
        case .panel: return "Открыть KeepUp"
        }
    }
}

/// Gestures the system does not have: slides along the edges and taps. Reads the fingers through
/// MultitouchSupport, which needs no permission. Main thread only, except `receive`.
final class Trackpad {
    static let shared = Trackpad()

    var toggleAwake: () -> Bool = { false }
    var openPanel: () -> Void = {}
    /// Gets the fingers about 30 times a second while someone looks at the page.
    weak var viewer: TrackpadMap? {
        didSet { lock.withLock { isViewed = viewer != nil } }
    }

    private static let createList = privateSymbol(
        "MultitouchSupport", "MTDeviceCreateList",
        as: (@convention(c) () -> Unmanaged<CFArray>?).self)
    private static let register = privateSymbol(
        "MultitouchSupport", "MTRegisterContactFrameCallback",
        as: (@convention(c) (UnsafeMutableRawPointer, MTFrameCallback) -> Void).self)
    private static let unregister = privateSymbol(
        "MultitouchSupport", "MTUnregisterContactFrameCallback",
        as: (@convention(c) (UnsafeMutableRawPointer, MTFrameCallback) -> Void).self)
    private static let startDevice = privateSymbol(
        "MultitouchSupport", "MTDeviceStart",
        as: (@convention(c) (UnsafeMutableRawPointer, Int32) -> Int32).self)
    private static let stopDevice = privateSymbol(
        "MultitouchSupport", "MTDeviceStop",
        as: (@convention(c) (UnsafeMutableRawPointer) -> Int32).self)
    private static let surface = privateSymbol(
        "MultitouchSupport", "MTDeviceGetSensorSurfaceDimensions",
        as: (@convention(c) (
            UnsafeMutableRawPointer, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>
        ) -> Int32).self)

    private static let callback: MTFrameCallback = { device, touches, count, time, _ in
        guard let device else { return 0 }
        let fingers = (0..<Int(count)).compactMap { i -> Finger? in
            guard let touch = touches?[i], touch.state == 3 || touch.state == 4 else { return nil }
            return Finger(id: touch.identifier, x: Double(touch.x), y: Double(touch.y))
        }
        Trackpad.shared.receive(fingers, from: device, at: time)
        return 0
    }

    // Shared with the threads of the trackpads.
    private let lock = NSLock()
    private var recognizers: [UnsafeMutableRawPointer: GestureRecognizer] = [:]
    private var slides: [Edge: SlideControl] = [:]
    private var isViewed = false
    private var lastViewed = 0.0
    private var anchor: CGPoint?
    private var isHoldingCursor = false

    /// Lists stay alive forever: a trackpad thread may still be inside a stopped device.
    private var lists: [CFArray] = []
    private var running: [UnsafeMutableRawPointer] = []
    private var updates = Set<AnyCancellable>()

    private lazy var hud = LevelHUD()
    private var level: Float?
    private var travelled = 0.0
    private var microphoneVolume: Float = 0.5

    func start() {
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .map { _ in }.prepend(()).receive(on: RunLoop.main)
            .sink { [weak self] in self?.applyPrefs() }
            .store(in: &updates)
        // Trackpads go silent after sleep, and another one may have been connected.
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .delay(for: .seconds(2), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.disconnect()
                self?.applyPrefs()
            }
            .store(in: &updates)
    }

    private func applyPrefs() {
        let slides = Edge.allCases.compactMap { edge in
            Prefs.gesture(edge.rawValue).flatMap(SlideControl.init).map { (edge, $0) }
        }
        lock.withLock { self.slides = Dictionary(uniqueKeysWithValues: slides) }
        if Prefs.trackpad, running.isEmpty { connect() }
        if !Prefs.trackpad, !running.isEmpty { disconnect() }
    }

    private func connect() {
        guard let list = Trackpad.createList?()?.takeRetainedValue() else { return }
        lists.append(list)
        for i in 0..<CFArrayGetCount(list) {
            guard let value = CFArrayGetValueAtIndex(list, i) else { continue }
            let device = UnsafeMutableRawPointer(mutating: value)
            var width: Int32 = 0
            var height: Int32 = 0
            _ = Trackpad.surface?(device, &width, &height)
            // In hundredths of a millimetre. The Touch Bar and mice are in the list too.
            guard height > 6000, width > height else { continue }
            lock.withLock { recognizers[device] = GestureRecognizer() }
            Trackpad.register?(device, Trackpad.callback)
            _ = Trackpad.startDevice?(device, 0)
            running.append(device)
        }
    }

    private func disconnect() {
        for device in running {
            Trackpad.unregister?(device, Trackpad.callback)
            _ = Trackpad.stopDevice?(device)
        }
        running = []
        lock.withLock {
            recognizers = [:]
            releaseCursor()
        }
    }

    // MARK: - Trackpad threads

    private func receive(_ fingers: [Finger], from device: UnsafeMutableRawPointer, at time: Double)
    {
        lock.lock()
        defer { lock.unlock() }
        if isViewed, fingers.isEmpty || time - lastViewed > 0.03 {
            lastViewed = time
            DispatchQueue.main.async { self.viewer?.fingers = fingers }
        }
        let event = recognizers[device]?.process(fingers, time: time) {
            CGEventSource.buttonState(.combinedSessionState, button: .left)
                || CGEventSource.secondsSinceLastEventType(
                    .combinedSessionState, eventType: .keyDown) < 0.4
        }
        guard let event else { return }
        switch event {
        case .touched:
            // The cursor can only be put on whole points.
            anchor = CGEvent(source: nil).map {
                CGPoint(x: $0.location.x.rounded(.down), y: $0.location.y.rounded(.down))
            }
            return
        case .began(let edge):
            guard slides[edge] != nil else { return }
            isHoldingCursor = true
            CGAssociateMouseAndMouseCursorPosition(0)
            holdCursor()
        case .moved(let edge, _):
            guard slides[edge] != nil else { return }
            holdCursor()
        case .ended:
            releaseCursor()
        case .tapped:
            break
        }
        let slides = slides
        DispatchQueue.main.async { self.handle(event, slides) }
    }

    /// The same finger moves the cursor, so it is put back until the slide is over.
    private func holdCursor() {
        guard let anchor, CGEvent(source: nil)?.location != anchor else { return }
        CGWarpMouseCursorPosition(anchor)
    }

    private func releaseCursor() {
        guard isHoldingCursor else { return }
        isHoldingCursor = false
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    // MARK: - Gestures

    private func handle(_ event: GestureRecognizer.Event, _ slides: [Edge: SlideControl]) {
        switch event {
        case .touched, .ended:
            break
        case .began(let edge):
            guard let control = slides[edge] else { return }
            travelled = 0
            level = control.level
            click()
            if let level {
                hud.show(symbol(control, level), level)
            } else if control == .tracks {
                hud.show(control.symbol, "Песни: влево или вправо")
            } else {
                hud.show(control.symbol, "Здесь не регулируется")
            }
        case .moved(let edge, let step):
            guard let control = slides[edge] else { return }
            if control == .tracks {
                switchTrack(step)
            } else if let old = level {
                let new = max(0, min(1, old + Float(step) * control.gain))
                level = new
                guard new != old else { return }
                control.set(new)
                hud.show(symbol(control, new), new)
                if new == 0 || new == 1 { click() }
            }
        case .tapped(let tap):
            Prefs.gesture(tap.rawValue).flatMap(TapAction.init).map(perform)
        }
    }

    private func switchTrack(_ step: Double) {
        travelled += step
        guard abs(travelled) > 0.18 else { return }
        perform(travelled > 0 ? .next : .previous)
        travelled = 0
    }

    private func symbol(_ control: SlideControl, _ level: Float) -> String {
        guard control == .volume else { return control.symbol }
        return level == 0
            ? "speaker.slash.fill" : "speaker.wave.\(min(3, Int(level * 3) + 1)).fill"
    }

    private func click() {
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }

    func perform(_ action: TapAction) {
        click()
        switch action {
        case .playPause:
            Music.shared.playPause()
            hud.show("playpause.fill", "Пауза / играть")
        case .next:
            Music.shared.next()
            hud.show("forward.fill", "Следующая песня")
        case .previous:
            Music.shared.previous()
            hud.show("backward.fill", "Предыдущая песня")
        case .mute: toggleSound()
        case .microphone: toggleMicrophone()
        case .missionControl: open("/System/Applications/Mission Control.app")
        case .screenshot: open("/System/Applications/Utilities/Screenshot.app")
        case .showDesktop:
            let send = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CoreDockSendNotification")
            guard let send else { return }
            unsafeBitCast(send, to: (@convention(c) (CFString, Int32) -> Void).self)(
                "com.apple.showdesktop.awake" as CFString, 0)
        case .lock:
            _ = privateSymbol(
                "login", "SACLockScreenImmediate", as: (@convention(c) () -> Int32).self)?()
        case .displayOff:
            _ = try? Process.run(
                URL(fileURLWithPath: "/usr/bin/pmset"), arguments: ["displaysleepnow"])
        case .darkMode:
            let isDark = privateSymbol(
                "SkyLight", "SLSGetAppearanceThemeLegacy", as: (@convention(c) () -> Bool).self)
            let setDark = privateSymbol(
                "SkyLight", "SLSSetAppearanceThemeLegacy", as: (@convention(c) (Bool) -> Void).self)
            guard let isDark, let setDark else { return }
            let dark = !isDark()
            setDark(dark)
            hud.show(dark ? "moon.fill" : "sun.max.fill", dark ? "Тёмная тема" : "Светлая тема")
        case .keepAwake:
            let on = toggleAwake()
            hud.show(on ? "cup.and.saucer.fill" : "moon.zzz.fill", on ? "Не сплю" : "Обычный режим")
        case .panel: openPanel()
        }
    }

    private func toggleSound() {
        let on = Sound.output.isMuted
        guard Sound.output.setMuted(!on) else {
            hud.show("speaker.fill", "Здесь не регулируется")
            return
        }
        hud.show(
            on ? "speaker.wave.2.fill" : "speaker.slash.fill", on ? "Звук включён" : "Без звука")
    }

    /// Few microphones can be muted, but every one with a volume can be turned down to zero.
    private func toggleMicrophone() {
        guard let volume = Sound.input.volume else {
            hud.show("mic.fill", "Микрофон не регулируется")
            return
        }
        let on = volume == 0
        if !on { microphoneVolume = volume }
        Sound.input.setVolume(on ? microphoneVolume : 0)
        hud.show(on ? "mic.fill" : "mic.slash.fill", on ? "Микрофон включён" : "Микрофон выключен")
    }

    private func open(_ path: String) {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init())
    }
}
