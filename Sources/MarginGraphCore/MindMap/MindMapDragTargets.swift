import Foundation
import CoreGraphics
import SwiftUI

/// Built once at gesture start; pointer movement only performs rectangle lookups.
public struct MindMapDragTargets {
    public let excludedIDs: Set<UUID>
    private let candidates: [(UUID, CGRect)]

    public init(draggedID: UUID, cards: [NoteCard], frames: [UUID: CGRect], visible: Set<UUID>) {
        let children = Dictionary(grouping: cards, by: \.groupNoteId)
        var excluded: Set<UUID> = [draggedID]
        var queue = [draggedID]
        var cursor = 0
        while cursor < queue.count {
            let id = queue[cursor]
            cursor += 1
            for child in children[id] ?? [] where excluded.insert(child.id).inserted { queue.append(child.id) }
        }
        excludedIDs = excluded
        candidates = cards.reversed().compactMap { card in
            guard visible.contains(card.id), !excluded.contains(card.id), let frame = frames[card.id] else { return nil }
            return (card.id, frame)
        }
    }

    public func target(at point: CGPoint) -> UUID? {
        candidates.first { $0.1.contains(point) }?.0
    }
}

extension MindMapDragTargets {
    /// Pack only the destination column and the column the branch left.
    static func rootPositions(moving card: NoteCard, center: CGPoint, width: CGFloat,
                              cards: [NoteCard], frames staticFrames: [UUID: CGRect])
        -> [(id: UUID, position: CGPoint)] {
        let rootCards = cards.filter { $0.groupNoteId == nil }
        let childrenByParent = Dictionary(grouping: cards.filter { $0.groupNoteId != nil }, by: { $0.groupNoteId! })
        func subtreeMaxX(_ rootID: UUID, initialMax: CGFloat) -> CGFloat {
            var maxVal = initialMax
            var q = [rootID]
            var visited: Set<UUID> = [rootID]
            while !q.isEmpty {
                let p = q.removeFirst()
                if let kids = childrenByParent[p] {
                    for k in kids where !visited.contains(k.id) {
                        visited.insert(k.id)
                        if let kf = staticFrames[k.id] {
                            maxVal = max(maxVal, kf.maxX)
                        }
                        q.append(k.id)
                    }
                }
            }
            return maxVal
        }

        var colMap: [(baseX: CGFloat, maxX: CGFloat, cards: [NoteCard])] = []

        for r in rootCards.sorted(by: { (staticFrames[$0.id]?.minX ?? 0) < (staticFrames[$1.id]?.minX ?? 0) }) {
            guard let f = staticFrames[r.id] else { continue }
            let branchMaxX = subtreeMaxX(r.id, initialMax: f.maxX)
            if let idx = colMap.firstIndex(where: { abs($0.baseX - f.minX) < 140 }) {
                colMap[idx].cards.append(r)
                colMap[idx].baseX = min(colMap[idx].baseX, f.minX)
                colMap[idx].maxX = max(colMap[idx].maxX, branchMaxX)
            } else {
                colMap.append((baseX: f.minX, maxX: branchMaxX, cards: [r]))
            }
        }
        colMap.sort(by: { $0.baseX < $1.baseX })

        let targetColIdx: Int
        let targetBaseX: CGFloat

        if colMap.isEmpty {
            targetColIdx = 0
            targetBaseX = 40.0
        } else if let last = colMap.last, center.x > last.maxX + 40 {
            // Dragged beyond rightmost column: Create new column!
            targetColIdx = colMap.count
            targetBaseX = last.maxX + 80.0
        } else {
            var bestIdx = 0
            var minDiff = CGFloat.greatestFiniteMagnitude
            for (i, col) in colMap.enumerated() {
                let colCenterX = col.baseX + width / 2.0
                let diff = abs(center.x - colCenterX)
                if diff < minDiff {
                    minDiff = diff
                    bestIdx = i
                }
            }
            targetColIdx = bestIdx
            targetBaseX = colMap[bestIdx].baseX
        }

        // Build ordered list of cards in target column
        var targetColumnCards: [NoteCard] = []
        if targetColIdx < colMap.count {
            targetColumnCards = colMap[targetColIdx].cards.filter { $0.id != card.id }
            targetColumnCards.sort(by: { (staticFrames[$0.id]?.minY ?? 0) < (staticFrames[$1.id]?.minY ?? 0) })
        }

        // Find insertion index in target column
        var insertIdx = targetColumnCards.count
        for (i, c) in targetColumnCards.enumerated() {
            if let f = staticFrames[c.id], center.y < f.midY {
                insertIdx = i
                break
            }
        }

        targetColumnCards.insert(card, at: insertIdx)

        var batchUpdates: [(id: UUID, position: CGPoint)] = []
        var curY: CGFloat = 40.0
        for c in targetColumnCards {
            let cardH = TreeLayout.estimatedCardHeight(for: c, width: 220)
            batchUpdates.append((id: c.id, position: CGPoint(x: targetBaseX, y: curY)))
            curY += cardH + 56.0
        }

        // If card was moved from another column, re-pack that source column as well
        if let srcColIdx = colMap.firstIndex(where: { $0.cards.contains(where: { $0.id == card.id }) }),
           srcColIdx != targetColIdx {
            let srcBaseX = colMap[srcColIdx].baseX
            let remainingSrcCards = colMap[srcColIdx].cards.filter { $0.id != card.id }
                .sorted(by: { (staticFrames[$0.id]?.minY ?? 0) < (staticFrames[$1.id]?.minY ?? 0) })
            var srcY: CGFloat = 40.0
            for sc in remainingSrcCards {
                let scH = TreeLayout.estimatedCardHeight(for: sc, width: 220)
                batchUpdates.append((id: sc.id, position: CGPoint(x: srcBaseX, y: srcY)))
                srcY += scH + 56.0
            }
        }

        return batchUpdates
    }
}

