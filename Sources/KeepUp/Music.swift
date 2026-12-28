import AppKit
import Combine

struct Track: Equatable {
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var playing: Bool
    var app: String?
    fileprivate var elapsed: Double
    fileprivate var time: Double

    /// Players report the position only when it jumps, the rest is up to the clock.
    var position: Double {
        let now = playing ? elapsed + max(0, Date().timeIntervalSince1970 - time) : elapsed
        return duration > 0 ? min(duration, now) : now
    }
}

/// What any app on this Mac is playing. Talks to `MediaBridge`, see there. Runs only while the
/// panel is open. Main thread only.
final class Music: ObservableObject {
    static let shared = Music()

    @Published private(set) var track: Track?
    @Published private(set) var artwork: NSImage?

    private var task: Process?
    private var input: FileHandle?

    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            if !isActive {
                stop()
            } else if task == nil {
                start()
            }
        }
    }

    private func start() {
        guard let library = Bundle.main.privateFrameworksURL?
            .appendingPathComponent("MediaBridge.dylib").path
        else { return }
        let script = """
            use DynaLoader;
            my $library = DynaLoader::dl_load_file($ARGV[0], 0) or exit 1;
            my $entry = DynaLoader::dl_find_symbol($library, "keepup_media") or exit 1;
            DynaLoader::dl_install_xsub("main::media", $entry);
            media();
            """
        let task = Process()
        let output = Pipe()
        let input = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        task.arguments = ["-e", script, library]
        task.standardOutput = output
        task.standardInput = input
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return }
        // A write after the bridge has died must fail instead of killing KeepUp.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        self.task = task
        self.input = input.fileHandleForWriting
        Thread.detachNewThread { [weak self] in
            var lines = LineBuffer()
            while let new = lines.read(output.fileHandleForReading.fileDescriptor) {
                DispatchQueue.main.async {
                    guard let self, self.task === task else { return }
                    new.forEach(self.receive)
                }
            }
            _ = output  // keeps the descriptor open until the end of the loop
        }
    }

    private func stop() {
        // The bridge quits when its input closes.
        try? input?.close()
        input = nil
        task = nil
    }

    private func receive(_ line: String) {
        guard let data = line.data(using: .utf8),
            let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }
        guard let title = info["title"] as? String, !title.isEmpty else {
            track = nil
            artwork = nil
            return
        }
        let artist = info["artist"] as? String ?? ""
        let isSame = track?.title == title && track?.artist == artist
        track = Track(
            title: title, artist: artist, album: info["album"] as? String ?? "",
            duration: info["duration"] as? Double ?? 0, playing: info["playing"] as? Bool ?? false,
            app: info["app"] as? String, elapsed: info["elapsed"] as? Double ?? 0,
            time: info["time"] as? Double ?? Date().timeIntervalSince1970)
        if let encoded = info["artwork"] as? String {
            // Players drop the cover for a moment on every change.
            if let image = Data(base64Encoded: encoded).flatMap(NSImage.init(data:)) {
                artwork = image
            } else if !isSame {
                artwork = nil
            }
        }
    }

    private func send(_ command: String) {
        // Without the panel the bridge starts just for this command.
        if task == nil {
            start()
            let new = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, !isActive, task === new else { return }
                stop()
            }
        }
        let bytes = Array((command + "\n").utf8)
        if let input { _ = write(input.fileDescriptor, bytes, bytes.count) }
    }

    func playPause() { send("play") }
    func next() { send("next") }
    func previous() { send("previous") }
    func seek(_ seconds: Double) { send("seek \(seconds)") }

    func openPlayer() {
        guard let app = track?.app,
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app)
        else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    var appName: String? {
        track?.app.flatMap(NSWorkspace.shared.urlForApplication(withBundleIdentifier:))
            .map { FileManager.default.displayName(atPath: $0.path) }
    }
}

// MARK: - Views

final class CoverView: NSView {
    var image: NSImage? {
        didSet {
            guard image !== oldValue || layer?.contents == nil else { return }
            layer?.contentsGravity = image == nil ? .center : .resizeAspectFill
            layer?.contents = image ?? placeholder
        }
    }
    private let placeholder: NSImage?

