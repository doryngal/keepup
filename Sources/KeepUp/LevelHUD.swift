import AppKit

/// Short note at the bottom of the screen: a symbol with a bar, or with a text.
final class LevelHUD: NSPanel {
    private final class Bar: NSView {
        var value: Float = 0 { didSet { needsDisplay = true } }
        override func draw(_: NSRect) {
            let shape = NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3)
            NSColor.white.withAlphaComponent(0.18).setFill()
            shape.fill()
            shape.addClip()
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: bounds.width * CGFloat(value), height: bounds.height).fill()
        }
    }

    private let icon = NSImageView()
    private let bar = Bar()
    private let text = label("", size: 13, weight: .semibold)
    private var fade: DispatchWorkItem?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 50),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        appearance = NSAppearance(named: .darkAqua)

        let blur = NSVisualEffectView()
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 25
        blur.layer?.masksToBounds = true
        contentView = blur
        icon.contentTintColor = .white
        icon.symbolConfiguration = .init(pointSize: 17, weight: .medium)
        icon.frame = NSRect(x: 16, y: 11, width: 30, height: 28)
        bar.frame = NSRect(x: 58, y: 22, width: 136, height: 6)
        [icon, bar, text].forEach(blur.addSubview)
    }

    func show(_ symbol: String, _ value: Float) {
        bar.value = value
        bar.isHidden = false
        text.alignment = .right
        text.frame = NSRect(x: 196, y: 16, width: 48, height: 18)
        present(symbol, "\(Int((value * 100).rounded()))%")
    }

    func show(_ symbol: String, _ message: String) {
        bar.isHidden = true
        text.alignment = .left
        text.frame = NSRect(x: 58, y: 16, width: 186, height: 18)
        present(symbol, message)
    }

    private func present(_ symbol: String, _ message: String) {
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        text.stringValue = message
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? .main {
            setFrameOrigin(
                NSPoint(x: screen.frame.midX - frame.width / 2, y: screen.visibleFrame.minY + 60))
        }
        fade?.cancel()
        // Replaces a fade that is still running.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            animator().alphaValue = 1
        }
        orderFrontRegardless()
        let work = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                self?.animator().alphaValue = 0
            }
        }
        fade = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }
}
