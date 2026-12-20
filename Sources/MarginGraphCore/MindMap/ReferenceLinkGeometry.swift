import CoreGraphics
import Foundation
import SwiftUI

public enum ReferenceLinkGeometry {
    public struct Geometry {
        public let path: CGPath
        public let arrow: CGPath

        let stroke: CardLink.Stroke?
        let label: String
        let pill: CGRect?

        func draw(in context: GraphicsContext, scale: CGFloat) {
            let tint: Color = stroke == nil && label.isEmpty ? .gray : MarginNoteTheme.Toolbar.selection
            let dash: [CGFloat] = stroke == .solid ? [] : [6 / scale, 4 / scale]
            context.stroke(Path(path), with: .color(tint.opacity(stroke == nil ? 0.32 : 0.74)),
                           style: StrokeStyle(lineWidth: 1.5 / scale, dash: dash))
            context.fill(Path(arrow), with: .color(tint.opacity(0.85)))
            guard let pill, scale >= 0.5 else { return }
            let center = CGPoint(x: pill.midX, y: pill.midY)
            let size = 12 / min(1.3, scale)
            let text = context.resolve(Text(label).font(.system(size: size, weight: .medium)).foregroundColor(.primary))
            let measured = text.measure(in: CGSize(width: pill.width, height: pill.height))
            let rect = CGRect(x: center.x - min(pill.width, measured.width + size) / 2, y: center.y - size,
                              width: min(pill.width, measured.width + size), height: size * 2)
            let shape = Path(roundedRect: rect, cornerRadius: size)
            context.fill(shape, with: .style(.background))
            context.stroke(shape, with: .color(tint.opacity(0.65)), lineWidth: 1 / scale)
            var clipped = context
            clipped.clip(to: shape)
            clipped.draw(text, at: center)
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
            if link.isBidirectional || link.stroke != nil || link.label?.isEmpty == false {
                twoWay.insert(pair)
                guard link.isBidirectional else { return true }
                twoWay.insert(Pair(link.targetCardId, link.sourceCardId))
                return true
            }
            return !textPairs.contains(pair)
        }
        // Inline link descriptions already appear inside the card.
        return visible + text.compactMap { item in
            guard !twoWay.contains(Pair(item.sourceCardId, item.targetCardId)) else { return nil }
            var edge = item
            edge.label = nil
            return edge
        }
    }

    static func paths(links: [CardLink], frames: [UUID: CGRect]) -> [UUID: Geometry] {
        let visible = links.filter { frames[$0.sourceCardId] != nil && frames[$0.targetCardId] != nil }
        guard !visible.isEmpty else { return [:] }
        var occupied = Array(frames.values)
        var paths: [UUID: Geometry] = [:]
        for link in visible {
            let geometry = make(link: link, links: visible, occupied: occupied, frameFor: { frames[$0] })
            paths[link.id] = geometry
            if let pill = geometry?.pill { occupied.append(pill) }
        }
        return paths
    }

    /// Separate collinear overlapping references while preserving center endpoints.
    public static func make(link: CardLink, links: [CardLink], frames: [UUID: CGRect]) -> Geometry? {
        make(link: link, links: links, occupied: Array(frames.values), frameFor: { frames[$0] })
    }

    static func make(link: CardLink, links: [CardLink], occupied: [CGRect] = [], frameFor: (UUID) -> CGRect?) -> Geometry? {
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
        let label = (link.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let display = label.count > 24 ? String(label.prefix(23)) + "…" : label
        var bend = offset == 0 && (link.stroke != nil || !display.isEmpty) ? min(52, length / 5) : offset
        var pill: CGRect?
        // Reserve the maximum painted extent at half zoom. Move the curve
        // itself to the free lane so the pill always sits on its reference.
        if !display.isEmpty && !occupied.isEmpty {
            let width = CGFloat(display.reduce(0) { $0 + ($1.isASCII ? 15 : 25) }) + 30
            for step in 0..<32 {
                let delta = CGFloat(step / 2) * 30 + abs(bend)
                let candidate = (step.isMultiple(of: 2) == (bend >= 0)) ? delta : -delta
                let box = CGRect(x: start.x + dx / 2 + nx * candidate - width / 2,
                                 y: start.y + dy / 2 + ny * candidate - 25, width: width, height: 50)
                guard !occupied.contains(where: { $0.intersects(box.insetBy(dx: -4, dy: -4)) }) else { continue }
                bend = candidate
                pill = box
                break
            }
        }
        let control = CGPoint(x: start.x + dx / 2 + 2 * nx * bend, y: start.y + dy / 2 + 2 * ny * bend)
        let path = CGMutablePath()
        path.move(to: start)
        path.addQuadCurve(to: end, control: control)
        func point(_ t: CGFloat) -> CGPoint {
            let h = 4 * t * (1 - t) * bend
            return CGPoint(x: start.x + dx * t + nx * h, y: start.y + dy * t + ny * h)
        }
        let samples = bend == 0 ? [start, end] : (0...32).map { point(CGFloat($0) / 32) }
        let arrow = CGMutablePath()
        addArrow(to: arrow, toward: target, points: samples.reversed())
        if link.isBidirectional { addArrow(to: arrow, toward: source, points: samples) }
        return Geometry(path: path, arrow: arrow, stroke: link.stroke, label: display, pill: pill)
    }

    // Follow the curve to the first sample outside the card.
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
