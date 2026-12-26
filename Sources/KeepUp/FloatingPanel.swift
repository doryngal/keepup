import AppKit

class FloatingPanel: NSPanel {
    private let content: PanelContentView

    init(state: AppState) {
        content = PanelContentView(state: state)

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
        appearance = NSAppearance(named: .darkAqua)

        let blur = NSVisualEffectView()
        blur.material = .menu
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
            content.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
            content.topAnchor.constraint(equalTo: blur.topAnchor),
            content.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
        ])
        self.contentView = blur
    }

    func positionBelow(buttonRect: NSRect) {
        // Let content size itself
        content.layoutSubtreeIfNeeded()
        let fit = content.fittingSize
        let w: CGFloat = 316
        let h = fit.height
        guard let screen = NSScreen.main else { return }
        let x = max(8, min(buttonRect.midX - w / 2, screen.frame.width - w - 8))
        let y = buttonRect.minY - h - 6
        setFrame(NSRect(x: x, y: y, width: w, height: h), display: false)
        contentView?.frame = NSRect(origin: .zero, size: NSSize(width: w, height: h))
    }

    func showAnimated() {
        alphaValue = 0
        orderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }

    func hideAnimated(then: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup(
            { ctx in
                ctx.duration = 0.15
                animator().alphaValue = 0
            },
            completionHandler: { [weak self] in
                self?.orderOut(nil)
                then?()
            })
    }
}
