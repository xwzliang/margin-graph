import CoreGraphics
import Foundation
import SwiftUI

public enum ReferenceLinkGeometry {
    public struct Geometry {
        public let path: CGPath
        public let arrow: CGPath

        func draw(in context: GraphicsContext, scale: CGFloat) {
            context.stroke(Path(path), with: .color(.gray.opacity(0.20)),
                           style: StrokeStyle(lineWidth: 1.2 / scale, dash: [6 / scale, 4 / scale]))
            context.fill(Path(arrow), with: .color(.gray.opacity(0.40)))
        }
    }

    /// Text links stay visible when a selection or a dense notebook limits explicit references.
    static func displayed(explicit: [CardLink], text: [CardLink], selected: UUID?) -> [CardLink] {
        struct Pair: Hashable {
            let source: UUID
            let target: UUID
            init(_ source: UUID, _ target: UUID) { self.source = source; self.target = target }
        }
        let eligible = selected.map { id in explicit.filter { $0.sourceCardId == id || $0.targetCardId == id } }
            ?? (explicit.count <= 15 ? explicit : [])
        let textPairs = Set(text.map { Pair($0.sourceCardId, $0.targetCardId) })
        var twoWay = Set<Pair>()
        let visible = eligible.filter { link in
            let pair = Pair(link.sourceCardId, link.targetCardId)
            if link.isBidirectional {
                twoWay.insert(pair)
                twoWay.insert(Pair(link.targetCardId, link.sourceCardId))
                return true
            }
            return !textPairs.contains(pair)
        }
        return visible + text.filter { !twoWay.contains(Pair($0.sourceCardId, $0.targetCardId)) }
    }

    static func paths(links: [CardLink], frames: [UUID: CGRect]) -> [UUID: Geometry] {
        let visible = links.filter { frames[$0.sourceCardId] != nil && frames[$0.targetCardId] != nil }
        return visible.reduce(into: [:]) { paths, link in
            paths[link.id] = make(link: link, links: visible, frames: frames)
        }
    }

    /// Separate collinear overlapping references while preserving center endpoints.
    public static func make(link: CardLink, links: [CardLink], frames: [UUID: CGRect]) -> Geometry? {
        make(link: link, links: links, frameFor: { frames[$0] })
    }

    static func make(link: CardLink, links: [CardLink], frameFor: (UUID) -> CGRect?) -> Geometry? {
        guard let source = frameFor(link.sourceCardId), let target = frameFor(link.targetCardId) else { return nil }
        let start = CGPoint(x: source.midX, y: source.midY)
        let end = CGPoint(x: target.midX, y: target.midY)
        let dx = end.x - start.x, dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 1 else { return nil }
        // Canonical direction makes reciprocal links share the same lane ordering.
        let sign: CGFloat = dx < 0 || (abs(dx) < 0.001 && dy < 0) ? -1 : 1
        let ux = dx / length * sign, uy = dy / length * sign
        let nx = -uy, ny = ux
        let originProjection = start.x * ux + start.y * uy
        let endProjection = end.x * ux + end.y * uy
        let low = min(originProjection, endProjection), high = max(originProjection, endProjection)
        let peers = links.filter { other in
            guard let a = frameFor(other.sourceCardId), let b = frameFor(other.targetCardId) else { return false }
            let ac = CGPoint(x: a.midX, y: a.midY), bc = CGPoint(x: b.midX, y: b.midY)
            let al = hypot(bc.x - ac.x, bc.y - ac.y)
            guard al > 1 else { return false }
            let parallel = abs((bc.x - ac.x) * nx + (bc.y - ac.y) * ny) / al < 0.01
            let distance = abs((ac.x - start.x) * nx + (ac.y - start.y) * ny)
            let ap = ac.x * ux + ac.y * uy, bp = bc.x * ux + bc.y * uy
            return parallel && distance < 3 && min(high, max(ap, bp)) - max(low, min(ap, bp)) > 10
        }.sorted { $0.id.uuidString < $1.id.uuidString }
        let lane = peers.firstIndex(where: { $0.id == link.id }) ?? 0
        let offset = peers.count > 1 ? (CGFloat(lane) - CGFloat(peers.count - 1) / 2) * 10 : 0
        let shift = CGPoint(x: nx * offset, y: ny * offset)
        let lead = min(length / 3, 30 + abs(offset))
        let direction = CGPoint(x: dx / length, y: dy / length)
        let a = CGPoint(x: start.x + direction.x * lead + shift.x, y: start.y + direction.y * lead + shift.y)
        let b = CGPoint(x: end.x - direction.x * lead + shift.x, y: end.y - direction.y * lead + shift.y)
        let path = CGMutablePath()
        path.move(to: start)
        path.addLine(to: a)
        path.addLine(to: b)
        path.addLine(to: end)

        let arrow = CGMutablePath()
        addArrow(to: arrow, toward: target, points: [end, b, a, start])
        if link.isBidirectional {
            addArrow(to: arrow, toward: source, points: [start, a, b, end])
        }
        return Geometry(path: path, arrow: arrow)
    }

    // Follow the routed lane out of the card. On wide cards its final
    // bend can be hidden, so the arrow belongs on the preceding segment.
    private static func addArrow(to arrow: CGMutablePath, toward card: CGRect, points: [CGPoint]) {
        var clearance: CGFloat = 7
        var crossedEdge = false
        for (inside, outside) in zip(points, points.dropFirst()) {
            guard !card.contains(outside) else { continue }
            let dx = outside.x - inside.x, dy = outside.y - inside.y
            let length = hypot(dx, dy)
            guard length > 0 else { continue }
            let ux = dx / length, uy = dy / length
            let xEdge = ux >= 0 ? card.maxX : card.minX
            let yEdge = uy >= 0 ? card.maxY : card.minY
            let boundary = min(ux == 0 ? .infinity : (xEdge - inside.x) / ux,
                               uy == 0 ? .infinity : (yEdge - inside.y) / uy)
            let exit = crossedEdge ? 0 : max(0, min(length, boundary))
            crossedEdge = true
            if length - exit < clearance && outside != points.last {
                clearance -= length - exit
                continue
            }
            let inset = min(length, exit + clearance)
            let tip = CGPoint(x: inside.x + ux * inset, y: inside.y + uy * inset)
            arrow.move(to: tip)
            arrow.addLine(to: CGPoint(x: tip.x + ux * 9 - uy * 4, y: tip.y + uy * 9 + ux * 4))
            arrow.addLine(to: CGPoint(x: tip.x + ux * 9 + uy * 4, y: tip.y + uy * 9 - ux * 4))
            arrow.closeSubpath()
            return
        }
    }
}
