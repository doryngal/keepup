import AppKit

class FloatingPanel: NSPanel {
    private let content: PanelContentView
    private let monitor: Monitor
    private var anchor: (button: NSRect, screen: NSRect)?
    /// Area that keeps the panel open: after a switch to a shorter page the cursor may be left
    /// outside the new frame, so the old one counts until the cursor comes back.
    private(set) var hoverArea = NSRect.zero

    init(state: AppState, monitor: Monitor) {
        self.monitor = monitor
        content = PanelContentView(state: state, monitor: monitor)

        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        level = .statusBar + 1
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        acceptsMouseMovedEvents = true
        allowsToolTipsWhenApplicationIsInactive = true
        appearance = NSAppearance(named: .darkAqua)

        let blur = NSVisualEffectView()
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 20
        blur.layer?.masksToBounds = true
        blur.layer?.borderWidth = 0.5
        blur.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor

        content.translatesAutoresizingMaskIntoConstraints = false
        blur.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: blur.leadingAnchor),
            content.topAnchor.constraint(equalTo: blur.topAnchor),
        ])
        contentView = blur
        content.onResize = { [weak self] in self?.place() }
    }

    private func place() {
        guard let anchor else { return }
        let size = NSSize(width: Theme.width, height: content.fittingSize.height)
        let x = max(
            anchor.screen.minX + 8,
            min(anchor.button.midX - size.width / 2, anchor.screen.maxX - size.width - 8))
        let old = frame
        setFrame(
            NSRect(x: x, y: anchor.button.minY - size.height - 6, width: size.width, height: size.height),
            display: true)
        invalidateShadow()
        hoverArea = isVisible && !frame.contains(NSEvent.mouseLocation) ? frame.union(old) : frame
    }

    func cursorEntered() { hoverArea = frame }

    func open(_ page: Page) { content.open(page) }

    func show(below button: NSRect, on screen: NSRect) {
        anchor = (button, screen)
        monitor.page = content.page
        content.refresh()
        place()
        hoverArea = frame
        alphaValue = 0
        orderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }

    func hide() {
        monitor.page = nil
        NSAnimationContext.runAnimationGroup(
            { ctx in
                ctx.duration = 0.15
                animator().alphaValue = 0
            },
            completionHandler: { [weak self] in
                // The panel may have been reopened during the fade.
                if let self, monitor.page == nil { orderOut(nil) }
            })
    }
}
