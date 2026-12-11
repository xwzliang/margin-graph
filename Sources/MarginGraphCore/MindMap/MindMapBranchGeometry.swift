import CoreGraphics
import Foundation
import SwiftUI

/// Resting branch paths are independent of viewport motion. Only incident paths
/// need rebuilding while a card is moving.
public struct MindMapBranchGeometry {
    public let sourceID: UUID
    public let targetID: UUID?
    public let colorIndex: Int
    public let path: CGPath

    struct Node: Equatable {
        let id: UUID
        let parent: UUID?
        let color: Int
        let foldedBranch: Bool

        init(_ card: NoteCard, parents: Set<UUID>) {
            id = card.id
            parent = card.groupNoteId
            color = card.colorIndex
            foldedBranch = card.isFolded && parents.contains(card.id)
        }
    }

    static func foldCenter(_ frame: CGRect) -> CGPoint {
        CGPoint(x: frame.maxX + 14, y: frame.midY)
    }

    public func intersects(_ viewport: CGRect) -> Bool {
        // Expand zero-height horizontal stems and allow for the stroke.
        path.boundingBoxOfPath.insetBy(dx: -4, dy: -4).intersects(viewport)
    }

    func draw(in context: GraphicsContext, scale: CGFloat, dimmed: Bool) {
        let accent = MarginNoteTheme.cardColors(for: colorIndex).accent
        context.stroke(Path(path), with: .color(dimmed ? accent.opacity(0.18) : accent),
                       style: StrokeStyle(lineWidth: 1.8 / scale, lineCap: .round))
    }

    private static func stem(_ source: CGRect) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: source.maxX, y: source.midY))
        path.addLine(to: foldCenter(source))
        return path
    }

    public func moving(frames: [UUID: CGRect]) -> Self {
        moving(frameFor: { frames[$0] })
    }

    func moving(frameFor: (UUID) -> CGRect?) -> Self {
        guard let source = frameFor(sourceID) else { return self }
        let updated: CGPath
        if let targetID {
            guard let target = frameFor(targetID) else { return self }
            updated = TreeLayout.connectorPath(from: source, to: target)
        } else {
            updated = Self.stem(source)
        }
        return Self(sourceID: sourceID, targetID: targetID, colorIndex: colorIndex, path: updated)
    }

    public static func build(cards: [NoteCard], frames: [UUID: CGRect], visible: Set<UUID>) -> [Self] {
        let parents = Set(cards.compactMap(\.groupNoteId))
        let nodes = cards.filter { visible.contains($0.id) }.map { Node($0, parents: parents) }
        return build(nodes: nodes, frames: frames)
    }

    static func build(nodes: [Node], frames: [UUID: CGRect]) -> [Self] {
        let colors = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0.color) })
        var result: [Self] = []
        for node in nodes {
            guard let frame = frames[node.id] else { continue }
            if let parent = node.parent, let color = colors[parent], let parentFrame = frames[parent] {
                result.append(Self(sourceID: parent, targetID: node.id, colorIndex: color,
                                   path: TreeLayout.connectorPath(from: parentFrame, to: frame)))
            }
            if node.foldedBranch {
                result.append(Self(sourceID: node.id, targetID: nil, colorIndex: node.color, path: stem(frame)))
            }
        }
        return result
    }
}
