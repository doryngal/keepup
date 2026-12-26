import AppKit
import Combine
import QuickLookThumbnailing

/// Files parked in KeepUp. The files themselves stay where they are, the shelf only remembers them.
/// Main thread only.
final class Shelf: ObservableObject {
    static let shared = Shelf()

    struct Item: Equatable {
        var url: URL
        /// Follows the file when it is renamed or moved.
        var bookmark: Data
    }

    @Published private(set) var items: [Item] = []
    var notify: (String) -> Void = { _ in }

    private init() {
        items = Prefs.shelf.compactMap { Shelf.resolve($0) }
    }

    private static func resolve(_ bookmark: Data) -> Item? {
        var stale = false
        guard
            let url = try? URL(
                resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                bookmarkDataIsStale: &stale),
            FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        return Item(url: url, bookmark: stale ? (try? url.bookmarkData()) ?? bookmark : bookmark)
    }

    private func set(_ new: [Item]) {
        guard new != items else { return }
        items = new
        Prefs.shelf = new.map(\.bookmark)
    }

    func add(_ urls: [URL]) {
        let known = Set(items.map(\.url.standardizedFileURL))
        let new = urls.map(\.standardizedFileURL).filter { !known.contains($0) }
            .compactMap { url in
                (try? url.bookmarkData()).map { Item(url: url, bookmark: $0) }
            }
        set(new + items)
    }

    func remove(_ urls: [URL]) { set(items.filter { !urls.contains($0.url) }) }

    /// Drops files that are gone and follows the ones that moved.
    func refresh() { set(items.compactMap { Shelf.resolve($0.bookmark) }) }

    /// Puts an archive with copies of the files into Downloads and on the shelf.
    func zip(_ urls: [URL]) {
        guard let first = urls.first,
            let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)
                .first
        else { return }
        let name = urls.count == 1 ? first.deletingPathExtension().lastPathComponent : "Архив"
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let files = FileManager.default
            let box = files.temporaryDirectory.appendingPathComponent("keepup-\(UUID().uuidString)")
            defer { try? files.removeItem(at: box) }
            var target = Shelf.free(downloads.appendingPathComponent("\(name).zip"))
            do {
                let folder = box.appendingPathComponent(name)
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
                // APFS clones, so this takes no space or time.
                for url in urls {
                    try files.copyItem(
                        at: url, to: Shelf.free(folder.appendingPathComponent(url.lastPathComponent)))
                }
                let task = Process()
                // Unlike ditto it marks names as UTF-8, so Windows shows Cyrillic correctly.
                task.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
                task.environment = ["LC_ALL": "en_US.UTF-8"]
                task.arguments =
                    ["--no-mac-metadata", "--format", "zip", "-cf", target.path, "-C", folder.path]
                    + (try files.contentsOfDirectory(atPath: folder.path)).map { "./" + $0 }
                try task.run()
                task.waitUntilExit()
                guard task.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
                target.resolveSymlinksInPath()
                DispatchQueue.main.async { [self] in
                    add([target])
                    notify("Архив «\(target.lastPathComponent)» в Загрузках")
                }
            } catch {
                DispatchQueue.main.async { [self] in
                    notify("Архив не создан: \(error.localizedDescription)")
                }
            }
        }
    }

    /// The same path or the first free one with a number.
    private static func free(_ url: URL) -> URL {
        let name = url.deletingPathExtension().lastPathComponent
        let folder = url.deletingLastPathComponent()
        return sequence(first: 1) { $0 + 1 }.lazy.map { number -> URL in
            if number == 1 { return url }
            let next = folder.appendingPathComponent("\(name) \(number)")
            return url.pathExtension.isEmpty ? next : next.appendingPathExtension(url.pathExtension)
        }.first { !FileManager.default.fileExists(atPath: $0.path) }!
    }

    // MARK: - Drops

    static let dropTypes: [NSPasteboard.PasteboardType] =
        [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) }

    /// Files from Finder are remembered in place. Mail, Photos and browsers hand over a file that
    /// does not exist yet; it is saved to Downloads.
    func accept(_ pasteboard: NSPasteboard) -> Bool {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
            !urls.isEmpty
        {
            add(urls)
            return true
        }
        guard
            let promises = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self])
                as? [NSFilePromiseReceiver], !promises.isEmpty,
            let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)
                .first
        else { return false }
        for promise in promises {
            promise.receivePromisedFiles(atDestination: downloads, operationQueue: .main) {
                [self] url, error in
                if let error {
                    notify("Файл не получен: \(error.localizedDescription)")
                } else {
                    add([url])
                }
            }
        }
        return true
    }
}

// MARK: - Views

