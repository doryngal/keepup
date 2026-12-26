import AppKit

/// Everything KeepUp shows in the menu bar, drawn as one template image.
enum StatusImage {
    private struct Block {
        var width: CGFloat
        var draw: (CGFloat) -> Void
    }
    private static let height: CGFloat = 22

    static func make(_ m: Monitor, awake: Bool) -> NSImage {
        let blocks = MenuItem.allCases.filter { Prefs.menu.contains($0.rawValue) }
            .compactMap { block($0, m) }
        let symbol = NSImage(
            systemSymbolName: awake ? "cup.and.saucer.fill" : "moon.zzz",
            accessibilityDescription: nil)!
        let iconWidth: CGFloat = 18
        let width = iconWidth + blocks.reduce(0) { $0 + $1.width + 7 }
        let image = NSImage(size: NSSize(width: width, height: height), flipped: true) { _ in
            let scale = min(17 / symbol.size.width, 15 / symbol.size.height)
            let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
            symbol.draw(
                in: NSRect(
                    x: (iconWidth - size.width) / 2, y: (height - size.height) / 2,
                    width: size.width, height: size.height),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            var x = iconWidth + 7
            for block in blocks {
                block.draw(x)
                x += block.width + 7
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func block(_ item: MenuItem, _ m: Monitor) -> Block? {
        let s = m.now
        switch item {
        case .cpu: return metric("ЦП", Format.percent(s.cpu), m.history["cpu"])
        case .gpu: return s.gpu.flatMap { metric("ГП", Format.percent($0), m.history["gpu"]) }
        case .memory: return metric("ОЗУ", Format.percent(s.ram), m.history["ram"])
        case .disk:
            return s.volumes.first.flatMap {
                metric("ДИСК", Format.percent(1 - $0.free / $0.total), nil)
            }
        case .temperature:
            return s.cpuTemperature.flatMap { metric("ТЕМП", "\(Int($0.rounded()))°", nil) }
        case .fan: return s.fans.first.flatMap { metric("ВЕНТ", "\(Int($0.rpm))", nil) }
        case .power:
            return s.power.system.flatMap { metric("ВТ", String(format: "%.1f", $0), nil) }
        case .battery: return s.battery.flatMap { metric("БАТ", "\($0.level)%", nil) }
        case .network:
            return Block(width: 38) { x in
                for (y, text) in [
                    (0.5, "↑ " + Format.short(s.netOut)), (10.5, "↓ " + Format.short(s.netIn)),
                ] {
                    draw(
                        text, in: NSRect(x: x, y: y, width: 38, height: 11), size: 9,
                        weight: .medium, color: .black)
                }
            }
        }
    }

    private static func metric(_ title: String, _ value: String, _ graph: [Double]?) -> Block {
        let graph = Prefs.graphs ? graph : nil
        let text: CGFloat = 31
        return Block(width: graph == nil ? text : text + 28) { x in
            draw(
                title, in: NSRect(x: x, y: 1, width: text, height: 9), size: 7, weight: .semibold,
                color: .black)
            draw(
                value, in: NSRect(x: x, y: 8.5, width: text + 4, height: 14), size: 11,
                weight: .medium, color: .black)
            if let graph {
                drawGraph(
                    graph.suffix(30).map { $0 },
                    in: NSRect(x: x + text - 26, y: 4, width: 52, height: 14), maximum: 1,
                    color: .black)
            }
        }
    }
}
