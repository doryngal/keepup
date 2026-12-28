import AppKit
import CPrivate
import CoreAudio

/// Function of a private framework, nil once Apple removes it.
func privateSymbol<T>(_ framework: String, _ name: String, as _: T.Type) -> T? {
    let path = "/System/Library/PrivateFrameworks/\(framework).framework/\(framework)"
    guard let library = dlopen(path, RTLD_LAZY), let symbol = dlsym(library, name) else {
        return nil
    }
    return unsafeBitCast(symbol, to: T.self)
}

/// Volume of the current output or input device.
struct Sound {
    static let output = Sound(
        kAudioHardwarePropertyDefaultOutputDevice, kAudioDevicePropertyScopeOutput)
    static let input = Sound(
        kAudioHardwarePropertyDefaultInputDevice, kAudioDevicePropertyScopeInput)

    private static let mainVolume: AudioObjectPropertySelector = 0x766D_7663  // 'vmvc'
    private let device: AudioObjectPropertySelector
    private let scope: AudioObjectPropertyScope

    private init(_ device: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) {
        self.device = device
        self.scope = scope
    }

    private static func get<T: BitwiseCopyable>(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope, _ initial: T
    ) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: 0)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private func current<T: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, _ initial: T) -> T? {
        Sound.get(
            AudioObjectID(kAudioObjectSystemObject), device, kAudioObjectPropertyScopeGlobal,
            AudioObjectID(0)
        ).flatMap { Sound.get($0, selector, scope, initial) }
    }

    private func set<T: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, _ new: T) -> Bool {
        guard
            let id = Sound.get(
                AudioObjectID(kAudioObjectSystemObject), device, kAudioObjectPropertyScopeGlobal,
                AudioObjectID(0))
        else { return false }
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: 0)
        var value = new
        return AudioObjectSetPropertyData(
            id, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value) == noErr
    }

    var volume: Float? { current(Sound.mainVolume, Float(0)) }
    func setVolume(_ value: Float) { _ = set(Sound.mainVolume, value) }

    var isMuted: Bool { current(kAudioDevicePropertyMute, UInt32(0)) == 1 }
    func setMuted(_ on: Bool) -> Bool { set(kAudioDevicePropertyMute, UInt32(on ? 1 : 0)) }
}

/// Backlight of the built-in display.
enum ScreenLight {
    private static let read = privateSymbol(
        "DisplayServices", "DisplayServicesGetBrightness",
        as: (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32).self)
    private static let write = privateSymbol(
        "DisplayServices", "DisplayServicesSetBrightness",
        as: (@convention(c) (CGDirectDisplayID, Float) -> Int32).self)

    private static var display: CGDirectDisplayID? {
        var list = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(16, &list, &count)
        return list.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    static var value: Float? {
        var value: Float = 0
        guard let display, let read, read(display, &value) == 0 else { return nil }
        return value
    }
    static func set(_ value: Float) {
        if let display { _ = write?(display, value) }
    }
}

enum KeyboardLight {
    private static let client: KeyboardLightClient? = {
        dlopen(
            "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY)
        guard let type = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else {
            return nil
        }
        return unsafeBitCast(type.init(), to: KeyboardLightClient.self)
    }()
    private static var keyboard: UInt64? {
        client?.copyKeyboardBacklightIDs()?.map(\.uint64Value)
            .first { client?.isKeyboardBuilt(in: $0) == true }
    }

    static var value: Float? { keyboard.flatMap { client?.brightness(forKeyboard: $0) } }
    static func set(_ value: Float) {
        if let keyboard { client?.setBrightness(value, forKeyboard: keyboard) }
    }
}
