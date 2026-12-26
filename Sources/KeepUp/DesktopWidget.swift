import AppKit
import Combine

/// Live tiles on the wallpaper, below every window. Drag it anywhere, the place is remembered.
final class DesktopWidget: NSPanel {
    private let tiles = TileGrid([.cpu, .memory, .disk, .network, .sensors, .battery]) { _ in }
    private var updates: AnyCancellable?

    init(monitor: Monitor) {
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        level = NSWindow.Level(Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        appearance = NSAppearance(named: .darkAqua)

        let blur = NSVisualEffectView()
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 20
        blur.layer?.masksToBounds = true
        tiles.translatesAutoresizingMaskIntoConstraints = false
        blur.addSubview(tiles)
        NSLayoutConstraint.activate([
            tiles.centerXAnchor.constraint(equalTo: blur.centerXAnchor),
            tiles.centerYAnchor.constraint(equalTo: blur.centerYAnchor),
        ])
        contentView = blur
        let size = NSSize(width: Theme.width, height: tiles.fittingSize.height + 32)
        setContentSize(size)
        if !setFrameUsingName("DesktopWidget"), let screen = NSScreen.main?.visibleFrame {
            // Finder fills the desktop with icons from the right.
            setFrameOrigin(NSPoint(x: screen.minX + 24, y: screen.maxY - size.height - 24))
        }
        setFrameAutosaveName("DesktopWidget")
        tiles.update(monitor)
        updates = monitor.$now.receive(on: RunLoop.main).sink { [weak self, weak monitor] _ in
            guard let self, let monitor, occlusionState.contains(.visible) else { return }
            tiles.update(monitor)
        }
        orderFront(nil)
    }
}
