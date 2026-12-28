import Foundation

/// Position from 0 to 1, the origin is the lower left corner of the trackpad.
struct Finger: Equatable {
    var id: Int32
    var x: Double
    var y: Double
}

/// Borders of the trackpad one finger can slide along. The lower one is left out: thumbs rest there.
enum Edge: String, CaseIterable {
    case left, right, top

    private static let depth = 0.055

    init?(_ finger: Finger) {
        if finger.x < Edge.depth {
            self = .left
        } else if finger.x > 1 - Edge.depth {
            self = .right
        } else if finger.y > 1 - Edge.depth * GestureRecognizer.aspect {
            self = .top
        } else {
            return nil
        }
    }
}

enum Tap: String, CaseIterable {
    case three, four, topLeft, topRight, bottomLeft, bottomRight

    init?(corner finger: Finger) {
        guard finger.x < 0.14 || finger.x > 0.86, finger.y < 0.2 || finger.y > 0.8 else {
            return nil
        }
        let left = finger.x < 0.5
        self = finger.y > 0.5 ? (left ? .topLeft : .topRight) : (left ? .bottomLeft : .bottomRight)
    }
}

/// Turns frames of one trackpad into gestures. Distances are measured in trackpad heights.
final class GestureRecognizer {
    enum Event: Equatable {
        /// A finger landed on an edge, a slide may follow.
        case touched
        case began(Edge)
        case moved(Edge, Double)
        case ended
        case tapped(Tap)
    }

    static let aspect = 1.64
    private static let slideStart = 0.06
    private static let tapDistance = 0.04
    private static let tapTime = 0.3
    private static let doubleTapPause = 0.35

    private enum Phase {
        case idle, tap, ignored
        case edge(Edge, Finger)
        case sliding(Edge, Finger)
    }
    private var phase = Phase.idle
    private var began = 0.0
    private var starts: [Int32: Finger] = [:]
    private var first: Finger?
    private var most = 0
    private var travelled = 0.0
    private var lastTap: (corner: Tap, time: Double)?

    /// `isBusy` tells that the user is typing or pressing the button: such a touch is no gesture.
    func process(_ fingers: [Finger], time: Double, isBusy: () -> Bool) -> Event? {
        guard let finger = fingers.first else { return lift(time) }
        if case .idle = phase {
            began = time
            starts = [:]
            first = finger
            most = 0
            travelled = 0
            let edge = fingers.count == 1 ? Edge(finger) : nil
            phase = isBusy() ? .ignored : edge.map { .edge($0, finger) } ?? .tap
            track(fingers)
            if case .edge = phase { return .touched }
            return nil
        }
        track(fingers)
        switch phase {
        case .idle, .ignored:
            return nil
        case .tap:
            if travelled > GestureRecognizer.tapDistance || isBusy() { phase = .ignored }
            return nil
        case .edge(let edge, let start):
            if isBusy() {
                phase = .ignored
            } else if fingers.count > 1 {
                phase = .tap
            } else {
                let x = abs(finger.x - start.x) * GestureRecognizer.aspect
                let y = abs(finger.y - start.y)
                let (along, across) = edge == .top ? (x, y) : (y, x)
                guard max(along, across) > GestureRecognizer.slideStart else { return nil }
                guard along > 2 * across else {
                    phase = .ignored
                    return nil
                }
                phase = .sliding(edge, finger)
                return .began(edge)
            }
            return nil
        case .sliding(let edge, let last):
            guard fingers.count == 1, finger.id == last.id else {
                phase = .ignored
                return .ended
            }
            phase = .sliding(edge, finger)
            let step = edge == .top ? finger.x - last.x : finger.y - last.y
            return step == 0 ? nil : .moved(edge, step)
        }
    }

    private func track(_ fingers: [Finger]) {
        most = max(most, fingers.count)
        for finger in fingers {
            guard let start = starts[finger.id] else {
                starts[finger.id] = finger
                continue
            }
            travelled = max(
                travelled,
                hypot((finger.x - start.x) * GestureRecognizer.aspect, finger.y - start.y))
        }
    }

    private func lift(_ time: Double) -> Event? {
        defer { phase = .idle }
        switch phase {
        case .idle, .ignored: return nil
        case .sliding: return .ended
        case .tap, .edge: break
        }
        guard time - began <= GestureRecognizer.tapTime,
            travelled <= GestureRecognizer.tapDistance
        else { return nil }
        if most == 3 { return .tapped(.three) }
        if most == 4 { return .tapped(.four) }
        guard most == 1, let corner = first.flatMap(Tap.init(corner:)) else { return nil }
        if let lastTap, lastTap.corner == corner,
            began - lastTap.time <= GestureRecognizer.doubleTapPause
        {
            self.lastTap = nil
            return .tapped(corner)
        }
        lastTap = (corner, time)
        return nil
    }
}
