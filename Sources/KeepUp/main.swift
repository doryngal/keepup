import AppKit
import Foundation
import IOKit.pwr_mgt

// MARK: - App Entry
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