    init(side: CGFloat, radius: CGFloat) {
        placeholder = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)?
            .withSymbolConfiguration(
                .init(pointSize: side * 0.35, weight: .medium)
                    .applying(.init(paletteColors: [Theme.secondary])))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.masksToBounds = true
        layer?.backgroundColor = Theme.faint.cgColor
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: side).isActive = true
        heightAnchor.constraint(equalToConstant: side).isActive = true
        image = nil
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// Position in the track. Click or drag to seek.
final class SeekBar: Canvas {
    var share = 0.0 { didSet { needsDisplay = true } }
    var onSeek: (Double) -> Void = { _ in }
    private var dragged: Double?

    init() {
        super.init(height: 16)
        setAccessibilityElement(true)
        setAccessibilityLabel("Позиция в песне")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func draw(_: NSRect) {
        let share = CGFloat(max(0, min(1, dragged ?? share)))
        let track = NSRect(x: 0, y: 6, width: bounds.width, height: 4)
        NSColor.white.withAlphaComponent(0.16).setFill()
        NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()
        NSColor.white.withAlphaComponent(0.9).setFill()
        let x = 5 + (bounds.width - 10) * share
        NSBezierPath(roundedRect: NSRect(x: 0, y: 6, width: x, height: 4), xRadius: 2, yRadius: 2)
            .fill()
        NSBezierPath(ovalIn: NSRect(x: x - 5, y: 3, width: 10, height: 10)).fill()
    }
    private func follow(_ event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        dragged = Double(max(0, min(1, (x - 5) / (bounds.width - 10))))
        needsDisplay = true
    }
    override func mouseDown(with event: NSEvent) { follow(event) }
    override func mouseDragged(with event: NSEvent) { follow(event) }
    override func mouseUp(with event: NSEvent) {
        follow(event)
        if let dragged {
            share = dragged
            onSeek(dragged)
        }
        dragged = nil
    }
}

/// Round button with a symbol.
final class SymbolButton: HoverButton {
    private let onClick: () -> Void
    private let pointSize: CGFloat

    init(_ symbol: String, _ title: String, side: CGFloat, onClick: @escaping () -> Void) {
        self.onClick = onClick
        pointSize = side * 0.42
        super.init(frame: .zero)
        normalBg = .clear
        imagePosition = .imageOnly
        contentTintColor = .white
        target = self
        action = #selector(clicked)
        layer?.cornerRadius = side / 2
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: side).isActive = true
        heightAnchor.constraint(equalToConstant: side).isActive = true
        set(symbol, title)
    }
    required init?(coder: NSCoder) { fatalError() }

    // The bezel's own insets would make the circle an oval.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    func set(_ symbol: String, _ title: String) {
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .semibold))
        toolTip = title
    }
    @objc private func clicked() { onClick() }

    static func playPause(side: CGFloat) -> SymbolButton {
        SymbolButton("play.fill", "Играть", side: side) { Music.shared.playPause() }
    }
    func show(playing: Bool) {
        playing ? set("pause.fill", "Пауза") : set("play.fill", "Играть")
    }
}

final class MusicPage: PageView {
    private let cover = CoverView(side: 200, radius: 16)
    private let name = label("", size: 16, weight: .semibold)
    private let artist = label("", size: 13, color: Theme.secondary)
    private let bar = SeekBar()
    private let passed = label("", size: 11, color: Theme.secondary)
    private let left = label("", size: 11, color: Theme.secondary)
    private let play = SymbolButton.playPause(side: 52)
    private let player = WideButton("") { Music.shared.openPlayer() }
    private let empty = label(
        "Ничего не играет. Включи музыку или видео в любой программе или браузере.", size: 12,
        color: Theme.secondary)
    private let content = NSStackView()
    private var clock: Timer?