/// A card's center accepts children. The two edges insert beside it.
/// Empty paper uses the same top-level column packing as the Mac canvas.
public enum MapDrop: Equatable, Sendable {
    case child(UUID)
    case beside(UUID, after: Bool)
    case root(CGPoint)
}

extension MindMapDragTargets {
    func drop(at point: CGPoint, frames: [UUID: CGRect], scale: CGFloat) -> MapDrop? {
        // An invalid target must never fall through to a top-level move.
        if excludedIDs.contains(where: { frames[$0]?.contains(point) == true }) { return nil }
        if let id = target(at: point), let frame = frames[id] {
            let edge = min(frame.height * 0.24, 14 / scale)
            if point.y < frame.minY + edge { return .beside(id, after: false) }
            if point.y > frame.maxY - edge { return .beside(id, after: true) }
            return .child(id)
        }
        // Extend narrow insertion targets into the gap between cards.
        if let nearest = candidates.lazy.filter({ _, r in
            point.x >= r.minX && point.x <= r.maxX &&
                min(abs(point.y - r.minY), abs(point.y - r.maxY)) <= min(24, 18 / scale)
        }).min(by: {
            min(abs($0.1.minY - point.y), abs($0.1.maxY - point.y)) <
                min(abs($1.1.minY - point.y), abs($1.1.maxY - point.y))
        }) {
            return .beside(nearest.0, after: point.y > nearest.1.midY)
        }
        return .root(point)
    }
}

struct MapChildBanner: View {
    var body: some View {
        Text("Become child")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 3.5)
                    .fill(Color(red: 0.95, green: 0.20, blue: 0.20))
                    .shadow(color: Color.black.opacity(0.35), radius: 4, y: 2)
            )
    }
}

struct MapFoldSymbol: View {
    let accentColor: Color
    let isFolded: Bool
    let scale: CGFloat

    var body: some View {
        let buttonDiameter: CGFloat = max(13.0, 15.0 * scale)
        ZStack {
            Circle()
                .fill(Color.white)
                .frame(width: buttonDiameter, height: buttonDiameter)
            Circle()
                .stroke(accentColor, lineWidth: max(1.2, 1.5 * scale))
                .frame(width: buttonDiameter, height: buttonDiameter)

            // Minus "-" horizontal line
            Rectangle()
                .fill(accentColor)
                .frame(width: max(5.0, 7.0 * scale), height: max(1.2, 1.5 * scale))

            // Plus "+" vertical line if folded
            if isFolded {
                Rectangle()
                    .fill(accentColor)
                    .frame(width: max(1.2, 1.5 * scale), height: max(5.0, 7.0 * scale))
            }
        }
    }
}