/// Grid of files: click selects, double click opens, dragging takes the files out.
final class ShelfGrid: Canvas, NSDraggingSource {
    private static let columns = 4
    private static let cell = NSSize(width: Theme.inner / 4, height: 88)
    /// More rows would not fit on a small screen.
    private static let maxRows = 4

    private(set) var items: [Shelf.Item] = []
    private(set) var selected = Set<URL>()
    private var thumbnails: [URL: NSImage] = [:]
    private var hovered: Int? { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var isTarget = false { didSet { needsDisplay = true } }
    private var pressed: (index: Int, point: NSPoint)?
    var onSelect: () -> Void = {}

    init() {
        super.init(height: ShelfGrid.cell.height)
        trackMouse()
        registerForDraggedTypes(Shelf.dropTypes)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The selection, or everything when nothing is selected.
    var chosen: [URL] {
        let urls = items.map(\.url)
        return selected.isEmpty ? urls : urls.filter(selected.contains)
    }
    var overflow: Int { max(0, items.count - ShelfGrid.maxRows * ShelfGrid.columns) }
    private var visible: ArraySlice<Shelf.Item> {
        items.prefix(ShelfGrid.maxRows * ShelfGrid.columns)
    }

    override var intrinsicContentSize: NSSize {
        let rows = max(1, (visible.count + ShelfGrid.columns - 1) / ShelfGrid.columns)
        return NSSize(width: Theme.inner, height: CGFloat(rows) * ShelfGrid.cell.height)
    }

    func update(_ new: [Shelf.Item]) {
        guard new != items else { return }
        items = new
        let urls = Set(new.map(\.url))
        selected.formIntersection(urls)
        thumbnails = thumbnails.filter { urls.contains($0.key) }
        for item in visible where thumbnails[item.url] == nil { loadThumbnail(item.url) }
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    private func loadThumbnail(_ url: URL) {
        thumbnails[url] = NSWorkspace.shared.icon(forFile: url.path)
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: 48, height: 48), scale: 2,
            representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
            [weak self] result, _ in
            guard let image = result?.nsImage else { return }
            DispatchQueue.main.async {
                guard let self, self.thumbnails[url] != nil else { return }
                self.thumbnails[url] = image
                self.needsDisplay = true
            }
        }
    }

    private func frame(_ index: Int) -> NSRect {
        let size = ShelfGrid.cell
        return NSRect(
            x: CGFloat(index % ShelfGrid.columns) * size.width,
            y: CGFloat(index / ShelfGrid.columns) * size.height, width: size.width,
            height: size.height)
    }

    /// Centered in the cell with its proportions kept.
    private func imageFrame(_ index: Int, _ image: NSImage) -> NSRect {
        let cell = frame(index)
        let scale = min(48 / max(1, image.size.width), 48 / max(1, image.size.height))
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        return NSRect(
            x: cell.midX - size.width / 2, y: cell.minY + 30 - size.height / 2, width: size.width,
            height: size.height)
    }

    override func draw(_: NSRect) {
        if items.isEmpty || isTarget {
            let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 12, yRadius: 12)
            shape.lineWidth = 1.5
            shape.setLineDash([6, 5], count: 2, phase: 0)
            (isTarget ? Theme.blue : .white.withAlphaComponent(0.25)).setStroke()
            shape.stroke()
        }
        if items.isEmpty {
            Kit.text(
                "Перетащи сюда файлы", NSRect(x: 0, y: 28, width: bounds.width, height: 18), 13,
                .medium, .white, .center)
            Kit.text(
                "Можно прямо на значок KeepUp в строке меню",
                NSRect(x: 0, y: 48, width: bounds.width, height: 16), 11, .regular,
                Theme.secondary, .center)
        }
        for (i, item) in visible.enumerated() {
            let cell = frame(i)
            let isSelected = selected.contains(item.url)
            if isSelected || hovered == i {
                (isSelected ? Theme.blue.withAlphaComponent(0.45) : Theme.faint).setFill()
                NSBezierPath(roundedRect: cell.insetBy(dx: 2, dy: 2), xRadius: 9, yRadius: 9).fill()
            }
            if let image = thumbnails[item.url] {
                image.draw(
                    in: imageFrame(i, image), from: .zero, operation: .sourceOver, fraction: 1,
                    respectFlipped: true, hints: nil)
            }
            Kit.text(
                item.url.lastPathComponent,
                NSRect(x: cell.minX + 5, y: cell.minY + 61, width: cell.width - 10, height: 15), 10.5,
                .regular, .white, .center)
        }
    }

    // MARK: - Mouse

    private func index(_ event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        return visible.indices.first { frame($0).contains(point) }
    }
    override func mouseMoved(with event: NSEvent) {
        hovered = index(event)
        toolTip = hovered.map { items[$0].url.lastPathComponent }
    }
    override func mouseExited(with _: NSEvent) { hovered = nil }

