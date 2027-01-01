import Foundation
import CoreGraphics
import os

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

enum MapCardMetrics {
    static let side: CGFloat = 9
    static let vertical: CGFloat = 8
    static let gap: CGFloat = 6
    static let title: CGFloat = 13
    static let text: CGFloat = 11.5
}

public struct TreeLayoutConfiguration: Sendable {
    public var nodeSize: CGSize
    public var horizontalSpacing: CGFloat
    public var verticalSpacing: CGFloat

    public init(
        nodeSize: CGSize = CGSize(width: 220, height: 120),
        horizontalSpacing: CGFloat = 80,
        verticalSpacing: CGFloat = 56
    ) {
        self.nodeSize = nodeSize
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
    }
}

public struct TreeLayoutResult {
    public var frames: [UUID: CGRect]
    public var visibleCardIDs: Set<UUID>

    public init(frames: [UUID: CGRect], visibleCardIDs: Set<UUID>) {
        self.frames = frames
        self.visibleCardIDs = visibleCardIDs
    }

    public func connectorPath(parentID: UUID, childID: UUID) -> CGPath? {
        guard let parent = frames[parentID], let child = frames[childID] else { return nil }
        return TreeLayout.connectorPath(from: parent, to: child)
    }

    public func relationPath(sourceID: UUID, targetID: UUID) -> CGPath? {
        guard let source = frames[sourceID], let target = frames[targetID] else { return nil }
        return TreeLayout.connectorPath(from: source, to: target)
    }
}

// A change to selection, pan, branch order or the action row doesn't change
// text metrics. Compare the actual inputs because imports and cloud merges
// can reuse both a UUID and its modification date.
final class CardHeightCache: Sendable {
    private struct Inputs: Equatable {
        let width: CGFloat
        let title, excerpt, notes: String
        let emphasis: [String]
        let comments: [RichNoteComment]?
        let video, image, tags: Bool
    }

    private final class Entry {
        let inputs: Inputs
        let height: CGFloat
        init(_ inputs: Inputs, _ height: CGFloat) {
            self.inputs = inputs
            self.height = height
        }
    }

    // NSCache is thread-safe. All entries are immutable once published.
    private nonisolated(unsafe) let entries = NSCache<NSUUID, Entry>()

    init() {
        entries.countLimit = 4096
        entries.totalCostLimit = 24 * 1024 * 1024
    }

    func height(_ card: NoteCard, width: CGFloat, measure: () -> CGFloat) -> CGFloat {
        let key = card.id as NSUUID
        let inputs = Inputs(width: width, title: card.title, excerpt: card.highlightText,
                            notes: card.notesText, emphasis: card.emphasisList, comments: card.richComments,
                            video: card.mediaType == "video" || card.videoStartTime != nil,
                            image: !(card.highlightPicHash ?? "").isEmpty, tags: !card.tags.isEmpty)
        if let saved = entries.object(forKey: key), saved.inputs == inputs { return saved.height }
        let height = measure()
        let text = inputs.title.utf8.count + inputs.excerpt.utf8.count + inputs.notes.utf8.count
        let rich = inputs.comments?.reduce(0) { $0 + $1.rtf.count + $1.text.utf8.count } ?? 0
        let cost = inputs.emphasis.reduce(text + rich) { $0 + $1.utf8.count }
        entries.setObject(Entry(inputs, height), forKey: key, cost: cost)
        return height
    }
}

public enum TreeLayout {
    private static let heights = CardHeightCache()

#if canImport(AppKit) || canImport(UIKit)
    #if canImport(AppKit)
    public typealias MeasurementFont = NSFont
    #else
    public typealias MeasurementFont = UIFont
    #endif

    public static func measureTextHeight(
        text: String,
        font: MeasurementFont,
        width: CGFloat,
        lineSpacing: CGFloat = 0,
        emphasis: [String] = []
    ) -> CGFloat {
        guard !text.isEmpty, width > 0 else { return 0 }
        let para = NSMutableParagraphStyle()
        if lineSpacing > 0 {
            para.lineSpacing = lineSpacing
        }
        let fontLineHeight = ceil(font.ascender - font.descender)
        if fontLineHeight > 0 {
            para.minimumLineHeight = fontLineHeight
        }
        let attr = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: font,
                .paragraphStyle: para
            ]
        )
        for phrase in emphasis {
            for match in ExcerptSegment.rangesOfPhrase(phrase, in: text) {
                attr.addAttribute(.font, value: MeasurementFont.systemFont(ofSize: font.pointSize, weight: .heavy),
                                  range: NSRange(match, in: text))
            }
        }
        let rect = attr.boundingRect(
            with: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
        )
        return ceil(rect.height)
    }
