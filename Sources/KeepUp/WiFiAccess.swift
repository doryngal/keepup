import AppKit
import CoreLocation

/// macOS shows the Wi-Fi name only to apps allowed to use location. KeepUp never reads the
/// location itself.
final class WiFiAccess: NSObject, CLLocationManagerDelegate {
    static let shared = WiFiAccess()
    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
    }

    var granted: Bool { manager.authorizationStatus == .authorizedAlways }

    func request() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else if !granted {
            // macOS asks only once; after a refusal the switch is in System Settings.
            NSWorkspace.shared.open(
                URL(
                    string:
                        "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices"
                )!)
        }
    }
}