    override init() {
        super.init()
        let controls = NSStackView(views: [
            SymbolButton("backward.fill", "Предыдущая", side: 40) { Music.shared.previous() }, play,
            SymbolButton("forward.fill", "Следующая", side: 40) { Music.shared.next() },
        ])
        controls.spacing = 18
        play.normalBg = .white.withAlphaComponent(0.14)
        for time in [passed, left] {
            time.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        }
        let times = NSStackView(views: [passed, NSView(), left])
        bar.onSeek = { share in
            guard let track = Music.shared.track else { return }
            Music.shared.seek(share * track.duration)
        }
        content.orientation = .vertical
        content.alignment = .centerX
        content.spacing = 10
        for view in [cover, name, artist, bar, times, controls, player] {
            content.addArrangedSubview(view)
        }
        content.setCustomSpacing(14, after: cover)
        content.setCustomSpacing(3, after: name)
        content.setCustomSpacing(0, after: bar)
        for text in [name, artist] {
            text.widthAnchor.constraint(lessThanOrEqualToConstant: Theme.inner).isActive = true
        }
        times.widthAnchor.constraint(equalToConstant: Theme.inner).isActive = true
        content.widthAnchor.constraint(equalToConstant: Theme.inner).isActive = true
        empty.lineBreakMode = .byWordWrapping
        empty.maximumNumberOfLines = 0
        empty.preferredMaxLayoutWidth = Theme.inner
        add(content, empty)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        clock?.invalidate()
        clock = nil
        guard window != nil else { return }
        clock = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            if self?.window?.isVisible == true { self?.updateTime() }
        }
    }

    override func update(_: Monitor) {
        let track = Music.shared.track
        content.isHidden = track == nil
        empty.isHidden = track != nil
        guard let track else { return }
        cover.image = Music.shared.artwork
        name.stringValue = track.title
        artist.stringValue = [track.artist, track.album].filter { !$0.isEmpty }
            .joined(separator: " · ")
        artist.isHidden = artist.stringValue.isEmpty
        play.show(playing: track.playing)
        let app = Music.shared.appName
        player.isHidden = app == nil
        player.title = "Открыть \(app ?? "")"
        updateTime()
    }

    private func updateTime() {
        guard let track = Music.shared.track else { return }
        // Live streams have no length.
        bar.isHidden = track.duration <= 0
        left.isHidden = track.duration <= 0
        let position = track.position
        passed.stringValue = MusicPage.time(position)
        left.stringValue = "-" + MusicPage.time(track.duration - position)
        if track.duration > 0 { bar.share = position / track.duration }
    }

    private static func time(_ seconds: Double) -> String {
        let s = Int(max(0, seconds))
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// One line on the overview while something is playing. A click opens the full player.
final class MiniPlayer: HoverButton {
    private let cover = CoverView(side: 40, radius: 8)
    private let name = label("", size: 13, weight: .semibold)
    private let artist = label("", size: 11, color: Theme.secondary)
    private let play = SymbolButton.playPause(side: 32)
    private let onOpen: () -> Void

    init(onOpen: @escaping () -> Void) {
        self.onOpen = onOpen
        super.init(frame: .zero)
        layer?.cornerRadius = 12
        target = self
        action = #selector(open)
        setAccessibilityLabel("Музыка")
        let text = NSStackView(views: [name, artist])
        text.orientation = .vertical
        text.alignment = .left
        text.spacing = 1
        let next = SymbolButton("forward.fill", "Следующая", side: 32) { Music.shared.next() }
        translatesAutoresizingMaskIntoConstraints = false
        for view in [cover, text, play, next] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 56),
            cover.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            text.leadingAnchor.constraint(equalTo: cover.trailingAnchor, constant: 10),
            text.trailingAnchor.constraint(lessThanOrEqualTo: play.leadingAnchor, constant: -8),
            play.trailingAnchor.constraint(equalTo: next.leadingAnchor),
            next.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Labels pass clicks through to the row, the round buttons keep their own.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard super.hitTest(point) != nil else { return nil }
        let inside = convert(point, from: superview)
        return subviews.first { $0 is SymbolButton && $0.frame.contains(inside) } ?? self
    }

    @objc private func open() { onOpen() }

    func update() {
        let track = Music.shared.track
        isHidden = track == nil
        guard let track else { return }
        cover.image = Music.shared.artwork
        name.stringValue = track.title
        artist.stringValue = track.artist.isEmpty ? Music.shared.appName ?? "" : track.artist
        play.show(playing: track.playing)
    }
}