#endif

    private static func fallbackMeasureTextHeight(
        text: String,
        width: CGFloat,
        fontPointSize: CGFloat,
        lineSpacing: CGFloat
    ) -> CGFloat {
        guard !text.isEmpty, width > 0 else { return 0 }
        let charsPerLine = max(10, Int(width / (fontPointSize * 0.6)))
        let lines = text.components(separatedBy: "\n")
        var totalLines = 0
        for line in lines {
            if line.isEmpty {
                totalLines += 1
            } else {
                totalLines += max(1, (line.count + charsPerLine - 1) / charsPerLine)
            }
        }
        let lineHeight = fontPointSize * 1.25 + lineSpacing
        return ceil(CGFloat(totalLines) * lineHeight)
    }

    public static func estimatedCardHeight(for card: NoteCard, width: CGFloat = 220) -> CGFloat {
        let cardWidth = max(100, width)
        return heights.height(card, width: cardWidth) {
            measureCard(card, cardWidth: cardWidth)
        }
    }

    private static func measureCard(_ card: NoteCard, cardWidth: CGFloat) -> CGFloat {
        let isVideo = card.mediaType == "video" || card.videoStartTime != nil
        let hasExcerpt = !card.highlightText.isEmpty
        let hasNotes = !card.notesText.isEmpty
        let hasImage = !(card.highlightPicHash ?? "").isEmpty
        let hasTags = !card.tags.isEmpty

        // 1. Header calculation
        let headerHeight: CGFloat
        if !card.title.isEmpty {
            let availableTitleWidth = max(40, cardWidth - 28.0)
            #if canImport(AppKit) || canImport(UIKit)
            let titleFont = MeasurementFont.systemFont(ofSize: MapCardMetrics.title, weight: .semibold)
            let titleTextH = measureTextHeight(text: card.title, font: titleFont, width: availableTitleWidth)
            #else
            let titleTextH = fallbackMeasureTextHeight(text: card.title, width: availableTitleWidth, fontPointSize: 13, lineSpacing: 0)
            #endif
            headerHeight = titleTextH + 2 * MapCardMetrics.vertical
        } else if !hasExcerpt && !hasNotes {
            headerHeight = 30.0
        } else {
            // Minimal header with chevron only
            headerHeight = 20.0
        }

        // 2. Body calculation
        var bodyContentHeight: CGFloat = 0
        var bodyItemsCount = 0
        let availableTextWidth = max(40, cardWidth - 2 * MapCardMetrics.side)

        if isVideo {
            bodyContentHeight += 20.0
            bodyItemsCount += 1
        }

        #if canImport(UIKit)
        // Mobile reserves the image slot even on lookup failure. Desktop can
        // fall back to displaying the excerpt when its thumbnail is missing.
        let showsExcerpt = hasExcerpt && (!hasImage || isVideo)
        #else
        let showsExcerpt = hasExcerpt
        #endif
        if showsExcerpt {
            #if canImport(AppKit) || canImport(UIKit)
            let excerptFont = MeasurementFont.systemFont(ofSize: MapCardMetrics.text, weight: .regular)
            let excerptTextH = measureTextHeight(text: NoteTextLinks.displayText(card.highlightText), font: excerptFont, width: availableTextWidth, lineSpacing: 2, emphasis: card.emphasisList)
            #else
            let excerptTextH = fallbackMeasureTextHeight(text: NoteTextLinks.displayText(card.highlightText), width: availableTextWidth, fontPointSize: 11.5, lineSpacing: 2)
            #endif
            bodyContentHeight += excerptTextH
            bodyItemsCount += 1
        }

        if hasNotes {
            #if canImport(AppKit)
            let notesTextH: CGFloat
            if let comments = RichNoteComment.matching(card.richComments ?? [], in: card.notesText) {
                notesTextH = RichNoteCommentText.cardHeight(text: card.notesText, comments: comments, width: availableTextWidth)
            } else {
                let notesFont = NSFont.systemFont(ofSize: MapCardMetrics.text, weight: .bold)
                notesTextH = measureTextHeight(text: NoteTextLinks.displayText(card.notesText), font: notesFont, width: availableTextWidth, lineSpacing: 2)
            }
            #elseif canImport(UIKit)
            let notesFont = UIFont.systemFont(ofSize: MapCardMetrics.text, weight: .bold)
            let notesTextH = MobileNoteText.tableHeight(for: card, width: availableTextWidth)
                ?? measureTextHeight(text: NoteTextLinks.displayText(card.notesText), font: notesFont, width: availableTextWidth, lineSpacing: 2)
            #else
            let notesTextH = fallbackMeasureTextHeight(text: NoteTextLinks.displayText(card.notesText), width: availableTextWidth, fontPointSize: 11.5, lineSpacing: 2)
            #endif
            bodyContentHeight += notesTextH
            bodyItemsCount += 1
        }

        if hasImage {
            bodyContentHeight += 120.0
            bodyItemsCount += 1
        }

        if hasTags {
            bodyContentHeight += 20.0
            bodyItemsCount += 1
        }

        if bodyItemsCount > 1 {
            bodyContentHeight += CGFloat(bodyItemsCount - 1) * MapCardMetrics.gap
        }

        let bodyHeight: CGFloat = bodyItemsCount > 0 ? (bodyContentHeight + 2 * MapCardMetrics.vertical) : 0
        // Title-only cards render just the header. Reserving a minimum body height
        // moves connector midpoints below the visible card's center.
        if !card.title.isEmpty && bodyItemsCount == 0 {
            return headerHeight
        }
        let total = headerHeight + bodyHeight + 8.0
        if !card.title.isEmpty || hasExcerpt || hasNotes || hasImage || hasTags || isVideo {
            return max(70.0, total)
        } else {
            return max(56.0, total)
        }
    }

    static let preparationThreshold = 80
    private static let measurementWorkers = min(4, ProcessInfo.processInfo.activeProcessorCount)

    // Both readers can present the document while the first map warms its
    // text cache. Never send rich comments through a background RTF reader.
    static func prepareHeights(for cards: [NoteCard]) async {
        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<measurementWorkers {
                group.addTask(priority: .userInitiated) {
                    let width = TreeLayoutConfiguration().nodeSize.width
                    for index in stride(from: worker, to: cards.count, by: measurementWorkers) {
                        if Task.isCancelled { return }
                        let card = cards[index]
                        if card.richComments?.isEmpty != false {
                            _ = autoreleasepool { estimatedCardHeight(for: card, width: width) }
                        }
                    }
                }
            }
        }
    }

    // Plain text measurements are independent. Keep rich text and table
    // layout on the caller, and limit concurrent font/layout allocations.
    private static func cardHeights(_ cards: [NoteCard], width: CGFloat,
                                    extras: [UUID: CGFloat]) -> [UUID: CGFloat] {
        @Sendable func height(_ card: NoteCard) -> CGFloat {
            estimatedCardHeight(for: card, width: width) + (extras[card.id] ?? 0)
        }
        guard cards.count > preparationThreshold else {
            return Dictionary(uniqueKeysWithValues: cards.map { ($0.id, height($0)) })
        }
        let batches = OSAllocatedUnfairLock(initialState: [UUID: CGFloat]())
        let workers = measurementWorkers
        DispatchQueue.concurrentPerform(iterations: workers) { worker in
            var batch = [UUID: CGFloat]()
            for index in stride(from: worker, to: cards.count, by: workers) {
                let card = cards[index]
                guard card.richComments?.isEmpty != false else { continue }
                batch[card.id] = autoreleasepool { height(card) }
            }
            batches.withLock { [batch] in $0.merge(batch) { _, new in new } }
        }
        var result = batches.withLock { $0 }
        for card in cards where card.richComments?.isEmpty == false {
            result[card.id] = height(card)
        }
        return result
    }

    public static func layout(
        cards: [NoteCard],
        configuration: TreeLayoutConfiguration = TreeLayoutConfiguration(),
        extraHeights: [UUID: CGFloat] = [:]
    ) -> TreeLayoutResult {
        let children = Dictionary(grouping: cards, by: \.groupNoteId).mapValues { $0.sorted(by: cardOrder) }
        let roots = children[nil] ?? []
        let heights = cardHeights(cards, width: configuration.nodeSize.width, extras: extraHeights)
        var frames: [UUID: CGRect] = [:]
        var visible = Set<UUID>()
        var nextY: CGFloat = 40

        var currentColumnMaxX: CGFloat = 40.0

        @discardableResult
        func place(_ card: NoteCard, depth: Int, baseX: CGFloat) -> CGRect {
            let cardChildren = children[card.id] ?? []
            let x = baseX + CGFloat(depth) * (configuration.nodeSize.width + configuration.horizontalSpacing)
            let cardHeight = heights[card.id] ?? configuration.nodeSize.height
            let currentSize = CGSize(width: configuration.nodeSize.width, height: cardHeight)

            if card.isFolded || cardChildren.isEmpty {
                let frame = CGRect(origin: CGPoint(x: x, y: nextY), size: currentSize)
                frames[card.id] = frame
                visible.insert(card.id)
                currentColumnMaxX = max(currentColumnMaxX, frame.maxX)
                nextY += cardHeight + configuration.verticalSpacing
                return frame
            }

            let subtreeStartY = nextY
            var firstY: CGFloat?
            var lastY = subtreeStartY
            for child in cardChildren {
                lastY = place(child, depth: depth + 1, baseX: baseX).midY
                if firstY == nil { firstY = lastY }
            }
            let childCenterY = ((firstY ?? lastY) + lastY) / 2
            let originY = max(subtreeStartY, childCenterY - cardHeight / 2)
            let frame = CGRect(origin: CGPoint(x: x, y: originY), size: currentSize)
            frames[card.id] = frame
            visible.insert(card.id)
            currentColumnMaxX = max(currentColumnMaxX, frame.maxX)
            nextY = max(nextY, originY + cardHeight + configuration.verticalSpacing)
            return frame
        }

        // Measure each visible branch once for both area and column packing.
        func subtreeSize(_ card: NoteCard) -> CGSize {
            let height = heights[card.id] ?? configuration.nodeSize.height
            var size = CGSize(width: configuration.nodeSize.width, height: height)
            guard !card.isFolded, let branch = children[card.id] else { return size }
            var childrenHeight: CGFloat = 0
            var widest: CGFloat = 0
            for child in branch {
                let childSize = subtreeSize(child)
                childrenHeight += childSize.height + configuration.verticalSpacing
                widest = max(widest, childSize.width)
            }
            size.height = max(height, childrenHeight)
            size.width += configuration.horizontalSpacing + widest
            return size
        }
        var rootHeights = [UUID: CGFloat]()
        var contentArea: CGFloat = 0
        for root in roots {
            let size = subtreeSize(root)
            let height = size.height + configuration.verticalSpacing
            rootHeights[root.id] = height
            contentArea += height * (size.width + configuration.horizontalSpacing)
        }
        // Match the overview's 3:2 proportions without stretching cards or
        // breaking branches. Small maps remain a single readable column.
        let maxColumnHeight = max(1400, sqrt(contentArea / 1.5))

        // Partition roots into Column Containers
        var columnContainers: [[NoteCard]] = []

        // If roots have explicit columns (clustered by valid canvas X):
        // Only use explicit clustering if a significant portion of roots have explicit X coordinates (or all roots if <= 3).
        // Otherwise (such as when only a handful of cards have coordinates or when imported without positions),
        // cards are laid out cohesively in sequential columns ordered by document order (cardOrder).
        let rootsWithExplicitX = roots.filter { ($0.mindPos?.x ?? 0) > 20 && ($0.mindPos?.x ?? 0) < 5000 && ($0.mindPos?.x ?? 0).isFinite }
        let hasCohesiveExplicitColumns = !rootsWithExplicitX.isEmpty && (
            rootsWithExplicitX.count == roots.count ||
            Double(rootsWithExplicitX.count) / Double(roots.count) >= 0.35
        )

        if hasCohesiveExplicitColumns {
            var clusters: [(baseX: CGFloat, roots: [NoteCard])] = []
            for root in rootsWithExplicitX.sorted(by: { ($0.mindPos?.x ?? 0) < ($1.mindPos?.x ?? 0) }) {
                let x = root.mindPos!.x
                if let idx = clusters.firstIndex(where: { abs($0.baseX - x) < 140 }) {
                    clusters[idx].roots.append(root)
                    clusters[idx].baseX = min(clusters[idx].baseX, x)
                } else {
                    clusters.append((baseX: x, roots: [root]))
                }
            }
            clusters.sort(by: { $0.baseX < $1.baseX })
            columnContainers = clusters.map(\.roots)

            // Unpositioned roots placed in subsequent columns
            let unpositionedRoots = roots.filter { ($0.mindPos?.x ?? 0) <= 20 || ($0.mindPos?.x ?? 0) >= 5000 || !($0.mindPos?.x ?? 0).isFinite }
            if !unpositionedRoots.isEmpty {
                var currentColumn: [NoteCard] = []
                var currentHeight: CGFloat = 0
                for root in unpositionedRoots {
                    let h = rootHeights[root.id] ?? 0
                    if currentHeight + h > maxColumnHeight && !currentColumn.isEmpty {
                        columnContainers.append(currentColumn)
                        currentColumn = [root]
                        currentHeight = h
                    } else {
                        currentColumn.append(root)
                        currentHeight += h
                    }
                }
                if !currentColumn.isEmpty {
                    columnContainers.append(currentColumn)
                }
            }
        } else {
            // All roots packed into columns ordered by document order (cardOrder)
            var currentColumn: [NoteCard] = []
            var currentHeight: CGFloat = 0
            for root in roots {
                let h = rootHeights[root.id] ?? 0
                if currentHeight + h > maxColumnHeight && !currentColumn.isEmpty {
                    columnContainers.append(currentColumn)
                    currentColumn = [root]
                    currentHeight = h
                } else {
                    currentColumn.append(root)
                    currentHeight += h
                }
            }
            if !currentColumn.isEmpty {
                columnContainers.append(currentColumn)
            }
        }

        // Lay out each column container sequentially from left to right
        var columnStartX: CGFloat = 40.0
        for column in columnContainers {
            let sortedColumn = hasCohesiveExplicitColumns ? column.sorted(by: cardOrder) : column
            let explicitX = hasCohesiveExplicitColumns ? sortedColumn.compactMap(\.mindPos?.x).filter { $0 > 20 && $0 < 5000 && $0.isFinite }.min() : nil
            let baseX = max(columnStartX, explicitX ?? columnStartX)

            let explicitFirstY = hasCohesiveExplicitColumns ? sortedColumn.first.flatMap { card -> CGFloat? in
                guard let y = card.mindPos?.y, (card.mindPos?.x ?? 0) > 20, y >= 20, y < 5000, y.isFinite else { return nil }
                return y
            } : nil
            nextY = explicitFirstY ?? 40.0

            currentColumnMaxX = baseX + configuration.nodeSize.width
            for root in sortedColumn {
                if hasCohesiveExplicitColumns, let savedY = root.mindPos?.y, (root.mindPos?.x ?? 0) > 20, savedY > nextY, savedY < 5000, savedY.isFinite {
                    nextY = savedY
                }
                _ = place(root, depth: 0, baseX: baseX)
            }

            // Next column starts after the rightmost edge of this column and its branches
            columnStartX = currentColumnMaxX + configuration.horizontalSpacing
        }

        return TreeLayoutResult(frames: frames, visibleCardIDs: visible)
    }

    public static func connectorPath(from parent: CGRect, to child: CGRect) -> CGPath {
        let start = CGPoint(x: parent.maxX, y: parent.midY)
        let end = CGPoint(x: child.minX, y: child.midY)
        let dx = max(30, (end.x - start.x) * 0.5)
        let path = CGMutablePath()
        path.move(to: start)
        path.addCurve(
            to: end,
            control1: CGPoint(x: start.x + dx, y: start.y),
            control2: CGPoint(x: end.x - dx, y: end.y)
        )
        return path
    }

    public static func arrowHead(for path: CGPath, at targetFrame: CGRect, size: CGFloat = 9) -> CGPath {
        let tip = CGPoint(x: targetFrame.minX, y: targetFrame.midY)
        let arrow = CGMutablePath()
        arrow.move(to: tip)
        arrow.addLine(to: CGPoint(x: tip.x - size, y: tip.y - size * 0.55))
        arrow.addLine(to: CGPoint(x: tip.x - size, y: tip.y + size * 0.55))
        arrow.closeSubpath()
        return arrow
    }

    public static func cardOrder(_ lhs: NoteCard, _ rhs: NoteCard) -> Bool {
        if lhs.mapOrder != rhs.mapOrder {
            return (lhs.mapOrder ?? .max) < (rhs.mapOrder ?? .max)
        }
        let lp = lhs.startPage ?? 0
        let rp = rhs.startPage ?? 0
        if lp != rp && lhs.startPage != nil && rhs.startPage != nil {
            return lp < rp
        }
        if let ly = lhs.mindPos?.y, let ry = rhs.mindPos?.y, ly != ry, ly.isFinite, ry.isFinite {
            return ly < ry
        }
        if lhs.startPage != rhs.startPage {
            return (lhs.startPage ?? 0) < (rhs.startPage ?? 0)
        }
        return lhs.createdAt < rhs.createdAt
    }

    public static func snapToGrid(_ point: CGPoint, gridSize: CGFloat = 20.0) -> CGPoint {
        let snappedX = (point.x / gridSize).rounded() * gridSize
        let snappedY = (point.y / gridSize).rounded() * gridSize
        return CGPoint(x: snappedX, y: snappedY)
    }
}

