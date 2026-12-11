import Foundation

public enum MindMapKeyboard {
    public enum ArrowDirection: Sendable {
        case up, down, left, right
    }

    nonisolated public static func nextCardID(
        from currentID: UUID,
        direction: ArrowDirection,
        cards: [NoteCard],
        frames: [UUID: CGRect],
        visibleCardIDs: Set<UUID>
    ) -> UUID? {
        guard let currentFrame = frames[currentID],
              let currentCard = cards.first(where: { $0.id == currentID }) else {
            return nil
        }

        let visibleCards = cards.filter { visibleCardIDs.contains($0.id) && frames[$0.id] != nil }

        switch direction {
        case .right:
            let children = visibleCards
                .filter { $0.groupNoteId == currentID }
                .sorted { (frames[$0.id]?.minY ?? 0) < (frames[$1.id]?.minY ?? 0) }
            if let firstChild = children.first {
                return firstChild.id
            }
            let rightCandidates = visibleCards.filter {
                guard let f = frames[$0.id], $0.id != currentID else { return false }
                return f.midX > currentFrame.midX + 20
            }
            return rightCandidates.min(by: { a, b in
                let fa = frames[a.id]!
                let fb = frames[b.id]!
                let distA = (fa.midX - currentFrame.midX) + abs(fa.midY - currentFrame.midY) * 2.0
                let distB = (fb.midX - currentFrame.midX) + abs(fb.midY - currentFrame.midY) * 2.0
                return distA < distB
            })?.id

        case .left:
            if let parentID = currentCard.groupNoteId, visibleCardIDs.contains(parentID) {
                return parentID
            }
            let leftCandidates = visibleCards.filter {
                guard let f = frames[$0.id], $0.id != currentID else { return false }
                return f.midX < currentFrame.midX - 20
            }
            return leftCandidates.min(by: { a, b in
                let fa = frames[a.id]!
                let fb = frames[b.id]!
                let distA = (currentFrame.midX - fa.midX) + abs(fa.midY - currentFrame.midY) * 2.0
                let distB = (currentFrame.midX - fb.midX) + abs(fb.midY - currentFrame.midY) * 2.0
                return distA < distB
            })?.id

        case .down:
            let siblings = visibleCards
                .filter { $0.groupNoteId == currentCard.groupNoteId }
                .sorted { (frames[$0.id]?.midY ?? 0) < (frames[$1.id]?.midY ?? 0) }
            if let idx = siblings.firstIndex(where: { $0.id == currentID }), idx + 1 < siblings.count {
                return siblings[idx + 1].id
            }
            let belowCandidates = visibleCards.filter {
                guard let f = frames[$0.id], $0.id != currentID else { return false }
                return f.midY > currentFrame.midY + 5
            }
            return belowCandidates.min(by: { a, b in
                let fa = frames[a.id]!
                let fb = frames[b.id]!
                let distA = abs(fa.midX - currentFrame.midX) * 1.5 + (fa.midY - currentFrame.midY)
                let distB = abs(fb.midX - currentFrame.midX) * 1.5 + (fb.midY - currentFrame.midY)
                return distA < distB
            })?.id

        case .up:
            let siblings = visibleCards
                .filter { $0.groupNoteId == currentCard.groupNoteId }
                .sorted { (frames[$0.id]?.midY ?? 0) < (frames[$1.id]?.midY ?? 0) }
            if let idx = siblings.firstIndex(where: { $0.id == currentID }), idx > 0 {
                return siblings[idx - 1].id
            }
            let aboveCandidates = visibleCards.filter {
                guard let f = frames[$0.id], $0.id != currentID else { return false }
                return f.midY < currentFrame.midY - 5
            }
            return aboveCandidates.min(by: { a, b in
                let fa = frames[a.id]!
                let fb = frames[b.id]!
                let distA = abs(fa.midX - currentFrame.midX) * 1.5 + (currentFrame.midY - fa.midY)
                let distB = abs(fb.midX - currentFrame.midX) * 1.5 + (currentFrame.midY - fb.midY)
                return distA < distB
            })?.id
        }
    }
}