    override func mouseDown(with event: NSEvent) {
        pressed = index(event).map { ($0, convert(event.locationInWindow, from: nil)) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed, items.indices.contains(pressed.index) else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - pressed.point.x, point.y - pressed.point.y) > 4 else { return }
        self.pressed = nil
        let url = items[pressed.index].url
        let urls = selected.contains(url) ? chosen : [url]
        let dragged = urls.map { url -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let i = visible.firstIndex { $0.url == url } ?? pressed.index
            let image = thumbnails[url] ?? NSWorkspace.shared.icon(forFile: url.path)
            item.setDraggingFrame(imageFrame(i, image), contents: image)
            return item
        }
        beginDraggingSession(with: dragged, event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        guard let i = index(event), i == pressed?.index else {
            selected = []
            changed()
            return
        }
        let url = items[i].url
        if event.clickCount == 2 {
            selected = []
            NSWorkspace.shared.open(url)
        } else if event.clickCount == 1 {
            selected.formSymmetricDifference([url])
        }
        changed()
    }

    private func changed() {
        needsDisplay = true
        onSelect()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let i = index(event) else { return nil }
        let url = items[i].url
        let urls = selected.contains(url) ? chosen : [url]
        let menu = NSMenu()
        let actions: [(String, () -> Void)] = [
            ("Открыть", { urls.forEach { NSWorkspace.shared.open($0) } }),
            ("Показать в Finder", { NSWorkspace.shared.activateFileViewerSelecting(urls) }),
            ("Скопировать путь", {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(
                    urls.map(\.path).joined(separator: "\n"), forType: .string)
            }),
            ("Убрать с полки", { Shelf.shared.remove(urls) }),
        ]
        for (title, run) in actions {
            let item = NSMenuItem(title: title, action: #selector(runMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = run
            menu.addItem(item)
        }
        return menu
    }
    @objc private func runMenu(_ item: NSMenuItem) { (item.representedObject as? () -> Void)?() }

    // MARK: - Dragging out

    /// The same rules as in Finder: it moves files within a disk and copies them to another one.
    func draggingSession(
        _: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .move, .link, .generic] : []
    }
    func draggingSession(
        _: NSDraggingSession, endedAt _: NSPoint, operation _: NSDragOperation
    ) {
        // Finder finishes moving a moment later.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Shelf.shared.refresh() }
    }

    // MARK: - Dropping in

    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
        guard !(info.draggingSource is ShelfGrid) else { return [] }
        isTarget = true
        return .copy
    }
    override func draggingExited(_: NSDraggingInfo?) { isTarget = false }
    override func draggingEnded(_: NSDraggingInfo) { isTarget = false }
    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        isTarget = false
        return Shelf.shared.accept(info.draggingPasteboard)
    }
}

final class ShelfPage: PageView {
    private let grid = ShelfGrid()
    private let note = label("", size: 11, color: Theme.secondary)
    private let actions = NSStackView()

    override init() {
        super.init()
        actions.orientation = .vertical
        actions.spacing = 6
        actions.alignment = .left
        let grid = grid
        let rows: [[(String, () -> Void)]] = [
            [
                ("AirDrop", {
                    NSApp.activate(ignoringOtherApps: true)
                    NSSharingService(named: .sendViaAirDrop)?.perform(withItems: grid.chosen)
                }),
                ("Скопировать", {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects(grid.chosen as [NSURL])
                }),
                ("В ZIP", { Shelf.shared.zip(grid.chosen) }),
            ],
            [
                ("В Finder", { NSWorkspace.shared.activateFileViewerSelecting(grid.chosen) }),
                ("Убрать", { Shelf.shared.remove(grid.chosen) }),
            ],
        ]
        for row in rows {
            let width = (Theme.inner - CGFloat(row.count - 1) * 6) / CGFloat(row.count)
            let line = NSStackView(
                views: row.map { WideButton($0.0, width: width, onClick: $0.1) })
            line.spacing = 6
            actions.addArrangedSubview(line)
        }
        grid.onSelect = { [weak self] in self?.updateNote() }
        add(grid, note, actions)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func update(_: Monitor) {
        Shelf.shared.refresh()
        grid.update(Shelf.shared.items)
        note.isHidden = grid.items.isEmpty
        actions.isHidden = grid.items.isEmpty
        updateNote()
    }

    private func updateNote() {
        let hidden = grid.overflow > 0 ? ", ещё \(grid.overflow) не видно" : ""
        note.stringValue =
            grid.selected.isEmpty
            ? "Кнопки действуют на все файлы: \(grid.items.count)\(hidden)"
            : "Выбрано: \(grid.selected.count)"
    }
}