public struct CanvasViewport: Equatable, Sendable {
    public var panOffset: CGPoint
    public var zoomScale: CGFloat {
        didSet { zoomScale = min(3.0, max(0.1, zoomScale)) }
    }
    public var viewportSize: CGSize

    public init(
        panOffset: CGPoint = CGPoint(x: 40, y: 40),
        zoomScale: CGFloat = 1,
        viewportSize: CGSize = CGSize(width: 1000, height: 700)
    ) {
        self.panOffset = panOffset
        self.zoomScale = min(3.0, max(0.1, zoomScale))
        self.viewportSize = viewportSize
    }

    public func screenToCanvas(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: (point.x - panOffset.x) / zoomScale,
            y: (point.y - panOffset.y) / zoomScale
        )
    }

    public func canvasToScreen(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: point.x * zoomScale + panOffset.x,
            y: point.y * zoomScale + panOffset.y
        )
    }

    public mutating func zoomToFit(nodes: [CGRect], padding: CGFloat = 48) {
        guard let first = nodes.first else {
            zoomScale = 1
            panOffset = CGPoint(x: 40, y: 40)
            return
        }
        let bounds = nodes.dropFirst().reduce(first) { $0.union($1) }
        let availableWidth = max(1, viewportSize.width - padding * 2)
        let availableHeight = max(1, viewportSize.height - padding * 2)
        let scaleX = availableWidth / max(1, bounds.width)
        let scaleY = availableHeight / max(1, bounds.height)
        let naturalScale = min(scaleX, scaleY)
        if nodes.count > 15 {
            zoomScale = min(1.0, max(0.35, naturalScale))
            panOffset = CGPoint(
                x: padding - bounds.minX * zoomScale,
                y: padding - bounds.minY * zoomScale
            )
        } else {
            zoomScale = min(1.5, max(0.6, naturalScale))
            panOffset = CGPoint(
                x: viewportSize.width / 2 - bounds.midX * zoomScale,
                y: viewportSize.height / 2 - bounds.midY * zoomScale
            )
        }
    }

    public mutating func center(on frame: CGRect, topMargin: CGFloat = 56, bottomMargin: CGFloat = 24) {
        let scaledHeight = frame.height * zoomScale
        let availableHeight = viewportSize.height - topMargin - bottomMargin
        let targetY: CGFloat
        if scaledHeight > max(1, availableHeight) {
            // Keep the title header visible below top chrome when the card is taller than the viewport.
            targetY = topMargin - frame.minY * zoomScale
        } else {
            targetY = viewportSize.height / 2 - frame.midY * zoomScale
        }
        panOffset = CGPoint(
            x: viewportSize.width / 2 - frame.midX * zoomScale,
            y: targetY
        )
    }

    public static func scrollZoomFactor(deltaY: CGFloat) -> CGFloat {
        1 + deltaY * 0.008
    }

    public mutating func zoom(by factor: CGFloat, around screenCenter: CGPoint) {
        let oldScale = zoomScale
        let targetScale = min(3.0, max(0.1, oldScale * factor))
        guard oldScale != targetScale else { return }
        let canvasPoint = screenToCanvas(screenCenter)
        zoomScale = targetScale
        panOffset = CGPoint(
            x: screenCenter.x - canvasPoint.x * targetScale,
            y: screenCenter.y - canvasPoint.y * targetScale
        )
    }

    public mutating func zoomIn(factor: CGFloat = 1.15) {
        let center = CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
        zoom(by: factor, around: center)
    }

    public mutating func zoomOut(factor: CGFloat = 1.15) {
        let center = CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
        zoom(by: 1.0 / factor, around: center)
    }

    public mutating func resetZoom() {
        let center = CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
        let canvasPoint = screenToCanvas(center)
        zoomScale = 1.0
        panOffset = CGPoint(
            x: center.x - canvasPoint.x,
            y: center.y - canvasPoint.y
        )
    }
}
