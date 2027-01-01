import SwiftUI
import PDFKit
import os
import UIKit.UIGestureRecognizerSubclass

func palette(_ index: Int) -> UIColor { UIColor(MarginNoteTheme.cardColors(for: index).accent) }

struct MapPaper: View {
  @Environment(\.colorScheme) private var scheme
  let position: MapScrollPosition

  var body: some View {
    let origin = CGPoint(x: position.origin.x, y: position.origin.y + position.headerHeight)
    Group {
      if scheme == .dark {
        MindMapGrid(origin: origin, scale: position.scale, lineColor: .white.opacity(0.08))
          .background(MarginNoteTheme.canvasBackground)
      } else {
        MindMapGrid(origin: origin, scale: position.scale)
          .background(MarginNoteTheme.canvasBackground)
      }
    }.allowsHitTesting(false).accessibilityHidden(true)
  }
}

extension NoteCard {
  var searchableText: String {
    ([title, highlightText, notesText] + tags + excerptSegments.map(\.text)).joined(separator: " ")
  }
}

// Normalize missing parents and cycles exactly as the desktop outline exports do.
struct Branch: Identifiable {
  let card: NoteCard
  let depth: Int
  let requiredForSearch: Bool
  var id: UUID { card.id }

  // Folding a selected descendant should keep its branch in view. Reuse the
  // projected ancestor path so inferred parents and repaired cycles agree.
  static func visibleFocus(_ selected: UUID?, in cards: [NoteCard], visible: Set<UUID>) -> UUID? {
    guard let selected else { return nil }
    if visible.contains(selected) { return selected }
    return rows(cards, expanded: false, revealing: [selected])
      .last { $0.requiredForSearch && visible.contains($0.id) }?.id
  }

  static func rows(_ cards: [NoteCard], expanded: Bool, revealing matches: Set<UUID> = []) -> [Branch] {
    let groups = OutlineHierarchy.group(cards)
    // Use the same normalized edges as layout, including its cycle repairs.
    // Only unfold ancestors on the projected copies. TreeLayout reads isFolded too.
    var reveal = Set<UUID>()
    if !matches.isEmpty {
      var parents = [UUID: UUID]()
      for (parent, children) in groups {
        for child in children { parents[child.id] = parent }
      }
      for id in matches {
        var next = parents[id]
        while let parent = next, reveal.insert(parent).inserted { next = parents[parent] }
      }
    }
    var rows: [Branch] = []
    func visit(_ parent: UUID?, depth: Int) {
      for var card in groups[parent] ?? [] {
        card.groupNoteId = parent
        if reveal.contains(card.id) { card.isFolded = false }
        rows.append(Branch(card: card, depth: depth, requiredForSearch: reveal.contains(card.id)))
        if expanded || !card.isFolded { visit(card.id, depth: depth + 1) }
      }
    }
    visit(nil, depth: 0)
    return rows
  }
}

// Keep imported coordinates in database space. Only the displayed frames
// are translated to make negative coordinates reachable in a ScrollView.
struct MobileMapLayout {
  var tree: TreeLayoutResult
  var inset = CGPoint.zero
  // Space for the fold control around its usual center in a pinned layout.
  private var foldClearance: [UUID: CGFloat] = [:]

  init(_ cards: [NoteCard], freeform: Bool, extraHeights: [UUID: CGFloat] = [:], foldable: Set<UUID> = []) {
    tree = TreeLayout.layout(cards: cards, extraHeights: extraHeights)
    guard freeform else { return }
    let pins = Dictionary(
      uniqueKeysWithValues: cards.compactMap { card -> (UUID, CGPoint)? in
        guard tree.frames[card.id] != nil, let p = card.mindPos,
          abs(p.x) <= 100_000, abs(p.y) <= 100_000
        else { return nil }
        return (card.id, p)
      })
    guard !pins.isEmpty else { return }
    inset = CGPoint(
      x: max(0, 20 - (pins.values.map(\.x).min() ?? 20)),
      y: max(0, 20 - (pins.values.map(\.y).min() ?? 20)))
    // Reserve saved positions first. Imported cards can share coordinates.
    // Pack collisions downward without rewriting any other card.
    // Index occupied tiles so distant cards need no pairwise comparisons.
    var occupied: [Int: [Int: [CGRect]]] = [:]
    func tiles(_ start: CGFloat, _ end: CGFloat) -> ClosedRange<Int> {
      Int(start / 256)...Int((end + 12) / 256)
    }
    for card in cards.sorted(by: { (pins[$0.id] != nil) && (pins[$1.id] == nil) }) {
      guard var frame = tree.frames[card.id] else { continue }
      frame.origin = pins[card.id] ?? frame.origin
      frame = frame.offsetBy(dx: inset.x, dy: inset.y)
      let columns = tiles(frame.minX, frame.maxX)
      while true {
        var nextY = frame.minY
        for x in columns {
          for y in tiles(frame.minY, frame.maxY) {
            for other in occupied[x]?[y] ?? []
            where frame.intersects(other.insetBy(dx: -12, dy: -12)) {
              nextY = max(nextY, other.maxY + 12)
            }
          }
        }
        guard nextY > frame.minY else { break }
        frame.origin.y = nextY
      }
      for x in columns {
        for y in tiles(frame.minY, frame.maxY) {
          occupied[x, default: [:]][y, default: []].append(frame)
        }
      }
      tree.frames[card.id] = frame
    }
    // Test the largest touch target against nearby packed frames once during layout.
    for id in foldable {
      guard let frame = tree.frames[id] else { continue }
      let center = MindMapBranchGeometry.foldCenter(frame)
      for x in tiles(center.x - 36, center.x + 36) {
        for y in tiles(center.y - 36, center.y + 36) {
          for other in occupied[x]?[y] ?? [] where other != frame {
            let dx = max(other.minX - center.x, center.x - other.maxX)
            let dy = max(other.minY - center.y, center.y - other.maxY)
            let distance = max(0, dx, dy)
            if distance < 36 { foldClearance[id] = min(foldClearance[id] ?? 36, distance) }
          }
        }
      }
    }
  }

  func foldCenter(for id: UUID, frame: CGRect, hitSize: CGFloat) -> CGPoint {
    if let clearance = foldClearance[id], clearance < hitSize / 2 {
      return CGPoint(x: frame.maxX, y: frame.minY)
    }
    return MindMapBranchGeometry.foldCenter(frame)
  }

  func destination(from origin: CGPoint, drag: CGSize, scale: CGFloat) -> CGPoint {
    CGPoint(
      x: max(20, origin.x + drag.width / scale) - inset.x,
      y: max(20, origin.y + drag.height / scale) - inset.y)
  }
}

extension Database {
  // The caller owns the transaction so the editor and toolbar remove the same graph edges.
  func removeNotebookCard(_ card: NoteCard) throws -> MapNoteDeletion {
    let (stored, neighbors) = try LayerDraft.detach(card.id, topic: card.topicId, db: self)
    let links = try linksForTopic(id: card.topicId).filter {
      $0.sourceCardId == card.id || $0.targetCardId == card.id
    }
    let decks = try memberships(of: card.id)
    for link in links { try deleteLink(id: link.id) }
    try deleteCard(id: card.id)
    return MapNoteDeletion(card: stored, neighbors: neighbors, links: Set(links), decks: decks)
  }
}

struct MapEdits {
  let batch: MapBatchActions
  let focused: Bool
  let focusBranch: (UUID?) -> Void
  let navigate: (NoteCard) -> Void
  let action: (UUID, MapCardAction) -> Void
  let beginTitle: (NoteCard) -> Void
  let rename: (NoteCard, String) -> Void
  let newCard: () -> Void
  let newNote: (CGPoint, CGPoint) -> Void
  let move: (NoteCard, CGPoint?) -> Void
  let dropBranch: (UUID, MapDrop, [UUID: CGRect]) -> Void
  let layer: UUID?
  let moveOutline: (UUID, OutlineMove) -> Void
  let history: MapHistory
}

// One entry per mounted study pane. A projected toolbar moves with the
// viewport and doesn't change any card frames. Only an inline dock takes
// space in the tree. Compare the actual snapshot so a sync or fold with
// unchanged IDs can't reuse stale content or drag destinations.
final class MobileMapProjection {
  @Observable final class RowFocus {
    var selected: Bool?
  }
  let focus: [UUID: RowFocus]
  let source: [NoteCard]
  let matches: Set<UUID>
  let freeform: Bool
  let extra: [UUID: CGFloat]
  let rows: [Branch]
  let parents: Set<UUID>
  let visible: [NoteCard]
  let neighbors: [UUID: BranchNeighbors]
  let nodes: [MindMapBranchGeometry.Node]
  let placement: MobileMapLayout
  let bounds: CGRect

  init(_ cards: [NoteCard], matches: Set<UUID>, freeform: Bool, extra: [UUID: CGFloat]) {
    source = cards
    self.matches = matches
    self.freeform = freeform
    self.extra = extra
    rows = Branch.rows(cards, expanded: false, revealing: matches)
    parents = Set(cards.compactMap(\.groupNoteId))
    focus = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, RowFocus()) })
    visible = rows.map(\.card)
    neighbors = freeform ? [:] : BranchNeighbors.index(visible)
    nodes = visible.map { [parents] in MindMapBranchGeometry.Node($0, parents: parents) }
    placement = MobileMapLayout(visible, freeform: freeform, extraHeights: extra, foldable: parents)
    bounds = placement.tree.frames.values.reduce(.null) { $0.union($1) }
  }

  final class Cache {
    private var last: MobileMapProjection?

    func resolve(_ cards: [NoteCard], matches: Set<UUID>, freeform: Bool,
                 extra: [UUID: CGFloat]) -> MobileMapProjection {
      if let last, last.freeform == freeform, last.extra == extra,
         last.matches == matches, last.source == cards { return last }
      let result = MobileMapProjection(cards, matches: matches, freeform: freeform, extra: extra)
      last = result
      return result
    }
  }
}

// Gestures on unchanged neighbors must use the latest reader callbacks,
// even when the paper's content and layout are identical across selections.
private final class MapRowHandlers {
  var activate: (NoteCard) -> Void = { _ in }
  var editTitle: (NoteCard) -> Void = { _ in }
  var commit: (UUID, MapDrop) -> Void = { _, _ in }
}

private struct MapRowActions<Content: View>: View {
  let activate: (NoteCard) -> Void
  let editTitle: (NoteCard) -> Void
  let commit: (UUID, MapDrop) -> Void
  @ViewBuilder let content: (MapRowHandlers) -> Content
  @State private var handlers = MapRowHandlers()

  var body: some View {
    handlers.activate = activate
    handlers.editTitle = editTitle
    handlers.commit = commit
    return content(handlers)
  }
}

private struct MapRowSurface<Content: View>: View, Equatable {
  let snapshot: MobileMapProjection
  let id: UUID
  let revision: UUID?
  let editable: Bool
  let highlighted: Bool
  @ViewBuilder let content: (Bool) -> Content

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.revision == rhs.revision && lhs.id == rhs.id &&
      lhs.snapshot === rhs.snapshot && lhs.editable == rhs.editable
  }

  var body: some View { content(snapshot.focus[id]?.selected ?? highlighted) }
}

struct Study: View {
  var viewportMemory: NotebookMapViewport? = nil
  var panelPresented = false
  let position: MapScrollPosition
  let cards: [NoteCard]
  let links: [CardLink]
  let map: Bool
  @Binding var selected: UUID?
  let matchIDs: Set<UUID>
  let search: MapSearch
  let select: (NoteCard) -> Void
  @Binding var toolbarID: UUID?
  var rowID: UUID? = nil
  var passageRowID: UUID? = nil
  let edits: MapEdits?
  let fold: (NoteCard) -> Void
  var freeform = false
  @Binding var zoom: CGFloat
  @Binding var overviewExpanded: Bool?
  @Binding var outlineFilter: OutlineFilter
  @State private var drag = MapDrag()
  @State private var freeformDrag = FreeformDrag()
  @State private var motion = MapFrameMotion()
  private var arranging: Bool { position.arranging }
  @State private var keys = MapKeyboardFocus()
  @State private var projection = MobileMapProjection.Cache()
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
  @State private var assistiveTouch = UIAccessibility.isAssistiveTouchRunning

  var body: some View {
    let searching = map && search.presented && !search.query.isEmpty
    if !map && cards.isEmpty {
      ContentUnavailableView {
        Label("No cards yet", systemImage: "rectangle.stack")
      } actions: {
        if let edits {
          // Reserve the same space while a menu covers the outline. iOS
          // can expose a second New card even with accessibilityHidden.
          if panelPresented {
            Color.clear.frame(width: 1, height: 60)
          } else {
            Button(action: edits.newCard) {
              Label("New card", systemImage: "plus").frame(minHeight: 44)
            }.buttonStyle(.bordered)
          }
        }
      }
    } else if map {
      let metrics = MapControlMetrics(largeTargets: typeSize.isAccessibilitySize || voiceOver || switchControl || assistiveTouch)
      // Direct taps include the Mac row inside the selected card. PDF jumps
      // project the same row without reflowing the tree around the passage.
      let passage = rowID != nil && rowID == passageRowID && toolbarID == nil
      let actions = arranging || position.hidesCardControls(in: search) ? nil : rowID
      let dockID = passage ? nil : actions
      let extra = dockID.map { [$0: MapCardDock.height] } ?? [:]
      let snapshot = projection.resolve(cards, matches: matchIDs, freeform: freeform, extra: extra)
      let rows = snapshot.rows
      let parents = snapshot.parents
      let visibleCards = snapshot.visible
      let neighbors = snapshot.neighbors
      let placement = snapshot.placement
      let layout = placement.tree
      let width = (snapshot.bounds.isNull ? 0 : snapshot.bounds.maxX) + 40
      let height = (snapshot.bounds.isNull ? 0 : snapshot.bounds.maxY) + 40
      let selection = Branch.visibleFocus(selected, in: cards, visible: layout.visibleCardIDs)
      // Reader selects the match and attaches its actions after search.choose.
      // Take the jump from the same render that calculated the dock and frames.
      let searchJump = search.current.flatMap { id in
        id == selection ? MapSearchJump(id: id, revision: search.jump, docked: dockID == id) : nil
      }
      // Measure the same fully expanded selection even in preview. Using
      // the reduced card without its dock would make the controls oscillate.
      let matchHeight = searchJump.flatMap { jump in
        layout.frames[jump.id].map { frame in
          (frame.height + (jump.docked ? 0 : MapCardDock.height)) * zoom
        }
      } ?? 0
      let commit: (UUID, MapDrop) -> Void = { id, drop in
        motion.expectDrop(cardID: id, snapshot: snapshot, drag: freeformDrag, reduceMotion: reduceMotion)
        edits?.dropBranch(id, drop, layout.frames)
      }
      let requestFold: (NoteCard) -> Void = { card in
        motion.expectFold(card: card, snapshot: snapshot, drag: freeformDrag, reduceMotion: reduceMotion)
        fold(card)
      }
      let perform: (UUID, MapCardAction) -> Void = { id, action in
        motion.clearRecentFoldAnchor()
        // Persist the field before the action reads the card or inserts
        // another note. Waiting for onDisappear would reverse undo order.
        position.finishPresentation()
        if position.titleCard != nil { keys.finishTitle() }
        switch action {
        case .edit, .delete, .link, .deck: keys.abandon()
        default: break
        }
        edits?.action(id, action)
      }
      let editTitle: (NoteCard) -> Void = { card in
        position.finishPresentation()
        position.titleCard = card
        keys.select()
        edits?.beginTitle(card)
      }
      let activate: (NoteCard) -> Void = { card in
        motion.clearRecentFoldAnchor()
        position.finishPresentation()
        if toolbarID == card.id { keys.abandon() } else { keys.select() }
        select(card)
      }
      let nodes = snapshot.nodes
      ZoomCanvas(
        batch: edits?.batch, focused: edits?.focused ?? false, focusBranch: edits?.focusBranch,
        memory: viewportMemory, layoutInset: placement.inset, drag: drag, commit: commit, history: edits?.history ?? MapHistory(), browsing: edits == nil,
        projection: snapshot, motion: motion, controlMetrics: metrics, actionRowID: actions, projectedRowID: passage ? actions : nil,
        keyboard: keys, keyAction: { key in
          guard let edits else { return }
          if key == .leaveBranch { edits.focusBranch(nil); return }
          guard let selected else {
            if key.direction != nil, let first = visibleCards.first { edits.navigate(first) }
            return
          }
          if key == .focusBranch { edits.focusBranch(selected); return }
          if let dir = key.direction,
             let id = MindMapKeyboard.nextCardID(from: selected, direction: dir, cards: visibleCards, frames: layout.frames, visibleCardIDs: layout.visibleCardIDs),
             let card = visibleCards.first(where: { $0.id == id }) {
            edits.navigate(card)
          } else if let action = key.cardAction {
            perform(selected, action)
          }
        },
        editingTitleID: position.titleCard?.id, editTitle: editTitle,
        cards: visibleCards, frames: layout.frames,
        bounds: snapshot.bounds,
        width: width, height: height, selection: selection, search: search, searchJump: searchJump,
        zoom: $zoom, overviewExpanded: $overviewExpanded,
        freeform: freeform, toolbarID: $toolbarID, action: perform, position: position,
        resetPosition: { card in
          motion.expectDrop(cardID: card.id, snapshot: snapshot, drag: freeformDrag, reduceMotion: reduceMotion)
          edits?.move(card, nil)
        }, activate: activate,
        deselect: {
          motion.clearRecentFoldAnchor()
          position.finishPresentation()
          position.titleCard = nil
          toolbarID = nil
          selected = nil
          if edits != nil { keys.select() }
        },
        newNote: { point, location in edits?.newNote(CGPoint(x: point.x - placement.inset.x, y: point.y - placement.inset.y), location) }
      ) {
        scale, region in
        let title = position.titleCard
        let titleID = title?.id
        let selecting = position.selecting
        let draggingCardID = freeformDrag.cardID
        let activeTransition = motion.transition(for: snapshot, reduceMotion: reduceMotion)
        let previousFrames = activeTransition.previousFrames
        let animatingLayout = !previousFrames.isEmpty
        // Multi-selection and accessibility need every card's bounds. Keep
        // cards in either endpoint mounted so fold/drop motion never churns rows.
        let cameraShift0 = activeTransition.cameraShift
        let frames = layout.frames
        let mounted: [Branch] = {
          guard rows.count > 80, !selecting, !voiceOver, !switchControl, !assistiveTouch else {
            return rows
          }
          let basePrepared = position.buffer.prepared
          let priority = position.buffer.priority
          let prepared = priority.isEmpty ? basePrepared : (basePrepared.isEmpty ? priority : basePrepared.union(priority))
          let hasPrepared = !prepared.isEmpty
          let anchorID = activeTransition.anchorID
          let previousRegion = animatingLayout ? region.offsetBy(dx: -cameraShift0.x, dy: -cameraShift0.y) : .zero
          return rows.filter { row in
            let id = row.id
            return id == selection || id == actions || id == titleID ||
              id == anchorID || id == draggingCardID ||
              (hasPrepared && prepared.contains(id)) ||
              frames[id].map(region.intersects) == true ||
              (animatingLayout && previousFrames[id].map(previousRegion.intersects) == true)
          }
        }()
        AnimatableMapContent(progress: activeTransition.progress) { progress in
          let _ = motion.recordRendered(progress)
          let interpolating = animatingLayout && progress < 0.9999
          let clamped = max(0, min(1, progress))
          let cameraShift = (interpolating && cameraShift0 != .zero)
            ? CGPoint(x: cameraShift0.x * (1 - clamped), y: cameraShift0.y * (1 - clamped))
            : .zero
          let drawFrames = interpolating
            ? MindMapFrameInterpolator.interpolate(
                from: previousFrames,
                to: frames,
                progress: progress
              ) { id in
                MapFrameMotion.fallbackOrigin(
                  for: id,
                  from: previousFrames,
                  to: frames,
                  parents: activeTransition.fallbackParents
                )
              }
            : frames
          let appearingOpacity = interpolating ? clamped : 1.0
          ZStack(alignment: .topLeading) {
            MapConnectors(nodes: nodes, links: links, frames: frames,
                          animatedFrames: interpolating ? drawFrames : nil,
                          previousFrames: interpolating ? previousFrames : nil,
                          appearingOpacity: appearingOpacity,
                          drag: freeformDrag, scale: scale,
                          searching: searching, matches: matchIDs)
            MapRowActions(activate: activate, editTitle: editTitle, commit: commit) { handlers in
              ForEach(mounted) { row in
                if let r = drawFrames[row.id] {
                  let staticFrame = frames[row.id] ?? r
                  let tint = MarginNoteTheme.cardColors(for: row.card.colorIndex)
                  let editing = titleID == row.id
                  let canRename = edits != nil && !MindMapLayers.isAnchor(row.card) && !(freeform && arranging)
                  let highlighted = !selecting && (arranging ? toolbarID : selected) == row.id
                  let reusable = !highlighted && !editing && !arranging && !selecting &&
                    !searching && matchIDs.isEmpty && dockID != row.id && draggingCardID == nil
                  let cardOpacity = (interpolating && previousFrames[row.id] == nil) ? appearingOpacity : 1.0
                  MapRowSurface(snapshot: snapshot, id: row.id, revision: reusable ? nil : UUID(),
                                editable: edits != nil, highlighted: highlighted) { highlighted in
                    let startTitle = { handlers.editTitle(row.card) }
                    let selectCard = { handlers.activate(row.card) }
                    let label = MapCardLabel(card: row.card, headerTap: canRename ? selectCard : nil,
                      headerDoubleTap: startTitle, firstHeaderTap: {
                        guard !highlighted, !position.selecting else { return false }
                        position.pendingTitleTap = row.id
                        selectCard()
                        return true
                      }, finishHeaderTap: {
                        guard position.pendingTitleTap == row.id else { return }
                        position.pendingTitleTap = nil
                        if selected == row.id {
                          position.requestedCard = row.id
                          position.focusRequest += 1
                        }
                      })
                      .frame(width: staticFrame.width, alignment: .topLeading)
                    let surface = label.mapCardSurface(border: tint.border, selected: highlighted)
                    let selection = MapCardSelection(card: row.card, selected: highlighted,
                      select: selectCard, editTitle: canRename ? startTitle : nil)
                    Group {
                      if editing {
                        // The editor is pinned separately from the changing row buffer.
                        Color.clear.allowsHitTesting(false)
                      } else if freeform && arranging {
                        surface.modifier(MovableCard(card: row.card, scale: scale, drag: freeformDrag,
                          select: { toolbarID = row.id },
                          onStart: { motion.interruptForDrag() },
                          onDrop: { translation, delta in
                            motion.expectDrop(
                              cardID: row.id,
                              snapshot: snapshot,
                              drag: freeformDrag,
                              releaseOffset: delta,
                              reduceMotion: reduceMotion
                            )
                            edits?.move(row.card, placement.destination(from: staticFrame.origin, drag: translation, scale: scale))
                          },
                          onCancel: { delta in
                            motion.settleCancel(
                              cardID: row.id,
                              offset: delta,
                              snapshot: snapshot,
                              reduceMotion: reduceMotion
                            )
                          }))
                      } else {
                        // Adding a dock must not replace the title gesture that
                        // is still checking for a second tap.
                        VStack(spacing: 0) {
                          label.modifier(selection)
                          if dockID == row.id {
                            MapCardDock(color: row.card.colorIndex) { perform(row.id, $0) }
                          }
                        }.mapCardSurface(border: tint.border, selected: highlighted)
                      }
                    }
                    .background {
                      if highlighted && !editing && !arranging {
                        GeometryReader { surface in
                          let key = dockID == row.id ? MapSurface.docked(row.id) : .plain(row.id)
                          Color.clear.preference(key: MapSurfaceHeight.self, value: [key: surface.size.height])
                        }
                      }
                    }
                    .overlay {
                      if !editing && matchIDs.contains(row.id) {
                        MindMapMatchRing(current: search.current == row.id).allowsHitTesting(false)
                      }
                    }
                    .modifier(MapSelectionAnchor(id: row.id, active: selecting))
                    .mapCardEmphasis(dragging: draggingCardID == row.id, dimmed: searching && !matchIDs.contains(row.id))
                    .modifier(BranchDragSource(neighbors: neighbors[row.id], enabled: edits != nil && !editing && !freeform && !selecting, card: row.card, cards: visibleCards,
                                               frames: frames, drag: drag, commit: { handlers.commit($0, $1) }))
                  }.equatable()
                  .opacity(cardOpacity)
                  .frame(width: r.width, height: r.height, alignment: .topLeading)
                  .offset(x: r.minX, y: r.minY)
                  .zIndex(draggingCardID == row.id ? 2 : 0).id(row.id)
                  if !(freeform && arranging) && parents.contains(row.id) {
                    // Keep the fold target independent of the card drag recognizer.
                    let hit = min(72, max(26, 44 / scale))
                    let center = placement.foldCenter(for: row.id, frame: r, hitSize: hit)
                    Button { requestFold(row.card) } label: {
                      MapFoldSymbol(accentColor: tint.accent, isFolded: row.card.isFolded, scale: scale)
                        .scaleEffect(1 / scale)
                        .frame(width: hit, height: hit).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(row.card.isFolded ? "Expand" : "Collapse")
                    .disabled(row.requiredForSearch)
                    .accessibilityHint(row.requiredForSearch ? "Expanded to show search matches" : "")
                    .opacity(cardOpacity)
                    .offset(x: center.x - hit / 2, y: center.y - hit / 2)
                    .zIndex(1)
                  }
                }
              }
            }
            // Recentring and keyboard insets change which rows are mounted.
            // A disappearing field commits its draft, so keep one editor at
            // the card's canvas coordinates for the entire editing session.
            if let original = title, let r = drawFrames[original.id] {
              let staticFrame = layout.frames[original.id] ?? r
              VStack(spacing: 0) {
                MapCardLabel(card: original, editing: original.title, finish: { value in
                  if position.titleCard?.id == original.id { position.titleCard = nil }
                  if let value, original.title != value { edits?.rename(original, value) }
                })
                .frame(width: staticFrame.width, alignment: .topLeading)
                if dockID == original.id {
                  MapCardDock(color: original.colorIndex) { perform(original.id, $0) }
                }
              }
              .mapCardSurface(border: MarginNoteTheme.cardColors(for: original.colorIndex).border, selected: true)
              .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if position.titleCard?.id == original.id { position.editorHeight = height }
              }
              .overlay {
                if matchIDs.contains(original.id) {
                  MindMapMatchRing(current: search.current == original.id).allowsHitTesting(false)
                }
              }
              .frame(width: r.width, height: r.height, alignment: .topLeading)
              .offset(x: r.minX, y: r.minY)
              .zIndex(2).id(original.id)
            }
          }
          .offset(x: cameraShift.x, y: cameraShift.y)
        }
      }.id(viewportMemory.map(ObjectIdentifier.init))
        .onChange(of: ObjectIdentifier(snapshot)) { _, _ in
          motion.consumePending(for: snapshot, reduceMotion: reduceMotion)
        }
        .onChange(of: freeform) { motion.cancel() }
        .onChange(of: reduceMotion) { _, reduced in if reduced { motion.cancel() } }
        .onDisappear { motion.cancel() }
        .onChange(of: matchHeight, initial: true) { search.matchHeight = $1 }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.assistiveTouchStatusDidChangeNotification)) { _ in
          assistiveTouch = UIAccessibility.isAssistiveTouchRunning
        }
    } else {
      OutlinePane(filter: $outlineFilter, fieldID: "Search cards and tags",
                  rows: outlineFilter.rows(in: cards, layer: edits?.layer), selectedCardID: selected) { row in
        outlineNode(row)
          .padding(.horizontal, 8)
          .contextMenu { outlineMenu(row) }
          .background(selected == row.card.id ? Color(red: 0.18, green: 0.65, blue: 0.65).opacity(0.18) : Color.clear)
      }
    }
  }
  @ScaledMetric private var outlineTitleSize: CGFloat = 12
  @ScaledMetric private var outlineSubtitleSize: CGFloat = 10

  private func outlineMenu(_ row: OutlineRowModel) -> some View {
    OutlineRowMenu(row: row, onMove: edits?.moveOutline,
                   onDelete: edits.map { edit in { edit.action($0, .delete) } })
  }

  private func outlineNode(_ row: OutlineRowModel) -> some View {
    let card = row.card
    return HStack(spacing: 5) {
      OutlineRowMarker(row: row) { fold(card) }
      Button {
        select(card)
      } label: {
        VStack(alignment: .leading, spacing: 3) {
          CardImage(key: card.highlightPicHash, topicID: card.topicId, limit: 100)
          if card.heading == card.notesText, !(card.richComments ?? []).isEmpty {
            NotePreview(card: card, compact: true).lineLimit(3)
          } else {
            Text(NoteTextLinks.displayText(card.heading))
              .font(.system(size: outlineTitleSize, weight: selected == card.id ? .semibold : .regular)).lineLimit(2)
          }
          if !card.highlightText.isEmpty, card.highlightText != card.heading {
            Text(NoteTextLinks.displayText(card.highlightText))
              .font(.system(size: outlineSubtitleSize)).foregroundStyle(.secondary)
              .lineLimit(card.highlightPicHash == nil ? 1 : 3)
          }
          if !card.notesText.isEmpty && card.notesText != card.heading {
            NotePreview(card: card, compact: true).font(.caption).lineLimit(3)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          if !card.tags.isEmpty {
            Text(card.tags.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary)
          }
        }.padding(.vertical, 5).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
          .contentShape(Rectangle())
      }.accessibilityLabel(NoteTextLinks.displayText(card.heading))
        .accessibilityAddTraits(selected == card.id ? .isSelected : [])
        .accessibilityActions { outlineMenu(row) }
    }.buttonStyle(.plain)
  }
}

// Empty preference dictionaries still make SwiftUI combine every card's
// geometry. Only the marquee needs those anchors.
private struct MapSelectionAnchor: ViewModifier {
  let id: UUID
  let active: Bool

  func body(content: Content) -> some View {
    if active {
      content.anchorPreference(key: MapSelectionBounds.self, value: .bounds) { [id: $0] }
    } else { content }
  }
}

private struct MapCardSelection: ViewModifier {
  @Environment(\.openURL) private var openURL
  let card: NoteCard
  let selected: Bool
  let select: () -> Void
  let editTitle: (() -> Void)?

  func body(content: Content) -> some View {
    content.contentShape(Rectangle()).onTapGesture(perform: select)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(NoteTextLinks.displayText(card.heading))
      .accessibilityHint(MindMapLayers.isAnchor(card) ? "Open map" : "")
      .accessibilityAddTraits(.isButton)
      .accessibilityAddTraits(selected ? .isSelected : [])
      .accessibilityAction { select() }
      .accessibilityActions {
        if let editTitle { Button("Edit title", action: editTitle) }
        ForEach(NoteTextLinks.references(in: card.notesText)) { reference in
          Button("Open " + reference.label) { openURL(DeepLinkHandler.url(forCard: reference.target)) }
        }
        if (card.highlightPicHash ?? "").isEmpty {
          ForEach(NoteTextLinks.references(in: card.highlightText)) { reference in
            Button("Open " + reference.label) { openURL(DeepLinkHandler.url(forCard: reference.target)) }
          }
        }
        MapCardCopyActions(card: card)
        CopyDeepLink(url: card.deepLinkURL)
      }
  }
}

// The visible surface excludes the tree’s extra clearance for connectors.
struct MapCardLabel: View {
  let card: NoteCard
  var editing: String? = nil
  var finish: (String?) -> Void = { _ in }
  var headerTap: (() -> Void)? = nil
  var headerDoubleTap: () -> Void = {}
  var firstHeaderTap: () -> Bool = { false }
  var finishHeaderTap: () -> Void = {}
  @State private var selectedOnFirstTap = false

  var body: some View {
    let image = !(card.highlightPicHash ?? "").isEmpty
    let excerpt = (!image || card.videoStartTime != nil || card.mediaType == "video") && !card.highlightText.isEmpty
    let notes = !card.notesText.isEmpty
    let untitled = card.title.isEmpty && !excerpt && !notes && !image
    VStack(alignment: .leading, spacing: 0) {
      let header = HStack(alignment: .top, spacing: 3) {
        if MindMapLayers.isAnchor(card) {
          Image(systemName: "square.3.layers.3d").font(.system(size: 11))
        }
        if let editing {
          InlineTitleEditorView(text: .constant(editing), allowsEmptyTitle: card.isFleetingExcerpt,
                                onCommit: { finish($0) }, onCancel: { finish(nil) })
        } else if !card.title.isEmpty {
          Text(card.title).font(.system(size: MapCardMetrics.title, weight: .semibold))
            .foregroundStyle(MarginNoteTheme.Notes.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if untitled {
          Text("Untitled Note").font(.system(size: MapCardMetrics.text)).italic()
            .foregroundStyle(MarginNoteTheme.subtleInk)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
          .foregroundStyle(MarginNoteTheme.subtleInk).padding(.top, editing != nil ? 4.5 : 2)
      }
      .padding(.leading, editing != nil ? 5 : MapCardMetrics.side).padding(.trailing, 6)
      .padding(.vertical, editing != nil ? 5.5 : (!card.title.isEmpty || untitled ? MapCardMetrics.vertical : 4))
      .frame(maxWidth: .infinity, alignment: .topLeading)
      .background(MarginNoteTheme.mapHeader(card.colorIndex))

      if let headerTap, editing == nil {
        header.contentShape(Rectangle()).gesture(
          TapGesture(count: 2).onEnded {
            selectedOnFirstTap = false
            headerDoubleTap()
          }.exclusively(before: TapGesture().onEnded {
            if selectedOnFirstTap {
              selectedOnFirstTap = false
              finishHeaderTap()
            } else { headerTap() }
          }))
          // Select and navigate immediately, but don't move the title out
          // from under the second tap or open the editor twice.
          .simultaneousGesture(TapGesture().onEnded {
            if !selectedOnFirstTap { selectedOnFirstTap = firstHeaderTap() }
          })
      } else { header }

      if excerpt || notes || image || !card.tags.isEmpty || card.mapVideoBadge != nil {
        MapCardBody(card: card, image: image, excerpt: excerpt, notes: notes).equatable()
      }
    }
    .multilineTextAlignment(.leading)
    .fixedSize(horizontal: false, vertical: true)
  }
}

// Keep attributed text and media out of ordinary selection updates.
private struct MapCardBody: View, Equatable {
  let card: NoteCard
  let image: Bool
  let excerpt: Bool
  let notes: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: MapCardMetrics.gap) {
      if let badge = card.mapVideoBadge { MapVideoBadge(text: badge) }
      if excerpt {
        Text(NoteTextLinks.attributed(card.highlightText, emphasis: card.emphasisList))
          .font(.system(size: MapCardMetrics.text)).foregroundStyle(MarginNoteTheme.Notes.ink)
          .lineSpacing(2)
      }
      if notes {
        NotePreview(card: card, compact: true, mapLinks: true)
          .mapCommentPreview(card.notesText, comments: card.richComments ?? [])
          .font(.system(size: MapCardMetrics.text, weight: .bold))
          .foregroundStyle(MarginNoteTheme.subtleInk).lineSpacing(2)
      }
      if image {
        CardImage(key: card.highlightPicHash, topicID: card.topicId, limit: 120)
          .clipShape(RoundedRectangle(cornerRadius: 3))
      }
      if !card.tags.isEmpty { MapCardTags(card: card) }
    }
    .padding(.horizontal, MapCardMetrics.side).padding(.vertical, MapCardMetrics.vertical)
    .frame(maxWidth: .infinity, alignment: .topLeading)
  }
}

// A fitted iPad sheet can extend behind the software keyboard. Use the form's
// scroll position to reveal a short field, or the insertion point in a tall one.
struct CardWritingViewport: UIViewRepresentable {
  final class Probe: UIView {
    private var lastSize: CGSize = .zero
    private weak var input: UIView?
    private var keyboardFrame: CGRect?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      let events = NotificationCenter.default
      events.removeObserver(self)
      input = nil
      keyboardFrame = nil
      guard window != nil else { return }
      for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification,
                   UITextField.textDidChangeNotification, UITextView.textDidChangeNotification] {
        events.addObserver(self, selector: #selector(editing), name: name, object: nil)
      }
      events.addObserver(self, selector: #selector(keyboardChanged),
                         name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
      events.addObserver(self, selector: #selector(keyboardChanged),
                         name: UIResponder.keyboardDidShowNotification, object: nil)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard lastSize != bounds.size else { return }
      lastSize = bounds.size
      if input?.isFirstResponder == true { scheduleReveal() }
    }

    private func scheduleReveal() {
      DispatchQueue.main.async { [weak self] in self?.reveal() }
    }

    @objc private func editing(_ event: Notification) {
      guard let field = event.object as? UIView, let scroll = enclosingScroll,
            field.isFirstResponder, field.isDescendant(of: scroll),
            bounds.intersects(field.convert(field.bounds, to: self)) else { return }
      input = field
      scheduleReveal()
    }

    @objc private func keyboardChanged(_ event: Notification) {
      guard let window, (event.object as? UIScreen).map({ $0 === window.screen }) != false,
            let frame = event.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
      keyboardFrame = frame
      scheduleReveal()
    }

    private func reveal() {
      guard let window, let field = input, field.isFirstResponder,
            let scroll = enclosingScroll, field.isDescendant(of: scroll),
            let text = field as? UITextInput, let selection = text.selectedTextRange else { return }
      let keyboard = keyboardFrame.map { window.convert($0, from: window.screen.coordinateSpace) }
        ?? window.keyboardLayoutGuide.layoutFrame
      let viewport = scroll.convert(scroll.bounds.inset(by: scroll.adjustedContentInset), to: window)
      // A SwiftUI TextEditor can give its UITextView a taller temporary
      // frame than the writing box while a fitted sheet is resizing.
      let box = field.convert(field.bounds, to: window).intersection(convert(bounds, to: window))
      guard !box.isEmpty else { return }
      guard !keyboard.isEmpty, keyboard.minY < window.bounds.maxY - window.safeAreaInsets.bottom,
            keyboard.maxX > box.minX, keyboard.minX < box.maxX, keyboard.maxY > box.minY else { return }
      let bottom = min(viewport.maxY, keyboard.minY) - 8
      let top = viewport.minY + 8
      guard bottom > top else { return }
      let available = bottom - top
      let target: CGRect
      if box.height <= available {
        target = box
      } else {
        let caret = field.convert(text.caretRect(for: selection.end), to: window)
        // If editing the beginning of a tall field, reveal the first
        // screenful instead of leaving empty space above a single line.
        target = caret.maxY <= box.minY + available
          ? CGRect(x: box.minX, y: box.minY, width: box.width, height: available)
          : caret
      }
      let delta = target.maxY > bottom ? target.maxY - bottom : min(0, target.minY - top)
      guard abs(delta) > 1 else { return }
      let minY = -scroll.adjustedContentInset.top
      let maxY = max(minY, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
      let y = min(max(scroll.contentOffset.y + delta, minY), maxY)
      scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
    }
  }

  func makeUIView(context: Context) -> Probe {
    let probe = Probe()
    probe.isUserInteractionEnabled = false
    return probe
  }
  func updateUIView(_ view: Probe, context: Context) {}
}

private struct CardWritingBox: ViewModifier {
  @Environment(\.colorScheme) private var scheme
  let minHeight: CGFloat

  func body(content: Content) -> some View {
    content.padding(6)
      .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
      .background(Color(uiColor: scheme == .dark ? .secondarySystemBackground : .white),
                  in: RoundedRectangle(cornerRadius: 6))
      .background { CardWritingViewport() }
      .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.18), lineWidth: 1).allowsHitTesting(false) }
  }
}

struct Editor: View {
  @State var card: NoteCard
  // Keep the opening snapshot for this sheet even if a second reader
  // edits or deletes the card and SwiftUI rebuilds the surrounding list.
  @State var original: NoteCard?
  let cards: [NoteCard]
  let db: Database
  let layer: UUID?
  @Environment(\.zettelNavigation) private var zettelNavigation
  var linksOnly = false
  var wideComments = false
  @State var relations: LinkDraft
  let follow: (UUID) -> Void
  let changed: (MapHistory.Change?) throws -> Void
  let read: (NoteCard, HighlightRect?) -> Void
  var onClose: (() -> Void)? = nil
  @EnvironmentObject var store: Store
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  @State private var tagInput = ""
  @State private var addingExcerpt = false
  @State private var showingPassages = false
  @State private var expandedImage = false
  @State private var appliedRecognition = false
  private enum WritingField { case title, excerpt, notes }
  @State private var completion = InlineCompletion()
  @FocusState private var writing: WritingField?
  @State private var deck: UUID?
  @State private var formatter: NoteDraft?
  @State private var inlineDraft: NoteDraft?
  @State private var deleting = false
  @State private var addToLayer = true
  @State private var error: String?
  private var parents: [NoteCard] {
    let excluded = Set(card.allDescendants(in: cards).map(\.id) + [card.id])
    return cards.filter { !excluded.contains($0.id) }
  }
  private var titleValidation: NoteAbstractValidator.ValidationResult {
    NoteAbstractValidator.validateMindMapCardTitle(card.title, hasExcerpt: card.hasExcerptContent && (original?.isFleetingExcerpt ?? true), original: original)
  }
  private var canSave: Bool {
    // Link-only and map-anchor sheets have no editable title.
    if let original, original.title == card.title, linksOnly || MindMapLayers.isAnchor(original) { return true }
    return titleValidation.isValid
  }
  private func openNote(_ note: ZettelNote) {
    commit(note: note)
  }

  func commit(delete: Bool = false, opening: UUID? = nil, textLink: Bool = false, note: ZettelNote? = nil) {
    if !delete && !canSave {
      error = titleValidation.errorMessage
      return
    }
    do {
      var saved = card
      if !delete {
        if !(original != nil && original?.title == card.title && (linksOnly || original.map(MindMapLayers.isAnchor) == true)) {
          saved.title = NoteAbstractValidator.normalizeCardTitle(saved.title)
        }
        try inlineDraft?.apply(to: &saved)
      }
      let change = try db.transaction(immediate: true) { () -> MapHistory.Change? in
        if delete {
          guard let original else { throw DatabaseError.open("This card is no longer available.") }
          try MapCardEdit.checkUnchanged(original, stored: db.getCard(id: original.id))
          return .deletion(try db.removeNotebookCard(card))
        }
        let previousTags = Set(saved.tags)
        saved.tags = CardEditorTags.adding(tagInput, to: saved.tags, commaSeparated: true)
          .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let addedTags = saved.tags.filter { !previousTags.contains($0) }
        if !addedTags.isEmpty { RecentTagStore.record(addedTags) }
        if let opening, !textLink, try db.getCard(id: opening)?.topicId != card.topicId {
          throw DatabaseError.open("The linked card is no longer in this notebook.")
        }
        let edit = try MapCardEdit.save(saved, replacing: original, layer: addToLayer ? layer : nil,
                                        links: relations, deck: deck, in: db)
        if textLink, let opening { _ = try LinkedDestination(opening, db: db) }
        return edit.map(MapHistory.Change.editor)
      }
      try changed(change)
      if let opening { follow(opening) }
      closeEditor()
      if let note { zettelNavigation?.open(.existing(note)) }
    } catch { self.error = error.localizedDescription }
  }
  private var wantsInlineComments: Bool {
    wideComments && !linksOnly && formatter == nil && !(card.richComments ?? []).isEmpty
  }

  private func finishInlineComments() throws {
    guard let inlineDraft else { return }
    var updated = card
    try inlineDraft.apply(to: &updated)
    card = updated
    self.inlineDraft = nil
  }

  private func openFormatting() {
    do {
      try finishInlineComments()
      formatter = NoteDraft(card: card)
    } catch { self.error = error.localizedDescription }
  }

  // A user can clear the field before typing a correction. Keep the field
  // and the scan's display size stable until the draft is dismissed.
  private var showsExcerpt: Bool {
    original == nil || original?.highlightText.isEmpty == false || appliedRecognition
      || (!addingExcerpt && !card.highlightText.isEmpty)
  }

  private var excerptInput: some View {
    CardEditorSection("Excerpt") {
      let field = TextField("Excerpt", text: $card.highlightText, prompt: Text(""), axis: .vertical)
        .focused($writing, equals: .excerpt)
      if original != nil && !addingExcerpt {
        field.textFieldStyle(.plain)
          .accessibilityIdentifier("cardEditor.excerptInput")
          .foregroundStyle(writing == .excerpt ? Color.primary : Color.secondary)
          .frame(minHeight: 24, alignment: .leading)
          .modifier(CardExcerptBox())
          .background { CardWritingViewport() }
      } else {
        field.font(.system(size: 12)).lineLimit(2...12)
          .modifier(CardWritingBox(minHeight: 44))
      }
    }
  }

  private var passagePreview: some View {
    CardEditorSection("Excerpt", accessory: {
      Spacer()
      Button { showingPassages = true } label: {
        HStack(spacing: 4) {
          Text("Passages (\(card.effectiveSegments.count))")
          Image(systemName: "chevron.right").font(.caption)
        }
        .font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
      }
      .accessibilityLabel("Passages")
      .buttonStyle(.borderless)
    }) {
      CardExcerptPreview(text: card.highlightText.isEmpty ? card.passageText : card.highlightText)
        .contentShape(Rectangle())
        .onTapGesture { showingPassages = true }
    }
  }

  private func imageExcerpt(_ key: String) -> some View {
    let hasText = showsExcerpt && original != nil
    return VStack(spacing: 4) {
      HStack {
        NavigationLink {
          CardImageTextReview(key: key, topicID: card.topicId, existing: card.highlightText) {
            card.highlightText = $0
            appliedRecognition = true
            addingExcerpt = false
          }
        } label: {
          Label("Recognize Text (OCR)", systemImage: "text.viewfinder").frame(minHeight: 44)
        }
        Spacer()
        if hasText {
          Button { expandedImage.toggle() } label: {
            Image(systemName: expandedImage ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
              .frame(width: 45, height: 45).contentShape(Rectangle())
          }
          .accessibilityLabel(expandedImage ? "Collapse image" : "Expand image")
        }
      }
      .buttonStyle(.borderless).font(.subheadline)
      CardImage(key: key, topicID: card.topicId, limit: 520, displayLimit: hasText && !expandedImage ? 120 : nil)
    }
  }

  @ViewBuilder private var editorContent: some View {
    if linksOnly {
      TextLinksEditor(card: $card, db: db, showsDone: false, openNote: openNote) { commit(opening: $0, textLink: true) }
    } else {
      Form {
        Section {
          Group {
            CardEditorPalette(selection: $card.colorIndex, extended: true)
              .padding(.top, 2)
            CardEditorSection("Title") {
              if original.map(MindMapLayers.isAnchor) == true {
                Label(card.title, systemImage: "square.3.layers.3d")
                Text("Use Mind maps to rename this map or change its starting cards.").font(.caption)
              } else {
                ZStack(alignment: .topLeading) {
                  Text(card.title.isEmpty ? " " : card.title + " ")
                    .font(.system(size: 13)).lineSpacing(2)
                    .padding(.horizontal, 5).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .hidden()
                    .accessibilityHidden(true)
                  TextEditor(text: $card.title)
                    .focused($writing, equals: .title)
                    .scrollContentBackground(.hidden)
                    .accessibilityLabel("Title").accessibilityIdentifier("Title")
                    .font(.system(size: 13)).lineSpacing(2)
                }
                .frame(minHeight: 64, maxHeight: 130, alignment: .topLeading)
                .modifier(CardWritingBox(minHeight: 64))
                TitleValidationHint(result: titleValidation)
              }
            }
            if let key = card.highlightPicHash, !key.isEmpty {
              imageExcerpt(key)
                .listRowInsets(EdgeInsets(top: 9, leading: 20, bottom: 9, trailing: 20))
            }
            if original.map(MindMapLayers.isAnchor) != true {
              if card.usesPassageEditor {
                passagePreview.listRowInsets(EdgeInsets(top: 9, leading: 20, bottom: 9, trailing: 20))
              } else if showsExcerpt {
                excerptInput
              }
            }
            CardEditorSection("Comments & Notes", accessory: {
              Spacer(minLength: 4)
              Button(action: openFormatting) {
                ViewThatFits(in: .horizontal) {
                  Label("Formatted notes", systemImage: "textformat").labelStyle(.titleAndIcon).fixedSize()
                  Image(systemName: "textformat")
                }
                .font(.subheadline)
                // Keep ViewThatFits from taking half the proposed form
                // height on a fitted iPad sheet.
                .frame(minWidth: 44).frame(height: 44)
                .contentShape(Rectangle())
              }
              .buttonStyle(.borderless)
              .accessibilityLabel("Formatted notes")
            }) {
              if (card.richComments ?? []).isEmpty {
                InlineTextEditor(text: $card.notesText, label: "Comments & Notes", size: 12, scrolls: true,
                  state: completion, database: db, owner: card.id)
                  .focused($writing, equals: .notes)
                  .completionSource()
                  .modifier(CardWritingBox(minHeight: 110))
                  .frame(height: 110)
              } else if let inlineDraft, !inlineDraft.readOnly {
                NoteSurface(draft: inlineDraft, completion: completion, database: db) { text in
                  if card.notesText != text { card.notesText = text }
                }
                .frame(height: CardEditorLayout.richCommentHeight)
                .completionSource()
                .background { CardWritingViewport() }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.secondary.opacity(0.4)).allowsHitTesting(false) }
              } else {
                NotePreview(card: card).lineLimit(12)
                  .modifier(CardWritingBox(minHeight: 110))
              }
              TechnicalCommentPreview(source: card.notesText)
            }
            .listRowInsets(EdgeInsets(top: 9, leading: 20, bottom: 9, trailing: 20))
            CardEditorTags(tags: $card.tags, input: $tagInput, acceptsCommaSeparated: true, recentCards: cards)
              .background { CardWritingViewport() }
              .listRowInsets(EdgeInsets(top: 9, leading: 20, bottom: 9, trailing: 20))
            if original != nil {
              VStack(alignment: .leading, spacing: 6) {
                Divider()
                  .padding(.top, 10)
                Button(role: .destructive) { deleting = true } label: {
                  Label("Delete Note Card", systemImage: "trash")
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.red)
                .accessibilityIdentifier("Delete card")
              }
              .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 9, trailing: 20))
            }
          }
          .listRowBackground(Color.clear)
          .listRowSeparator(.hidden)
          .listRowInsets(EdgeInsets(top: 9, leading: 20, bottom: 9, trailing: 20))
        }
        if let original {
          CardZettelSection(card: original) {
            card != original || !tagInput.isEmpty || relations.hasChanges || deck != nil || inlineDraft?.changed == true
          }
          .listRowBackground(Color.clear)
          .listRowSeparator(.hidden)
          .listRowInsets(EdgeInsets(top: 9, leading: 20, bottom: 9, trailing: 20))
        }
        Section {
          if original == nil, let layer, let anchor = cards.first(where: { $0.id == layer }) {
            Toggle("Include in " + anchor.title, isOn: $addToLayer)
          }
          if let original, !showsExcerpt, !card.usesPassageEditor, !MindMapLayers.isAnchor(original) {
            if addingExcerpt { excerptInput }
            else { Button("Add excerpt") { addingExcerpt = true } }
          }

          Picker("Parent", selection: $card.groupNoteId) {
            Text("Top level").tag(UUID?.none)
            ForEach(parents) { Text(String($0.heading.prefix(60))).tag(Optional($0.id)) }
          }
          NavigationLink {
            CardLinks(draft: $relations, cards: cards, canSave: canSave) { commit(opening: $0) }
          } label: {
            LabeledContent("Card links", value: String(relations.links.count))
          }.accessibilityLabel("Card links")
          NavigationLink {
            TextLinksEditor(card: $card, db: db, openNote: openNote) { commit(opening: $0, textLink: true) }
              .onAppear {
                // Flush rich edits before appending a link to the backing text.
                do { try finishInlineComments() }
                catch { self.error = error.localizedDescription }
              }
              .onDisappear {
                if wantsInlineComments && inlineDraft == nil { inlineDraft = NoteDraft(card: card) }
              }
          } label: {
            LabeledContent("Text links", value: String(LinkField.allCases.reduce(0) {
              $0 + $1.references(card).count
            }))
          }.accessibilityLabel("Text links")
          Picker("Add to deck", selection: $deck) {
            Text("No change").tag(UUID?.none)
            ForEach(store.decks) { Text($0.title).tag(Optional($0.id)) }
          }
        } header: {
          Text("Organize").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            .textCase(nil)
        }
        .listRowBackground(Color(uiColor: scheme == .dark ? .secondarySystemBackground : .white))
        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
        if let time = card.videoStartTime, original != nil {
          let label = card.videoEndTime != nil && card.mapVideoBadge != nil
            ? "Save and play " + (card.mapVideoBadge ?? "") : "Save and open at " + time.formatted() + " seconds"
          Button(label) {
            commit()
            if error == nil { read(card, nil) }
          }
          .listRowBackground(Color(uiColor: scheme == .dark ? .secondarySystemBackground : .white))
          .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
        }
        if let page = card.startPage, card.videoStartTime == nil, original != nil,
          !card.usesPassageEditor || card.effectiveSegments.allSatisfy({ $0.rects.isEmpty })
        {
          Button("Save and read page \(page+1)") {
            commit()
            if error == nil { read(card, nil) }
          }
          .listRowBackground(Color(uiColor: scheme == .dark ? .secondarySystemBackground : .white))
          .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
        }
        if original != nil {
          CopyDeepLink(url: card.deepLinkURL)
            .listRowBackground(Color(uiColor: scheme == .dark ? .secondarySystemBackground : .white))
            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
        }
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .background(MarginNoteTheme.shelfBackground)
      .contentMargins(.top, 11, for: .scrollContent)
      .scrollDismissesKeyboard(.immediately)
      .accessibilityIdentifier("cardEditor.form")
      .navigationDestination(isPresented: $showingPassages) {
        PassageEditor(card: $card, canSave: canSave) { line in
          commit()
          if error == nil { read(card, line) }
        }
      }
      .toolbarBackground(MarginNoteTheme.control, for: .navigationBar)
      .toolbarBackground(.visible, for: .navigationBar)
      .navigationTitle(original == nil ? "New card" : "Edit Card").navigationBarTitleDisplayMode(
        .inline
      )
    }
  }
  var body: some View {
    if #available(iOS 18.0, *) {
      let fit = wideComments && !linksOnly
      let size = (card.richComments ?? []).isEmpty ? CardEditorLayout.plainSize : CardEditorLayout.richSize
      editor.frame(idealWidth: size.width, idealHeight: size.height)
        .presentationSizing(.automatic.fitted(horizontal: fit, vertical: fit))
    } else {
      editor
    }
  }

  private var editorHandlesKeys: Bool { !deleting && error == nil && formatter?.applyError == nil }

  // Both sheets share these actions so dismissing one cannot unregister
  // the other's keyboard shortcut.
  private func cancelEditor() {
    guard editorHandlesKeys else { return }
    if formatter != nil { formatter = nil }
    else { closeEditor() }
  }

  private func closeEditor() {
    if let onClose { onClose() } else { dismiss() }
  }

  private func saveEditor() {
    guard editorHandlesKeys else { return }
    if let formatter {
      do {
        var updated = card
        try formatter.apply(to: &updated)
        card = updated
        self.formatter = nil
      } catch { formatter.applyError = error.localizedDescription }
    } else if canSave {
      commit()
    }
  }

  private var editor: some View {
    NavigationStack {
      editorContent
      .completionPanel(completion)
      .toolbar {
        if writing != nil {
          ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button("Done") { writing = nil }.accessibilityIdentifier("cardEditor.finishTyping")
          }
        }
        ToolbarItem(placement: .cancellationAction) {
          Button(action: cancelEditor) {
            Text("Cancel").fixedSize(horizontal: true, vertical: false)
          }
          .keyboardShortcut(editorHandlesKeys ? .cancelAction : nil)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(action: saveEditor) {
            Text("Save").fixedSize(horizontal: true, vertical: false)
          }
          .buttonStyle(.borderedProminent).tint(.blue).controlSize(.small)
          .keyboardShortcut(editorHandlesKeys ? .defaultAction : nil)
          .disabled(formatter == nil && !canSave)
        }
      }
      .sheet(item: $formatter) { draft in
        FormattedEditor(draft: draft, database: db, cancel: cancelEditor, apply: saveEditor)
      }
      .onChange(of: wantsInlineComments, initial: true) { _, wanted in
        if wanted {
          if inlineDraft == nil { inlineDraft = NoteDraft(card: card) }
        } else {
          do { try finishInlineComments() }
          catch { self.error = error.localizedDescription }
        }
      }
      .confirmationDialog("Delete this card?", isPresented: $deleting) {
        Button("Delete card", role: .destructive) { commit(delete: true) }
      }
    }
    .alert(
      "Could not save", isPresented: Binding(get: { error != nil }, set: { _ in error = nil })
    ) {
      Button("OK") {}
    } message: {
      Text(error ?? "")
    }
  }
}

// Coordinates structural mind map frame interpolation (fold/unfold, drop/cancel
// settle) so cards, fold buttons, and Canvas connectors share one progress scalar.
@MainActor @Observable
private final class MapFrameMotion {
  struct ActiveTransition {
    let previousFrames: [UUID: CGRect]
    let progress: CGFloat
    let fallbackParents: [UUID: UUID]
    let cameraShift: CGPoint
    let anchorID: UUID?
  }

  private enum PendingKind {
    case fold(UUID, wasFolded: Bool)
    case move(UUID)
    case freeformDrop(UUID)
  }

  private struct Pending {
    let kind: PendingKind
    let sourceFrames: [UUID: CGRect]
    let sourceCount: Int
    let sourceSnapshot: MobileMapProjection
    let sourceOrigin: CGPoint
    let sourceScale: CGFloat
    let sourceCameraShift: CGPoint

    var foldAnchorID: UUID? {
      if case .fold(let id, _) = kind { return id }
      return nil
    }

    func matches(_ snapshot: MobileMapProjection) -> Bool {
      guard sourceSnapshot !== snapshot else { return false }
      switch kind {
      case .fold(let id, let wasFolded):
        return snapshot.visible.first(where: { $0.id == id })?.isFolded != wasFolded
      case .move(let id):
        guard let old = sourceFrames[id], let new = snapshot.placement.tree.frames[id] else {
          return sourceFrames[id] != snapshot.placement.tree.frames[id]
        }
        return abs(old.minX - new.minX) > 0.5 || abs(old.minY - new.minY) > 0.5
      case .freeformDrop:
        return snapshot.source != sourceSnapshot.source
      }
    }
  }

  private(set) var previousFrames: [UUID: CGRect] = [:]
  private(set) var progress: CGFloat = 1
  private(set) var cameraShift: CGPoint = .zero
  @ObservationIgnored private var activeFallbackParents: [UUID: UUID] = [:]
  @ObservationIgnored private var activeAnchorID: UUID?
  @ObservationIgnored private var renderedProgress: CGFloat = 1
  @ObservationIgnored private var pending: Pending?
  @ObservationIgnored private var animationID: UInt64 = 0
  @ObservationIgnored private var settleTask: Task<Void, Never>?
  @ObservationIgnored private weak var paperProbe: MapPaperOrigin.Probe?
  @ObservationIgnored private weak var scrollPosition: MapScrollPosition?
  @ObservationIgnored private var recentFoldAnchor: UUID?

  func attach(probe: MapPaperOrigin.Probe, position: MapScrollPosition) {
    paperProbe = probe
    scrollPosition = position
  }

  func isSuppressingRecenter(for id: UUID?) -> Bool {
    id != nil && recentFoldAnchor == id
  }

  func clearRecentFoldAnchor() { recentFoldAnchor = nil }

  func recordRendered(_ value: CGFloat) { renderedProgress = value }

  private func currentCameraShift() -> CGPoint {
    guard !previousFrames.isEmpty, renderedProgress < 0.9999, cameraShift != .zero else { return .zero }
    let remaining = 1 - max(0, min(1, renderedProgress))
    return CGPoint(x: cameraShift.x * remaining, y: cameraShift.y * remaining)
  }

  private func currentEffectiveOrigin() -> CGPoint {
    let base = scrollPosition?.origin ?? .zero
    let scale = max(0.001, scrollPosition?.scale ?? 1)
    let shift = currentCameraShift()
    return CGPoint(x: base.x + shift.x * scale, y: base.y + shift.y * scale)
  }

  private static func framesChanged(_ lhs: [UUID: CGRect], _ rhs: [UUID: CGRect]) -> Bool {
    guard lhs.count == rhs.count else { return true }
    return lhs.contains { id, a in
      guard let b = rhs[id] else { return true }
      return abs(a.minX - b.minX) > 0.5 || abs(a.minY - b.minY) > 0.5 ||
        abs(a.width - b.width) > 0.5 || abs(a.height - b.height) > 0.5
    }
  }

  static func fallbackOrigin(
    for id: UUID, from previous: [UUID: CGRect], to target: [UUID: CGRect], parents: [UUID: UUID]
  ) -> CGPoint? {
    var visited = Set<UUID>()
    var current = parents[id]
    while let parent = current, visited.insert(parent).inserted {
      if let rect = previous[parent] { return rect.origin }
      current = parents[parent]
    }
    return parents[id].flatMap { target[$0]?.origin }
  }

  private func displayFrames(resting: [UUID: CGRect], drag: FreeformDrag, extra: (UUID, CGSize)? = nil) -> [UUID: CGRect] {
    let previous = previousFrames
    let parents = activeFallbackParents
    var result = (renderedProgress < 0.9999 && !previous.isEmpty)
      ? MindMapFrameInterpolator.interpolate(from: previous, to: resting, progress: renderedProgress) {
          Self.fallbackOrigin(for: $0, from: previous, to: resting, parents: parents)
        }
      : resting
    if let (id, offset) = extra ?? drag.cardID.map({ ($0, drag.offset) }), let frame = result[id] {
      result[id] = frame.offsetBy(dx: offset.width, dy: offset.height)
    }
    return result
  }

  func transition(for snapshot: MobileMapProjection, reduceMotion: Bool) -> ActiveTransition {
    if let pending,
       MotionTokens.shouldAnimateStructure(visibleCardCount: max(pending.sourceCount, snapshot.rows.count), reduceMotion: reduceMotion) {
      let holdDrop = if case .freeformDrop = pending.kind { pending.sourceSnapshot === snapshot } else { false }
      if holdDrop || (pending.matches(snapshot) && Self.framesChanged(pending.sourceFrames, snapshot.placement.tree.frames)) {
        return ActiveTransition(
          previousFrames: pending.sourceFrames,
          progress: 0,
          fallbackParents: [:],
          cameraShift: pending.sourceCameraShift,
          anchorID: pending.foldAnchorID
        )
      }
    }
    if !previousFrames.isEmpty, progress < 0.9999 || renderedProgress < 0.9999,
       MotionTokens.shouldAnimateStructure(visibleCardCount: snapshot.rows.count, reduceMotion: reduceMotion) {
      return ActiveTransition(
        previousFrames: previousFrames,
        progress: progress,
        fallbackParents: activeFallbackParents,
        cameraShift: cameraShift,
        anchorID: activeAnchorID
      )
    }
    return ActiveTransition(previousFrames: [:], progress: 1, fallbackParents: [:], cameraShift: .zero, anchorID: nil)
  }

  func expectFold(card: NoteCard, snapshot: MobileMapProjection, drag: FreeformDrag, reduceMotion: Bool) {
    recentFoldAnchor = card.id
    stage(.fold(card.id, wasFolded: card.isFolded), snapshot: snapshot, drag: drag, release: nil, reduceMotion: reduceMotion)
  }

  func expectDrop(cardID: UUID, snapshot: MobileMapProjection, drag: FreeformDrag, releaseOffset: CGSize? = nil, reduceMotion: Bool) {
    clearRecentFoldAnchor()
    let release: (UUID, CGSize)? = if let releaseOffset, abs(releaseOffset.width) > 0.5 || abs(releaseOffset.height) > 0.5 {
      (cardID, releaseOffset)
    } else { nil }
    stage(release == nil ? .move(cardID) : .freeformDrop(cardID), snapshot: snapshot, drag: drag, release: release, reduceMotion: reduceMotion)
  }

  private func stage(_ kind: PendingKind, snapshot: MobileMapProjection, drag: FreeformDrag, release: (UUID, CGSize)?, reduceMotion: Bool) {
    let isFold: Bool = if case .fold = kind { true } else { false }
    // Always record folds so large maps and Reduce Motion still preserve the tapped parent's screen position.
    if !isFold && !MotionTokens.shouldAnimateStructure(visibleCardCount: snapshot.rows.count, reduceMotion: reduceMotion) {
      cancel()
      return
    }
    settleTask?.cancel()
    settleTask = nil
    let resting = snapshot.placement.tree.frames
    let source = displayFrames(resting: resting, drag: drag, extra: release)
    pending = Pending(
      kind: kind,
      sourceFrames: source,
      sourceCount: snapshot.rows.count,
      sourceSnapshot: snapshot,
      sourceOrigin: currentEffectiveOrigin(),
      sourceScale: max(0.001, scrollPosition?.scale ?? 1),
      sourceCameraShift: isFold ? currentCameraShift() : .zero
    )
    animationID &+= 1
    let token = animationID
    if release != nil {
      // Settle back if the drop snapped to the card's existing slot (no new snapshot).
      settleTask = Task { @MainActor [weak self] in
        do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
        guard let self, self.animationID == token, let active = self.pending else { return }
        self.begin(from: active.sourceFrames, to: resting, oldCount: active.sourceCount,
                   newCount: active.sourceCount, parents: [:], anchorID: nil,
                   initialShift: .zero, waitForContentResize: nil, reduceMotion: reduceMotion)
      }
    }
  }

  func consumePending(for snapshot: MobileMapProjection, reduceMotion: Bool) {
    guard let active = pending else {
      cancel()
      return
    }
    if !active.matches(snapshot) {
      // Keep a pending fold alive across an unrelated snapshot refresh as long as the card remains visible.
      if let anchorID = active.foldAnchorID, snapshot.visible.contains(where: { $0.id == anchorID }) {
        return
      }
      pending = nil
      cancel()
      return
    }
    // Suppress only the redundant focus callbacks from this fold's update.
    // A later link or keyboard request must be able to target the same card.
    if let id = active.foldAnchorID {
      DispatchQueue.main.async { [weak self] in
        guard let self, self.pending == nil, self.recentFoldAnchor == id else { return }
        self.clearRecentFoldAnchor()
      }
    }
    pending = nil
    settleTask?.cancel()
    settleTask = nil

    let newFrames = snapshot.placement.tree.frames
    let parents = Dictionary(uniqueKeysWithValues: snapshot.visible.compactMap { c in c.groupNoteId.map { (c.id, $0) } })
    let shouldAnimate = MotionTokens.shouldAnimateStructure(
      visibleCardCount: max(active.sourceCount, snapshot.rows.count),
      reduceMotion: reduceMotion
    ) && Self.framesChanged(active.sourceFrames, newFrames)

    guard let anchorID = active.foldAnchorID,
          let oldFrame = active.sourceFrames[anchorID],
          let newFrame = newFrames[anchorID] else {
      begin(from: active.sourceFrames, to: newFrames, oldCount: active.sourceCount,
            newCount: snapshot.rows.count, parents: parents, anchorID: nil,
            initialShift: .zero, waitForContentResize: nil, reduceMotion: reduceMotion)
      return
    }

    let scale = active.sourceScale
    let oldAnchor = MindMapBranchGeometry.foldCenter(oldFrame)
    let newAnchor = MindMapBranchGeometry.foldCenter(newFrame)
    let screenPoint = CGPoint(
      x: active.sourceOrigin.x + oldAnchor.x * scale,
      y: active.sourceOrigin.y + oldAnchor.y * scale
    )
    let newPaperPoint = CGPoint(x: newAnchor.x * scale, y: newAnchor.y * scale)
    let newContentWidth = (snapshot.bounds.isNull ? 0 : snapshot.bounds.maxX) + 40
    let newContentHeight = (snapshot.bounds.isNull ? 0 : snapshot.bounds.maxY) + 40

    guard let probe = paperProbe,
          let placement = probe.placeUnclamped(
            newPaperPoint,
            at: screenPoint,
            expectedContent: CGSize(width: newContentWidth, height: newContentHeight),
            scale: scale
          ) else {
      begin(from: active.sourceFrames, to: newFrames, oldCount: active.sourceCount,
            newCount: snapshot.rows.count, parents: parents, anchorID: anchorID,
            initialShift: .zero, waitForContentResize: nil, reduceMotion: reduceMotion)
      return
    }

    scrollPosition?.origin = placement.appliedOrigin
    let needsRetry = placement.needsContentResize
    let retry: (() -> CGPoint?)? = needsRetry ? { [weak probe, weak position = scrollPosition] in
      guard let probe,
            let updated = probe.placeUnclamped(
              newPaperPoint,
              at: screenPoint,
              expectedContent: CGSize(width: newContentWidth, height: newContentHeight),
              scale: scale
            ) else { return nil }
      position?.origin = updated.appliedOrigin
      return updated.appliedOrigin
    } : nil

    if !shouldAnimate {
      cancel()
      if let retry {
        animationID &+= 1
        let token = animationID
        DispatchQueue.main.async { [weak self] in
          guard let self, self.animationID == token else { return }
          _ = retry()
        }
      }
      return
    }

    let shift0 = CGPoint(
      x: (active.sourceOrigin.x - placement.appliedOrigin.x) / scale,
      y: (active.sourceOrigin.y - placement.appliedOrigin.y) / scale
    )
    begin(from: active.sourceFrames, to: newFrames, oldCount: active.sourceCount,
          newCount: snapshot.rows.count, parents: parents, anchorID: anchorID,
          initialShift: shift0, waitForContentResize: retry.map { fn in
            {
              guard let applied = fn() else { return nil }
              return CGPoint(
                x: (active.sourceOrigin.x - applied.x) / scale,
                y: (active.sourceOrigin.y - applied.y) / scale
              )
            }
          }, reduceMotion: reduceMotion)
  }

  func settleCancel(cardID: UUID, offset: CGSize, snapshot: MobileMapProjection, reduceMotion: Bool) {
    let resting = snapshot.placement.tree.frames
    guard abs(offset.width) > 0.5 || abs(offset.height) > 0.5,
          MotionTokens.shouldAnimateStructure(visibleCardCount: snapshot.rows.count, reduceMotion: reduceMotion),
          let frame = resting[cardID] else { return }
    var release = resting
    release[cardID] = frame.offsetBy(dx: offset.width, dy: offset.height)
    begin(from: release, to: resting, oldCount: snapshot.rows.count, newCount: snapshot.rows.count,
          parents: [:], anchorID: nil, initialShift: .zero, waitForContentResize: nil, reduceMotion: reduceMotion)
  }

  func interruptForDrag() {
    clearRecentFoldAnchor()
    guard pending != nil || !previousFrames.isEmpty || progress < 0.9999 || cameraShift != .zero else { return }
    cancel()
  }

  func cancel() {
    settleTask?.cancel()
    settleTask = nil
    pending = nil
    animationID &+= 1
    if !previousFrames.isEmpty { previousFrames = [:] }
    if !activeFallbackParents.isEmpty { activeFallbackParents = [:] }
    activeAnchorID = nil
    if cameraShift != .zero { cameraShift = .zero }
    if progress != 1 { progress = 1 }
    renderedProgress = 1
  }

  private func begin(
    from oldFrames: [UUID: CGRect], to newFrames: [UUID: CGRect],
    oldCount: Int, newCount: Int, parents: [UUID: UUID],
    anchorID: UUID?, initialShift: CGPoint,
    waitForContentResize: (() -> CGPoint?)?,
    reduceMotion: Bool
  ) {
    settleTask?.cancel()
    settleTask = nil
    pending = nil
    guard !oldFrames.isEmpty, Self.framesChanged(oldFrames, newFrames),
          MotionTokens.shouldAnimateStructure(visibleCardCount: max(oldCount, newCount), reduceMotion: reduceMotion) else {
      cancel()
      return
    }
    previousFrames = oldFrames
    activeFallbackParents = parents
    activeAnchorID = anchorID
    cameraShift = initialShift
    progress = 0
    renderedProgress = 0
    animationID &+= 1
    let token = animationID
    DispatchQueue.main.async { [weak self] in
      guard let self, self.animationID == token else { return }
      if let waitForContentResize, let updatedShift = waitForContentResize() {
        self.cameraShift = updatedShift
      }
      withAnimation(MotionTokens.structure, completionCriteria: .removed) {
        self.progress = 1
      } completion: {
        guard self.animationID == token else { return }
        self.previousFrames = [:]
        self.activeFallbackParents = [:]
        self.activeAnchorID = nil
        self.cameraShift = .zero
      }
    }
  }
}

// Only the active card and its connectors observe translation during a drag.
@Observable private final class FreeformDrag {
  var cardID: UUID?
  var offset = CGSize.zero
}

private struct MapConnectors: View {
  let nodes: [MindMapBranchGeometry.Node]
  let links: [CardLink]
  let frames: [UUID: CGRect]
  var animatedFrames: [UUID: CGRect]? = nil
  var previousFrames: [UUID: CGRect]? = nil
  var appearingOpacity: CGFloat = 1
  let drag: FreeformDrag
  let scale: CGFloat
  @State private var branches: [MindMapBranchGeometry] = []
  private struct BranchLayout: Equatable {
    let nodes: [MindMapBranchGeometry.Node]
    let frames: [UUID: CGRect]
  }
  @State private var bleed: CGFloat = 0
  @State private var restingPaths: [UUID: ReferenceLinkGeometry.Geometry] = [:]
  private struct ReferenceLayout: Equatable {
    let links: [CardLink]
    let frames: [UUID: CGRect]
  }
  let searching: Bool
  let matches: Set<UUID>

  var body: some View {
    let moving = drag.cardID
    ZStack {
      if let animatedFrames {
        layer(branches, links, animatedFrames: animatedFrames, previousFrames: previousFrames, appearingOpacity: appearingOpacity)
      } else if let moving {
        // Keep the resting connectors in their own drawing layer. Only
        // edges incident on this card redraw as the finger moves.
        layer(branches.filter { $0.sourceID != moving && $0.targetID != moving },
              links.filter { $0.sourceCardId != moving && $0.targetCardId != moving })
        layer(branches.filter { $0.sourceID == moving || $0.targetID == moving },
              links.filter { $0.sourceCardId == moving || $0.targetCardId == moving }, drag: drag)
      } else {
        layer(branches, links)
      }
    }.allowsHitTesting(false)
    .onChange(of: BranchLayout(nodes: nodes, frames: frames), initial: true) { _, layout in
      branches = MindMapBranchGeometry.build(nodes: layout.nodes, frames: layout.frames)
    }
    .onChange(of: ReferenceLayout(links: links, frames: frames), initial: true) { _, layout in
      let paths = ReferenceLinkGeometry.paths(links: layout.links, frames: layout.frames)
      restingPaths = paths
      // A curve can clear every card by leaving the paper. Grow only
      // the drawing surface, never the scroll content or its saved origin.
      let outer = paths.values.reduce(CGRect.null) { bounds, geometry in
        bounds.union(geometry.path.boundingBoxOfPath).union(geometry.pill ?? .null)
      }
      if outer.isNull { bleed = 0 }
      else {
        let paper = layout.frames.values.reduce(CGRect.null) { $0.union($1) }
        bleed = max(0, -outer.minX, -outer.minY, outer.maxX - paper.maxX, outer.maxY - paper.maxY) + 4
      }
    }
  }

  private func layer(_ branches: [MindMapBranchGeometry], _ links: [CardLink],
                     drag: FreeformDrag? = nil, animatedFrames: [UUID: CGRect]? = nil,
                     previousFrames: [UUID: CGRect]? = nil, appearingOpacity: CGFloat = 1) -> some View {
    MapConnectorLayer(branches: branches, links: links, peers: self.links, frames: frames,
                      animatedFrames: animatedFrames, previousFrames: previousFrames, appearingOpacity: appearingOpacity,
                      drag: drag, restingPaths: restingPaths, bleed: bleed, scale: scale,
                      searching: searching, matches: matches)
  }
}

private struct MapConnectorLayer: View {
  let branches: [MindMapBranchGeometry]
  let links: [CardLink]
  let peers: [CardLink]
  let frames: [UUID: CGRect]
  let animatedFrames: [UUID: CGRect]?
  let previousFrames: [UUID: CGRect]?
  let appearingOpacity: CGFloat
  let drag: FreeformDrag?
  let restingPaths: [UUID: ReferenceLinkGeometry.Geometry]
  let bleed: CGFloat
  let scale: CGFloat
  let searching: Bool
  let matches: Set<UUID>

  var body: some View {
    let animating = animatedFrames != nil
    let moving = drag?.cardID
    let offset = drag?.offset ?? .zero
    func frame(_ id: UUID) -> CGRect? {
      if let animatedFrames { return animatedFrames[id] }
      guard let card = frames[id] else { return nil }
      return id == moving ? card.offsetBy(dx: offset.width, dy: offset.height) : card
    }
    return Canvas { context, _ in
      context.translateBy(x: bleed, y: bleed)
      for branch in branches {
        if animating {
          guard frame(branch.sourceID) != nil,
                branch.targetID.map({ frame($0) != nil }) ?? true else { continue }
        }
        let path = (moving == nil && !animating) ? branch : branch.moving(frameFor: frame)
        let dimmed = searching && branch.targetID.map { !matches.contains($0) && !matches.contains(branch.sourceID) } == true
        if animating, let targetID = branch.targetID, let previousFrames, previousFrames[targetID] == nil {
          var faded = context
          faded.opacity = appearingOpacity
          path.draw(in: faded, scale: scale, dimmed: dimmed)
        } else {
          path.draw(in: context, scale: scale, dimmed: dimmed)
        }
      }
      for link in links {
        if animating {
          guard frame(link.sourceCardId) != nil, frame(link.targetCardId) != nil else { continue }
        }
        let geometry = (moving == nil && !animating) ? restingPaths[link.id]
          : ReferenceLinkGeometry.make(link: link, links: peers, frameFor: frame)
        if animating, let previousFrames,
           previousFrames[link.sourceCardId] == nil || previousFrames[link.targetCardId] == nil {
          var faded = context
          faded.opacity = appearingOpacity
          geometry?.draw(in: faded, scale: scale)
        } else {
          geometry?.draw(in: context, scale: scale)
        }
      }
    }.padding(-bleed)
  }
}

private struct MovableCard: ViewModifier {
  let card: NoteCard
  let scale: CGFloat
  let drag: FreeformDrag
  let select: () -> Void
  let onStart: () -> Void
  let onDrop: (CGSize, CGSize) -> Void
  let onCancel: (CGSize) -> Void
  @GestureState private var dragging = false

  func body(content: Content) -> some View {
    // Move the drawing inside a fixed gesture target. A short horizontal
    // drag must keep tracking while the card moves away from its origin.
    content
      .offset(drag.cardID == card.id ? drag.offset : .zero)
      .contentShape(Rectangle())
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("Move " + card.heading)
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { select() }
      .accessibilityAction(named: "Move left") { nudge(x: -20, y: 0) }
      .accessibilityAction(named: "Move right") { nudge(x: 20, y: 0) }
      .accessibilityAction(named: "Move up") { nudge(x: 0, y: -20) }
      .accessibilityAction(named: "Move down") { nudge(x: 0, y: 20) }
      .onTapGesture { select() }
      .highPriorityGesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
        .updating($dragging) { _, state, _ in state = true }
        .onChanged { value in
          onStart()
          if drag.cardID != card.id {
            select()
            drag.cardID = card.id
          }
          drag.offset = CGSize(width: value.translation.width / scale, height: value.translation.height / scale)
        }
        .onEnded { value in
          let delta = CGSize(width: value.translation.width / scale, height: value.translation.height / scale)
          clearDrag(cancelled: false)
          onDrop(value.translation, delta)
        })
      .onChange(of: dragging) { _, active in if !active { clearDrag(cancelled: true) } }
      .onDisappear { clearDrag(cancelled: false) }
  }

  private func nudge(x: CGFloat, y: CGFloat) {
    select()
    let translation = CGSize(width: x * scale, height: y * scale)
    onDrop(translation, .zero)
  }

  private func clearDrag(cancelled: Bool) {
    if drag.cardID == card.id {
      let delta = drag.offset
      drag.cardID = nil
      drag.offset = .zero
      if cancelled { onCancel(delta) }
    }
  }
}

// Mac stores the view-space location of the unshifted canvas origin.
struct MapViewportLocation: Equatable {
  let pan: CGPoint
  let zoom: CGFloat

  init?(x: Double?, y: Double?, zoom: Double?) {
    guard let x, let y, let zoom, x.isFinite, y.isFinite, zoom.isFinite, zoom > 0 else { return nil }
    pan = CGPoint(x: x, y: y)
    self.zoom = min(3, zoom)
  }

  init(origin: CGPoint, scale: CGFloat, inset: CGPoint) {
    pan = CGPoint(x: origin.x + inset.x * scale, y: origin.y + inset.y * scale)
    zoom = scale
  }

  func paperOrigin(inset: CGPoint) -> CGPoint {
    CGPoint(x: pan.x - inset.x * zoom, y: pan.y - inset.y * zoom)
  }
}

@MainActor final class NotebookMapViewport {
  let documentMD5: String?
  private let topicID: UUID
  private let db: Database
  private let report: (Error) -> Void
  private(set) var location: MapViewportLocation?
  private var persisted: MapViewportLocation?
  private var pending: Task<Void, Never>?
  private var closed = false

  init(topic: Topic, document: Document?, db: Database, report: @escaping (Error) -> Void) {
    self.db = db
    self.report = report
    topicID = topic.id
    documentMD5 = document?.md5
    location = MapViewportLocation(x: document?.mindPanX, y: document?.mindPanY, zoom: document?.mindZoomScale)
      ?? MapViewportLocation(x: topic.mindPanX, y: topic.mindPanY, zoom: topic.mindZoomScale)
    persisted = location
  }

  func record(_ next: MapViewportLocation) {
    guard !closed, next != location else { return }
    location = next
    guard pending == nil else { return }
    pending = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
      self?.flush()
    }
  }

  func flush() {
    pending?.cancel()
    pending = nil
    guard let location, location != persisted else { return }
    do {
      try db.transaction {
        if let documentMD5 {
          try db.updateDocumentMindMapPosition(md5: documentMD5, panX: location.pan.x, panY: location.pan.y, zoomScale: location.zoom)
        }
        try db.updateTopicMindMapPosition(id: topicID, panX: location.pan.x, panY: location.pan.y, zoomScale: location.zoom)
      }
      persisted = location
    } catch { report(error) }
  }

  func close() {
    flush()
    closed = true
  }
}

// ScrollViewReader aligns the same fractional point in the content and
// viewport. Divide the desired offset by the scrollable distance on each axis.
struct MapScrollGeometry {
  let content: CGSize
  let viewport: CGSize
  let scale: CGFloat

  // Half a viewport on every side lets even an edge card reach the center.
  var inset: CGSize { CGSize(width: viewport.width / 2, height: viewport.height / 2) }

  var scrollSize: CGSize {
    CGSize(width: max(content.width * scale, viewport.width) + viewport.width,
           height: max(content.height * scale, viewport.height) + viewport.height)
  }

  func scrollPoint(_ canvas: CGPoint) -> CGPoint {
    CGPoint(x: canvas.x * scale + inset.width, y: canvas.y * scale + inset.height)
  }

  func canvasPoint(_ scroll: CGPoint) -> CGPoint {
    CGPoint(x: (scroll.x - inset.width) / scale, y: (scroll.y - inset.height) / scale)
  }

  func inlineTitleFocus(in card: CGRect, reservingLayer: Bool) -> CGPoint {
    // The keyboard can leave just enough paper to retain the layer picker
    // while a centered card would put its title under the picker's hit area.
    let top = reservingLayer ? MapCornerLayout.toolbarTop : 0
    let clearance = (viewport.height / 2 - top) / scale
    let header = min(card.height / 2, 14)
    let offset = card.height * scale > viewport.height
      ? header : min(card.height / 2, max(header, clearance))
    return CGPoint(x: card.midX, y: card.minY + offset)
  }

  func anchor(center: CGPoint, at location: UnitPoint = .center) -> UnitPoint {
    func fraction(_ point: CGFloat, length: CGFloat, window: CGFloat, alignment: CGFloat) -> CGFloat {
      let travel = length - window
      guard travel > 0 else { return 0 }
      return min(1, max(0, (point - window * alignment) / travel))
    }
    let point = scrollPoint(center)
    return UnitPoint(x: fraction(point.x, length: scrollSize.width, window: viewport.width, alignment: location.x),
                     y: fraction(point.y, length: scrollSize.height, window: viewport.height, alignment: location.y))
  }

  // At 33% zoom half a viewport can span many columns of long cards.
  // Keep a bounded overscan margin in map points, independent of zoom.
  static func renderRegion(around visible: CGRect) -> CGRect {
    visible.insetBy(dx: -min(220, visible.width / 2), dy: -min(320, visible.height / 2))
  }

  func visible(origin: CGPoint) -> CGRect {
    CGRect(x: -origin.x / scale, y: -origin.y / scale,
           width: viewport.width / scale, height: viewport.height / scale)
  }
}

// Install these on blank paper so a card keeps its own taps, drag and menu.
private struct MapPaperMenuGesture: UIViewRepresentable {
  let open: (CGPoint) -> Void

  final class Paper: UIView {
    var open: ((CGPoint) -> Void)?

    @objc func held(_ press: UILongPressGestureRecognizer) {
      if press.state == .began { open?(press.location(in: self)) }
    }

    @objc func secondaryClicked(_ click: UITapGestureRecognizer) { open?(click.location(in: self)) }
  }

  func makeUIView(context: Context) -> Paper {
    let paper = Paper()
    paper.addGestureRecognizer(UILongPressGestureRecognizer(target: paper, action: #selector(Paper.held)))
    let click = UITapGestureRecognizer(target: paper, action: #selector(Paper.secondaryClicked))
    click.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
    click.buttonMaskRequired = .secondary
    paper.addGestureRecognizer(click)
    return paper
  }

  func updateUIView(_ view: Paper, context: Context) { view.open = open }
}

// Observe touch-down without winning a gesture. SwiftUI still arbitrates
// taps, title editing, links and drags. One transient ring per scroll view
// avoids invalidating the map or waiting for the title's double-tap timeout.
final class MapTouchFeedback: UIGestureRecognizer {
  struct Hit {
    let id: UUID
    let frame: CGRect
    let scale: CGFloat
  }

  weak var paper: MapPaperOrigin.PaperView?
  private var start: CGPoint?
  private var ring: CAShapeLayer?
  private var expiry: Task<Void, Never>?

  override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    clear()
    guard start == nil, touches.count == 1, let touch = touches.first,
          let paper, let scroll = view as? UIScrollView, !scroll.isDecelerating,
          let hit = paper.cardAt?(touch.location(in: paper)), hit.id != paper.selection else {
      state = .failed
      return
    }
    start = touch.location(in: nil)
    show(hit, in: scroll, from: paper, timestamp: touch.timestamp)
  }

  func show(_ hit: Hit, in scroll: UIScrollView, from paper: UIView, timestamp: TimeInterval) {
    let outline = CAShapeLayer()
    outline.frame = paper.convert(hit.frame, to: scroll)
    outline.contentsScale = scroll.traitCollection.displayScale
    outline.fillColor = nil
    outline.strokeColor = UIColor(MarginNoteTheme.cursorBlue).cgColor
    outline.lineWidth = max(1, 1.5 * hit.scale)
    outline.lineDashPattern = [NSNumber(value: Double(4 * hit.scale)), NSNumber(value: Double(3 * hit.scale))]
    let inset = outline.lineWidth / 2
    outline.path = UIBezierPath(roundedRect: outline.bounds.insetBy(dx: inset, dy: inset),
                                cornerRadius: max(0, 7 * hit.scale - inset)).cgPath
    outline.zPosition = 1
    scroll.layer.addSublayer(outline)
    ring = outline
    if MapSelectionSample.enabled {
      MapFrameSample.observe(outline, since: timestamp)
      MapSelectionSample.begin(hit.id, at: timestamp)
    }
    // Long presses, links and cancelled title taps may never select a card.
    expiry = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
      self?.clear()
    }
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let start, let point = touches.first?.location(in: nil),
          hypot(point.x - start.x, point.y - start.y) <= 8 else {
      clear()
      state = .failed
      return
    }
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    if start != nil { MapSelectionSample.release(at: event.timestamp) }
    start = nil // Keep the ring until the committed selection replaces it.
    state = .failed
  }

  override func reset() {
    if start != nil { clear() }
    start = nil
    super.reset()
  }

  func clear() {
    expiry?.cancel()
    expiry = nil
    ring?.removeFromSuperlayer()
    ring = nil
  }

}

// Opt-in, on-device diagnostics. Follow the toolbar's backing view and
// the linked line inside PDFKit's actual scrolling viewport. A visible
// destination does not imply that all high-resolution tiles have finished.
@MainActor final class MapSelectionSample {
  static let enabled = ProcessInfo.processInfo.arguments.contains("-measureCardFeedback")
  private static var active: MapSelectionSample?
  private let id: UUID
  private let down: TimeInterval
  private var up: TimeInterval?
  private var navigation: TimeInterval?
  private weak var toolbar: UIView?
  private weak var pdf: PDFView?
  private weak var page: PDFPage?
  private var line = CGRect.null
  private var toolbarTime: TimeInterval?
  private var pageTime: TimeInterval?

  private init(_ id: UUID, at timestamp: TimeInterval) {
    self.id = id
    down = timestamp
  }

  static func begin(_ id: UUID, at timestamp: TimeInterval) {
    let sample = MapSelectionSample(id, at: timestamp)
    active = sample
    CADisplayLink(target: sample, selector: #selector(frame(_:))).add(to: .main, forMode: .common)
  }

  static func release(at timestamp: TimeInterval) {
    if active?.up == nil { active?.up = timestamp }
  }

  static func navigate(_ id: UUID, view: PDFView, page: PDFPage, rect: CGRect) {
    guard let sample = active, sample.id == id else { return }
    sample.pdf = view
    sample.page = page
    sample.line = rect
    sample.navigation = CACurrentMediaTime()
  }

  struct Marker: UIViewRepresentable {
    let id: UUID
    func makeUIView(context: Context) -> UIView { UIView() }
    func updateUIView(_ view: UIView, context: Context) {
      if active?.id == id { active?.toolbar = view }
    }
  }

  @objc private func frame(_ link: CADisplayLink) {
    guard Self.active === self else { link.invalidate(); return }
    let time = link.timestamp
    if toolbarTime == nil, let toolbar, let window = toolbar.window,
       let layer = toolbar.layer.presentation(), !layer.bounds.isEmpty,
       layer.convert(layer.bounds, to: window.layer.presentation()).intersects(window.bounds) {
      toolbarTime = time
    }
    if pageTime == nil, let navigation, time >= navigation,
       let pdf, let page, page.document === pdf.document,
       let scroll = pdf.documentView?.enclosingScroll, let viewport = scroll.layer.presentation() {
      let rect = pdf.convert(pdf.convert(line, from: page), to: scroll)
      if viewport.bounds.intersects(rect) { pageTime = time }
    }
    guard toolbarTime != nil && pageTime != nil || time - down > 1.5 else { return }
    func ms(_ t: TimeInterval?) -> Int { t.map { Int((($0 - (up ?? down)) * 1000).rounded()) } ?? -1 }
    print("Card selection ms", "press", -ms(down), "navigation", ms(navigation),
          "toolbar", ms(toolbarTime), "viewport", ms(pageTime))
    Self.active = nil
    link.invalidate()
  }
}

// Optional device probe. Sample the presentation tree on a display refresh
// after submission, independently of XCTest's tap and idle wait.
@MainActor private final class MapFrameSample {
  private weak var ring: CAShapeLayer?
  private let submitted = CACurrentMediaTime()
  private var began: TimeInterval = 0

  static func observe(_ ring: CAShapeLayer, since touch: TimeInterval) {
    let sample = MapFrameSample()
    sample.ring = ring
    sample.began = touch
    let link = CADisplayLink(target: sample, selector: #selector(frame(_:)))
    link.add(to: .main, forMode: .common)
  }

  @objc private func frame(_ link: CADisplayLink) {
    guard link.timestamp >= submitted else { return }
    if let ring, ring.superlayer != nil, ring.presentation()?.path != nil {
      print("Card feedback ms", (link.timestamp - began) * 1000)
    } else if ring?.superlayer == nil || link.timestamp - submitted > 0.5 {
      print("Card feedback unavailable")
    } else { return }
    link.invalidate()
  }
}

// Plain text neighbors can be typeset independently while a finger is
// down. Keep UIKit views and gesture handlers confined to the main actor.
private struct MapExcerptDrawing: Sendable {
  let title, text: String
  let size: CGSize
  let scale: CGFloat
  let accent, border, background, ink: UIColor

  @MainActor init?(_ card: NoteCard, frame: CGRect, scale: CGFloat, traits: UITraitCollection) {
    guard !card.title.isEmpty, !card.highlightText.isEmpty, card.notesText.isEmpty,
          card.tags.isEmpty, card.emphasisList.isEmpty, (card.highlightPicHash ?? "").isEmpty,
          card.mapVideoBadge == nil, !MindMapLayers.isAnchor(card),
          NoteTextLinks.references(in: card.highlightText).isEmpty,
          frame.height * scale < 4096 else { return nil }
    title = card.title
    text = card.highlightText
    size = frame.size
    self.scale = scale
    let tint = MarginNoteTheme.cardColors(for: card.colorIndex)
    accent = UIColor(MarginNoteTheme.mapHeader(card.colorIndex)).resolvedColor(with: traits)
    border = UIColor(tint.border).resolvedColor(with: traits)
    background = UIColor(MarginNoteTheme.cardBodyBackground).resolvedColor(with: traits)
    ink = UIColor(MarginNoteTheme.Notes.ink).resolvedColor(with: traits)
  }

  func draw() -> MapExcerptSurface {
    let side = MapCardMetrics.side, pad = MapCardMetrics.vertical
    let format = UIGraphicsImageRendererFormat()
    format.scale = scale
    format.preferredRange = .standard
    let header = NSAttributedString(string: title, attributes: [
      .font: UIFont.systemFont(ofSize: MapCardMetrics.title, weight: .semibold),
      .foregroundColor: ink
    ])
    let style = NSMutableParagraphStyle()
    style.lineSpacing = 2
    let body = NSAttributedString(string: text, attributes: [
      .font: UIFont.systemFont(ofSize: MapCardMetrics.text), .paragraphStyle: style,
      .foregroundColor: ink
    ])
    let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
    let headerWidth = size.width - 28
    let h = ceil(header.boundingRect(with: CGSize(width: headerWidth, height: size.height),
                                     options: options, context: nil).height) + 2 * pad
    let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
      let bounds = CGRect(x: 0, y: 0, width: size.width, height: max(1, size.height - 8))
      let shape = UIBezierPath(roundedRect: bounds, cornerRadius: 7)
      shape.addClip()
      background.setFill()
      shape.fill()
      accent.setFill()
      UIRectFill(CGRect(x: 0, y: 0, width: size.width, height: h))
      header.draw(with: CGRect(x: side, y: pad, width: headerWidth, height: h), options: options, context: nil)
      body.draw(with: CGRect(x: side, y: h + pad, width: size.width - 2 * side, height: size.height),
                options: options, context: nil)
      let chevron = UIBezierPath()
      chevron.move(to: CGPoint(x: size.width - 11, y: pad + 3))
      chevron.addLine(to: CGPoint(x: size.width - 7, y: pad + 7))
      chevron.addLine(to: CGPoint(x: size.width - 11, y: pad + 11))
      ink.withAlphaComponent(0.65).setStroke()
      chevron.stroke()
      border.setStroke()
      shape.lineWidth = 2
      shape.stroke()
    }
    return MapExcerptSurface(image: image, headerHeight: h)
  }
}

private struct MapExcerptSurface: Sendable {
  let image: UIImage
  let headerHeight: CGFloat
}

// A cold PDF jump need not wait for SwiftUI to typeset a second copy of
// every plain excerpt. Use the same reader actions and branch drag session
// with the already rendered text. Rich cards stay in the SwiftUI tree.
final class MapExcerptControl: UIView, UIDragInteractionDelegate, UIGestureRecognizerDelegate {
  struct Actions {
    let select: (NoteCard) -> Void
    let editTitle: (NoteCard) -> Void
    let drag: MapDrag
  }

  // Keep the control attached through the lift or the second title tap.
  private final class Tap: UITapGestureRecognizer {
    private(set) var tracking = false
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
      tracking = true
      super.touchesBegan(touches, with: event)
    }
    override func reset() {
      tracking = false
      super.reset()
    }
  }

  private weak var paper: MapPaperOrigin.PaperView?
  private let card: NoteCard
  private let tap = Tap()
  private let rename = Tap()
  private var dragging = false
  var tracking: Bool { tap.tracking || rename.tracking || dragging }
  let headerHeight: CGFloat

  fileprivate init(card: NoteCard, surface: MapExcerptSurface, paper: MapPaperOrigin.PaperView) {
    self.card = card
    self.paper = paper
    headerHeight = surface.headerHeight * paper.mapScale
    super.init(frame: .zero)
    layer.contents = surface.image.cgImage
    tap.addTarget(self, action: #selector(selectCard))
    rename.addTarget(self, action: #selector(editTitle))
    rename.numberOfTapsRequired = 2
    rename.delegate = self
    tap.require(toFail: rename)
    addGestureRecognizer(tap)
    addGestureRecognizer(rename)
    let lift = UIDragInteraction(delegate: self)
    lift.isEnabled = true
    addInteraction(lift)
    isAccessibilityElement = true
    accessibilityLabel = card.heading
    accessibilityTraits = .button
    accessibilityCustomActions = [UIAccessibilityCustomAction(name: "Edit title", target: self,
                                                               selector: #selector(editTitle))]
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    touch.location(in: self).y <= headerHeight
  }

  override func accessibilityActivate() -> Bool { selectCard() }

  @objc @discardableResult func selectCard() -> Bool {
    guard let actions = paper?.actions else { return false }
    actions.select(card)
    return true
  }

  @objc @discardableResult func editTitle() -> Bool {
    guard let actions = paper?.actions else { return false }
    actions.editTitle(card)
    return true
  }

  func branchProvider() -> NSItemProvider? {
    guard let paper, let actions = paper.actions, let projection = paper.projection else { return nil }
    return actions.drag.begin(card.id, cards: projection.visible, frames: paper.frames)
  }

  func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
    guard let provider = branchProvider() else { return [] }
    dragging = true
    return [UIDragItem(itemProvider: provider)]
  }

  func dragInteraction(_ interaction: UIDragInteraction, session: UIDragSession, didEndWith operation: UIDropOperation) {
    dragging = false
  }

  func dragInteraction(_ interaction: UIDragInteraction, sessionDidTransferItems session: UIDragSession) {
    dragging = false
  }
}

// Measure the actual scroll view after a sheet changes the keyboard insets.
struct MapPaperOrigin: UIViewRepresentable {
  final class Probe {
    weak var view: UIView?

    // The keyboard can finish changing the SwiftUI viewport before UIKit
    // updates the scroll view. ScrollViewReader resolves anchors against
    // that old height, which turns an automatic fit into an apparent pan.
    @MainActor func waitForHeight(_ height: CGFloat) async {
      let deadline = ContinuousClock.now + .milliseconds(500)
      while let scroll = view?.enclosingScroll, scroll.window != nil,
            abs(scroll.bounds.height - height) > 1, ContinuousClock.now < deadline {
        do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
      }
    }

    @MainActor func place(_ point: CGPoint, at touch: CGPoint) {
      guard let view, let scroll = view.enclosingScroll else { return }
      scroll.window?.layoutIfNeeded()
      let location = view.convert(point, to: scroll)
      scroll.setContentOffset(CGPoint(x: location.x - min(max(0, touch.x), scroll.bounds.width),
                                      y: location.y - min(max(0, touch.y), scroll.bounds.height)), animated: false)
    }

    @MainActor func placeUnclamped(
      _ point: CGPoint,
      at screenPoint: CGPoint,
      expectedContent: CGSize,
      scale: CGFloat
    ) -> (appliedOrigin: CGPoint, needsContentResize: Bool)? {
      guard let view, let scroll = view.enclosingScroll else { return nil }
      scroll.window?.layoutIfNeeded()
      let location = view.convert(point, to: scroll)
      let raw = CGPoint(x: location.x - screenPoint.x, y: location.y - screenPoint.y)
      let minX = -scroll.adjustedContentInset.left
      let minY = -scroll.adjustedContentInset.top
      let maxX = max(minX, scroll.contentSize.width - scroll.bounds.width + scroll.adjustedContentInset.right)
      let maxY = max(minY, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
      let clamped = CGPoint(x: min(maxX, max(minX, raw.x)), y: min(maxY, max(minY, raw.y)))
      scroll.setContentOffset(clamped, animated: false)
      let paperZero = view.convert(CGPoint.zero, to: scroll)
      let appliedOrigin = CGPoint(
        x: paperZero.x - scroll.contentOffset.x,
        y: paperZero.y - scroll.contentOffset.y
      )
      let viewport = scroll.bounds.size
      let expectedScrollSize = CGSize(
        width: max(expectedContent.width * scale, viewport.width) + viewport.width,
        height: max(expectedContent.height * scale, viewport.height) + viewport.height
      )
      let needsResize = scroll.contentSize.width + 1 < expectedScrollSize.width ||
        scroll.contentSize.height + 1 < expectedScrollSize.height
      return (appliedOrigin, needsResize)
    }
  }

  final class PaperView: UIView, UIGestureRecognizerDelegate {
    private(set) var neighbors: [UUID: MapExcerptControl] = [:]
    var actions: MapExcerptControl.Actions?

    private var drawingTask: Task<Void, Never>?
    private var drawings = OSAllocatedUnfairLock(initialState: [UUID: MapExcerptSurface]())

    func discardDrawings() {
      drawingTask?.cancel()
      drawingTask = nil
      drawings = OSAllocatedUnfairLock(initialState: [UUID: MapExcerptSurface]())
    }

    func anticipate(_ id: UUID, buffer: MapRowBuffer) -> Set<UUID> {
      discardDrawings()
      guard let projection, let frame = frames[id], let scroll = enclosingScroll, frames.count > 80,
            projection.extra.isEmpty, !projection.freeform, !scroll.isDragging, !scroll.isDecelerating,
            mapScale > 0, let screen = window?.screen else { return [] }
      let size = scroll.bounds.size
      let topClearance: CGFloat = MapCornerLayout.toolbarTop + 10
      let bottomMargin: CGFloat = 24
      let isTall = frame.height * mapScale > max(1, size.height - topClearance - bottomMargin)
      let viewportY = isTall
        ? frame.minY - topClearance / mapScale
        : frame.midY - size.height / (2 * mapScale)
      let viewport = CGRect(x: frame.midX - size.width / (2 * mapScale),
                            y: viewportY,
                            width: size.width / mapScale, height: size.height / mapScale)
      let needed = buffer.missing(in: viewport, frames: frames)
      guard !needed.isEmpty, needed.count <= 48 else { return [] }
      let density = min(3, screen.scale * mapScale)
      let work = projection.visible.compactMap { card -> (UUID, MapExcerptDrawing)? in
        guard card.id != id, needed.contains(card.id), let rect = frames[card.id],
              !projection.parents.contains(card.id),
              let drawing = MapExcerptDrawing(card, frame: rect, scale: density, traits: traitCollection) else { return nil }
        return (card.id, drawing)
      }
      // Mount small groups of non-text rows alongside the selected card.
      // Otherwise a single rich neighbor invalidates the whole row list
      // again at finger lift. Limit speculative work in case this is a pan.
      var controls = needed.subtracting(work.map { $0.0 })
      if let selection { controls.remove(selection) }
      let priority = controls.count <= 4 ? controls : controls.intersection([id])
      guard !work.isEmpty else { return priority }
      // Publish each image without waiting for the main actor. A cancelled
      // gesture owns a separate store, so late work cannot replace a new row.
      let results = drawings
      drawingTask = Task.detached(priority: .userInitiated) {
        await withTaskGroup(of: Void.self) { group in
          for (key, drawing) in work {
            group.addTask {
              guard !Task.isCancelled else { return }
              let image = drawing.draw()
              results.withLock { $0[key] = image }
            }
          }
        }
      }
      return priority
    }

    func clearNeighbors() {
      for view in neighbors.values { view.removeFromSuperview() }
      neighbors.removeAll(keepingCapacity: true)
    }

    func showNeighbors(_ missing: Set<UUID>, in projection: MobileMapProjection) -> Set<UUID> {
      clearNeighbors()
      guard let scroll = enclosingScroll, actions != nil, !missing.isEmpty, missing.count <= 48, !projection.freeform,
            !UIAccessibility.isVoiceOverRunning, !UIAccessibility.isSwitchControlRunning,
            !UIAccessibility.isAssistiveTouchRunning else { return missing }
      var interactive = missing
      for card in projection.visible where missing.contains(card.id) {
        guard let frame = frames[card.id], !projection.parents.contains(card.id) else { continue }
        let cached = drawings.withLock { $0[card.id] }
        let scale = min(3, traitCollection.displayScale * mapScale)
        guard let surface = cached ?? MapExcerptDrawing(card, frame: frame, scale: scale, traits: traitCollection)?.draw() else { continue }
        let row = MapExcerptControl(card: card, surface: surface, paper: self)
        let scaled = frame.applying(CGAffineTransform(scaleX: mapScale, y: mapScale))
        row.frame = convert(scaled, to: scroll)
        row.layer.shadowOpacity = 0.14
        row.layer.shadowRadius = 6 * mapScale
        row.layer.shadowOffset = CGSize(width: 0, height: 3 * mapScale)
        row.layer.shadowPath = UIBezierPath(roundedRect: row.bounds, cornerRadius: 7 * mapScale).cgPath
        neighbors[card.id] = row
        // The geometry probe itself rejects touches. Use the scroll view's
        // content coordinates so hit testing, panning and drops stay native.
        scroll.addSubview(row)
        interactive.remove(card.id)
      }
      return interactive
    }

    var frames: [UUID: CGRect] = [:]
    var mapScale: CGFloat = 1
    weak var projection: MobileMapProjection?
    var wheelZoom: ((CGFloat, CGPoint, CGPoint, UIGestureRecognizer.State) -> Void)?
    var cardAt: ((CGPoint) -> MapTouchFeedback.Hit?)?
    lazy var feedback: MapTouchFeedback = {
      let gesture = MapTouchFeedback(target: nil, action: nil)
      gesture.paper = self
      gesture.cancelsTouchesInView = false
      gesture.delaysTouchesEnded = false
      return gesture
    }()
    var selection: UUID? {
      didSet { if selection != oldValue { feedback.clear() } }
    }
    var toggleCard: ((UUID) -> Void)?
    private lazy var commandClick: UITapGestureRecognizer = {
      let tap = UITapGestureRecognizer(target: self, action: #selector(toggleSelected(_:)))
      tap.delegate = self
      tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
      return tap
    }()
    @objc private func toggleSelected(_ tap: UITapGestureRecognizer) {
      if let hit = cardAt?(tap.location(in: self)) { toggleCard?(hit.id) }
    }
    var openCard: ((UUID, CGPoint) -> Void)?
    private var heldCard: (id: UUID, local: CGPoint, window: CGPoint)?
    private lazy var press: UILongPressGestureRecognizer = {
      let press = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
      press.delegate = self
      press.cancelsTouchesInView = false
      return press
    }()
    // UIKit delays a long press during drag lift. Commit only on release,
    // using the original touch in window points even if the map scrolls.
    @objc private func held(_ sender: UILongPressGestureRecognizer) {
      guard let card = heldCard else { return }
      let point = sender.location(in: window)
      if hypot(point.x - card.window.x, point.y - card.window.y) > press.allowableMovement {
        heldCard = nil
      } else if sender.state == .ended {
        heldCard = nil
        openCard?(card.id, card.local)
      } else if sender.state == .cancelled || sender.state == .failed {
        heldCard = nil
      }
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
      recognizer === click || (recognizer === press && !(other is UITapGestureRecognizer))
    }
    private lazy var click: UITapGestureRecognizer = {
      let click = UITapGestureRecognizer(target: self, action: #selector(clicked(_:)))
      click.delegate = self
      click.buttonMaskRequired = .secondary
      click.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
      return click
    }()
    @objc private func clicked(_ sender: UITapGestureRecognizer) {
      let point = sender.location(in: self)
      if let hit = cardAt?(point) { openCard?(hit.id, point) }
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
      if recognizer === wheel { return true }
      let point = touch.location(in: self)
      guard !(touch.view is MapPaperMenuGesture.Paper), let hit = cardAt?(point) else { return false }
      if recognizer === press { heldCard = (hit.id, point, touch.location(in: window)) }
      return true
    }
    private lazy var wheel: UIPanGestureRecognizer = {
      let pan = UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:)))
      pan.allowedScrollTypesMask = .all
      pan.allowedTouchTypes = []
      pan.delegate = self
      return pan
    }()

    override func didMoveToWindow() {
      super.didMoveToWindow()
      let scroll = window == nil ? nil : enclosingScroll
      if window == nil { clearNeighbors(); discardDrawings() }
      guard wheel.view !== scroll else { return }
      feedback.clear()
      for recognizer in [wheel, click, commandClick, press, feedback] as [UIGestureRecognizer] {
        recognizer.view?.removeGestureRecognizer(recognizer)
        scroll?.addGestureRecognizer(recognizer)
      }
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive event: UIEvent) -> Bool {
      if recognizer === commandClick { return event.modifierFlags.contains(.command) }
      return recognizer !== wheel || (event.type == .scroll && event.modifierFlags.contains(.command))
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
      recognizer === commandClick || recognizer === click || (recognizer === wheel && other.view === recognizer.view && other is UIPanGestureRecognizer)
    }

    @objc func scrolled(_ pan: UIPanGestureRecognizer) {
      guard let scroll = pan.view as? UIScrollView, scroll.bounds.width > 0, scroll.bounds.height > 0 else { return }
      let delta = pan.translation(in: scroll)
      pan.setTranslation(.zero, in: scroll)
      let point = pan.location(in: scroll)
      let location = CGPoint(x: point.x - scroll.bounds.minX, y: point.y - scroll.bounds.minY)
      wheelZoom?(delta.y, convert(point, from: scroll), location, pan.state)
    }
  }

  let probe: Probe
  let projection: MobileMapProjection
  let position: MapScrollPosition
  let frames: [UUID: CGRect]
  let scale: CGFloat
  let selection: UUID?
  let actions: MapExcerptControl.Actions?
  let cardAt: (CGPoint) -> MapTouchFeedback.Hit?
  let toggleCard: (UUID) -> Void
  let openCard: (UUID, CGPoint) -> Void
  let wheelZoom: (CGFloat, CGPoint, CGPoint, UIGestureRecognizer.State) -> Void

  func makeUIView(context: Context) -> PaperView {
    let view = PaperView()
    view.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: PaperView, _: UITraitCollection) in
      view.discardDrawings()
      view.clearNeighbors()
    }
    view.isUserInteractionEnabled = false
    probe.view = view
    return view
  }

  func updateUIView(_ view: PaperView, context: Context) {
    if view.projection !== projection || view.mapScale != scale || actions == nil {
      view.discardDrawings()
      view.clearNeighbors()
    }
    view.actions = actions
    position.paper = view
    view.projection = projection
    view.frames = frames
    view.mapScale = scale
    view.wheelZoom = wheelZoom
    view.selection = selection
    view.cardAt = cardAt
    view.toggleCard = toggleCard
    view.openCard = openCard
  }
}

struct MapPaperPlacement: Equatable {
  let card: UUID
  let location: CGPoint
}

// A tap can arrive just before the display link fires. Give the toolbar
// and PDF scroll one commit before invalidating the entire notebook.
@MainActor private final class MapPresentation {
  private var link: CADisplayLink?
  private var remainingRefreshes: Int
  private var apply: (() -> Void)?

  private weak var paper: MapPaperOrigin.PaperView?

  init(paper: MapPaperOrigin.PaperView? = nil, apply: @escaping () -> Void) {
    self.paper = paper
    remainingRefreshes = paper?.neighbors.isEmpty == false ? 4 : 2
    self.apply = apply
    link = CADisplayLink(target: self, selector: #selector(refresh))
    link?.add(to: .main, forMode: .common)
  }

  @objc private func refresh() {
    if paper?.neighbors.values.contains(where: { $0.tracking }) == true { return }
    remainingRefreshes -= 1
    if remainingRefreshes == 0 { finish() }
  }

  func finish() {
    link?.invalidate()
    link = nil
    let commit = apply
    apply = nil
    commit?()
  }
}

// Keep complete neighborhoods for visible PDF passages on the same paper.
// No duplicate views or gesture handlers. A dense page can exhaust the
// budget, in which case the normal viewport update handles a cache miss.
@Observable final class MapRowBuffer {
  var region = CGRect.zero
  @ObservationIgnored var heldViewport: CGRect?
  private(set) var prepared = Set<UUID>()
  var priority = Set<UUID>()

  func missing(in viewport: CGRect, frames: [UUID: CGRect]) -> Set<UUID> {
    Set(frames.compactMap { id, rect in
      viewport.intersects(rect) && !region.intersects(rect) && !prepared.contains(id) ? id : nil
    })
  }

  @discardableResult func prepare(_ targets: [UUID], frames: [UUID: CGRect], viewport: CGSize, scale: CGFloat,
                                  batch: Int = 96) -> Bool {
    var ids = Set<UUID>()
    if frames.count > 80, viewport.width > 0, viewport.height > 0, scale > 0 {
      let width = viewport.width / scale, height = viewport.height / scale
      for id in targets.prefix(16) {
        guard let frame = frames[id] else { continue }
        let area = CGRect(x: frame.midX - width / 2, y: frame.midY - height / 2,
                          width: width, height: height).insetBy(dx: -136, dy: -136)
        let next = ids.union(frames.compactMap { area.intersects($0.value) ? $0.key : nil })
        guard next.count <= 96 else { continue }
        ids = next
      }
    }
    // Avoid mounting an entire dense page in the middle of another tap.
    let next = prepared.intersection(ids).union(ids.subtracting(prepared).prefix(batch))
    if prepared != next { prepared = next }
    return prepared == ids
  }

  func reveal(_ visible: CGRect, jumping: Bool = false) {
    if heldViewport?.contains(visible) == true { return }
    guard !region.contains(visible) || region.width > visible.width * 3 ||
        region.height > visible.height * 3 else { return }
    region = jumping ? visible.insetBy(dx: -8, dy: -8) : MapScrollGeometry.renderRegion(around: visible)
  }
}

// Only lightweight overlays and the paper observe scrolling. Keep the tree
// and PDF out of the per-frame update path.
@Observable final class MapScrollPosition {
  @ObservationIgnored weak var paper: MapPaperOrigin.PaperView?
  let buffer = MapRowBuffer()
  @ObservationIgnored var centeredCard: UUID?

  @ObservationIgnored private var prediction: Task<Void, Never>?

  @MainActor func anticipatePassage(_ id: UUID, in pdf: PDFView) {
    guard let paper, paper.frames[id] != nil, paper.frames.count > 80, presentingPassage == nil else { return }
    prediction?.cancel()
    guard let scroll = pdf.documentView?.enclosingScroll, !scroll.isDragging, !scroll.isDecelerating else {
      paper.discardDrawings()
      if !buffer.priority.isEmpty { buffer.priority = [] }
      return
    }
    let priority = paper.anticipate(id, buffer: buffer)
    if buffer.priority != priority { buffer.priority = priority }
    prediction = Task { [weak self, weak paper] in
      do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
      paper?.discardDrawings()
      if self?.presentingPassage == nil { self?.buffer.priority = [] }
    }
  }

  // Submit the destination rows, projected controls and selection together.
  // A folded or different layer still uses normal reveal and centering.
  @MainActor @discardableResult func jump(to card: NoteCard, commit: (() -> Void)? = nil) -> Bool {
    finishPresentation()
    centeredCard = nil
    guard let paper, paper.window != nil, let frame = paper.frames[card.id],
          let scroll = paper.enclosingScroll, !scroll.bounds.isEmpty,
          !scroll.isDragging, !scroll.isZooming else { return false }
    prediction?.cancel()
    defer { paper.discardDrawings() }
    let size = scroll.bounds.size
    let topClearance: CGFloat = MapCornerLayout.toolbarTop + 10
    let bottomMargin: CGFloat = 24
    let isTall = frame.height * paper.mapScale > max(1, size.height - topClearance - bottomMargin)
    // Keep a tall card's title visible below the top chrome instead of centering midY.
    let targetY = isTall
      ? frame.minY * paper.mapScale + size.height / 2 - topClearance
      : frame.midY * paper.mapScale
    let point = CGPoint(x: frame.midX * paper.mapScale, y: targetY)
    let center = paper.convert(point, to: scroll)
    let offset = CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2)
    origin = CGPoint(x: size.width / 2 - point.x, y: size.height / 2 - point.y)
    let geometry = MapScrollGeometry(content: paper.bounds.size, viewport: size, scale: paper.mapScale)
    let visible = geometry.visible(origin: origin).insetBy(dx: -128, dy: -128)
    // For a prepared jump, only the two actual rows and the dock need to
    // change. Keep their gesture handlers and the whole neighborhood mounted
    // while the reader records the selection on the following refresh.
    let area = visible.insetBy(dx: -4, dy: -4)
    if let commit, let projection = paper.projection, projection.extra.isEmpty,
       let next = projection.focus[card.id] {
      let viewport = geometry.visible(origin: origin)
      if paper.frames.count > 80 {
        var missing = buffer.missing(in: viewport, frames: paper.frames)
        if let selected = paper.selection { missing.remove(selected) }
        if !missing.isEmpty {
          var priority = paper.showNeighbors(missing.subtracting([card.id]), in: projection)
          if missing.contains(card.id) { priority.insert(card.id) }
          if buffer.priority != priority { buffer.priority = priority }
        }
      }
      let previous = paper.selection.flatMap { projection.focus[$0] }
      previous?.selected = false
      next.selected = true
      buffer.heldViewport = area
      presentingPassage = card.id
      // A drag or title double tap can start on the first displayed frame.
      presentation = MapPresentation(paper: paper) { [weak self, weak paper] in
        paper?.clearNeighbors()
        guard let self else { return }
        if !self.buffer.priority.isEmpty { self.buffer.priority = [] }
        self.presentation = nil
        self.presentingPassage = nil
        previous?.selected = nil
        next.selected = nil
        self.buffer.heldViewport = nil
        self.buffer.reveal(geometry.visible(origin: self.origin).insetBy(dx: -128, dy: -128), jumping: true)
        commit()
      }
    } else if paper.frames.count > 80 {
      if !buffer.priority.isEmpty { buffer.priority = [] }
      buffer.reveal(visible, jumping: true)
    }
    centeredCard = card.id
    let minX = -scroll.adjustedContentInset.left
    let minY = -scroll.adjustedContentInset.top
    let maxX = max(minX, scroll.contentSize.width - size.width + scroll.adjustedContentInset.right)
    let maxY = max(minY, scroll.contentSize.height - size.height + scroll.adjustedContentInset.bottom)
    let clampedOffset = CGPoint(x: min(maxX, max(minX, offset.x)), y: min(maxY, max(minY, offset.y)))
    if UIAccessibility.isReduceMotionEnabled || scroll.window == nil {
      scroll.setContentOffset(clampedOffset, animated: false)
    } else {
      UIView.animate(
        withDuration: 0.28,
        delay: 0,
        options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]
      ) {
        scroll.setContentOffset(clampedOffset, animated: false)
      }
    }
    return true
  }

  @ObservationIgnored var pendingTitleTap: UUID?
  private(set) var presentingCard: UUID?
  private(set) var presentingPassage: UUID?
  @ObservationIgnored private var presentation: MapPresentation?

  @MainActor func present(_ id: UUID, then apply: @escaping () -> Void) {
    finishPresentation()
    presentingCard = id
    presentation = MapPresentation { [weak self] in
      self?.presentation = nil
      self?.presentingCard = nil
      apply()
    }
  }

  @MainActor func finishPresentation() { presentation?.finish() }

  var selecting = false
  var selectionSeed: Set<UUID> = []
  var savedOrigin: CGPoint?
  var restoreOrigin: CGPoint?
  var arranging = false
  var titleCard: NoteCard? {
    didSet {
      pendingTitleTap = nil
      if titleCard?.id != oldValue?.id { editorHeight = 0 }
    }
  }
  var editorHeight: CGFloat = 0
  var findingPDFText = false

  // The keyboard can leave less than a card's height between the layer
  // picker and zoom row. Use the whole strip for either search preview.
  func previewsSearch(_ search: MapSearch) -> Bool {
    search.previewOnly || (findingPDFText && search.shortCanvas)
  }

  func hidesCardControls(in search: MapSearch) -> Bool {
    selecting || previewsSearch(search) || (titleCard != nil && search.shortCanvas)
  }
  var placement: MapPaperPlacement?
  var fitRequested = false
  var focusRequest = 0
  @ObservationIgnored var requestedCard: UUID?
  var headerHeight: CGFloat = 0
  var scale: CGFloat = 1
  var origin = CGPoint.zero
}

// Keep the overview in the Mac corner whenever the zoom row can share it.
// Size from the viewport and controls only, so panning never moves the HUD.
struct MapCornerLayout {
  static let gap: CGFloat = 6
  static let layerInset: CGFloat = 2
  static let target = MapControlMetrics.touchHeight
  static let toolbarTop = layerInset + target + 2
  static let layerPadding: CGFloat = 8
  static let besideLayer = layerPadding + target + gap
  // Layer, toolbar, one line of card content, dock and their clearances.
  static let searchHeight = toolbarTop + MapCardToolbar.height + 8 + 28 + target + 12
  static let searchStart = toolbarTop + MapCardToolbar.height + 8 + 1
  static let compactStart = layerInset + MapCardToolbar.height + 8 + 1

  static func searchHeight(for cardHeight: CGFloat) -> CGFloat {
    searchStart + cardHeight + zoomInset + target + 1
  }

  // Keep the bar above the match when centering would send it down onto
  // the zoom controls. Allow one point for scroll offset rounding.
  static func searchAlignment(height: CGFloat, cardHeight: CGFloat) -> UnitPoint {
    let start = searchStart + cardHeight + 12 <= height ? searchStart : compactStart
    guard start + cardHeight + 12 <= height else { return .center }
    return UnitPoint(x: 0.5, y: max(0.5, (start + cardHeight / 2) / height))
  }

  // If a centered selection would push its toolbar down onto Zoom,
  // use the strip below the layer picker. Allow for pixel rounding.
  static func selectionAlignment(height: CGFloat, cardHeight: CGFloat) -> UnitPoint {
    let bottom = height - MapControlMetrics.leading - target
    let centeredTop = (height - cardHeight) / 2
    guard height > 0, centeredTop < searchStart,
          centeredTop + cardHeight + 8 + MapCardToolbar.height + gap > bottom else { return .center }
    let start = min(searchStart, bottom - cardHeight - 2)
    guard start >= toolbarTop + MapCardToolbar.height + 3 else { return .center }
    return UnitPoint(x: 0.5, y: (start + cardHeight / 2) / height)
  }
  static let modePadding = (target - MapControlMetrics.modeDiameter) / 2
  static let groupGap = MapControlMetrics.groupSpacing - modePadding
  static let modeLift = (MapControlMetrics.modeDiameter - MapControlMetrics.zoomHeight) / 2
  static let zoomInset = MapControlMetrics.bottom - (target - MapControlMetrics.zoomHeight) / 2
  let stackModes: Bool
  let lift: CGFloat
  let fits: Bool
  let expanded: Bool
  let overviewFrame: CGRect?
  let modeFrame: CGRect
  let zoomFrame: CGRect

  init(viewport: CGSize, zoomWidth: CGFloat, modeCount: Int, preference: Bool?) {
    let overview = OverviewProjection.size
    let inset = MapControlMetrics.leading
    let width = viewport.width - 2 * inset
    let rowWidth = zoomWidth + (modeCount > 0 ? Self.target - Self.modePadding + Self.groupGap : 0)
    let besideZoom = width >= zoomWidth + Self.gap + overview.width
    let rowHeight = max(1, CGFloat(modeCount)) * Self.target + (modeCount > 0 ? Self.modeLift : 0)
    let raisedBy = besideZoom ? 0 : rowHeight + Self.zoomInset
    let topDistance = raisedBy + inset + overview.height
    fits = width >= overview.width && viewport.height >= topDistance + inset
    // Leave a centered touch target and a gap above the panel. In a short
    // pane the reader can still open it explicitly for navigation.
    expanded = fits && (preference ?? (viewport.height >= 2 * (topDistance + Self.gap) + Self.target))
    lift = expanded ? raisedBy : 0
    let trailing = expanded ? overview.width : Self.target
    let height = expanded ? overview.height : Self.target
    overviewFrame = fits ? CGRect(x: viewport.width - inset - trailing,
                                  y: viewport.height - inset - lift - height,
                                  width: trailing, height: height) : nil
    stackModes = modeCount > 0 && (rowWidth > width ||
      (fits && lift == 0 && rowWidth + Self.gap + trailing > width))
    let modeWidth = Self.target * CGFloat(stackModes ? modeCount : min(1, modeCount))
    let baseline = viewport.height - Self.zoomInset
    let modeHeight = Self.target * CGFloat(stackModes ? min(1, modeCount) : modeCount)
    modeFrame = CGRect(x: inset - Self.modePadding,
                       y: baseline - (stackModes ? Self.target : Self.modeLift) - modeHeight,
                       width: modeWidth, height: modeHeight)
    zoomFrame = CGRect(x: stackModes || modeCount == 0 ? inset : modeFrame.maxX + Self.groupGap,
                       y: baseline - Self.target, width: zoomWidth, height: Self.target)
  }
}

// Observe the paper position here so scrolling never rebuilds the card hierarchy.
private struct MobileMapScrollbars: View {
  let geometry: MapScrollGeometry
  let bounds: CGRect
  let position: MapScrollPosition
  let lift: CGFloat
  let proxy: ScrollViewProxy
  let hovering: Bool
  @Environment(\.mapScrollbarClearance) private var clearance

  var body: some View {
    MapScrollbars(viewport: geometry.viewport, bounds: bounds, visible: geometry.visible(origin: position.origin),
                  hovering: hovering, overviewLift: lift, clearance: clearance) { origin in
      proxy.scrollTo("Map origin", anchor: geometry.anchor(center: origin, at: .topLeading))
    }
  }
}

// A tree slot includes connector clearance and estimated text metrics.
// Measure only the active surface, without changing the tree's frames.
private enum MapSurface: Hashable {
  case plain(UUID), docked(UUID)
}

private struct MapSurfaceHeight: PreferenceKey {
  static var defaultValue: [MapSurface: CGFloat] { [:] }
  static func reduce(value: inout [MapSurface: CGFloat], nextValue: () -> [MapSurface: CGFloat]) {
    value.merge(nextValue()) { _, height in height }
  }
}

// Resolve only the selected card in viewport coordinates. The floating
// toolbar and overview must agree even during a pinch or a title edit.
struct MapActionFrames {
  let card: CGRect
  let toolbar: CGRect

  init(card: CGRect, pane: CGSize, top: CGFloat, showToolbar: Bool, editing: Bool, projectedDock: Bool = false) {
    self.card = card
    guard showToolbar, pane.width >= 68, pane.height >= top + MapCardToolbar.height + 12,
          card.intersects(CGRect(origin: .zero, size: pane)) else {
      toolbar = .null
      return
    }
    var size = MapCardToolbar.size(in: pane)
    var origin = MapCardToolbar.origin(card: card, pane: pane, top: top)
    // In a short split the usual eight-point gap can be the only
    // reason the bar flipped below the card and covered the zoom row.
    if origin.y >= card.maxY, origin.y + size.height > pane.height - MapCornerLayout.zoomInset - MapCornerLayout.target {
      if card.minY >= top + size.height + 2 {
        origin.y = top
      } else if top == MapCornerLayout.toolbarTop, card.minY >= MapCornerLayout.layerInset + size.height + 2,
                pane.width >= MapCornerLayout.besideLayer + MapCornerLayout.target + 12 {
        // A tall image in a stacked split can leave only one row above it.
        // Share that row with the layer picker instead of covering Zoom.
        size.width = min(size.width, pane.width - MapCornerLayout.besideLayer - 12)
        origin.x = max(MapCornerLayout.besideLayer, origin.x)
        origin.y = MapCornerLayout.layerInset
      }
    }
    if projectedDock, origin.y >= card.maxY {
      let belowRow = card.maxY + Self.dockSize(for: card, in: pane).height + 4
      if belowRow + size.height <= pane.height - 4 { origin.y = belowRow }
    }
    let frame = CGRect(origin: origin, size: size)
    toolbar = editing && card.intersects(frame) ? .null : frame
  }

  private static func dockSize(for card: CGRect, in pane: CGSize) -> CGSize {
    let width = min(pane.width, card.width)
    return CGSize(width: width, height: width * MapCardDock.height / MapCardDock.width)
  }

  func dock(in pane: CGSize, avoiding modes: CGRect = .null) -> CGRect {
    let size = Self.dockSize(for: card, in: pane)
    let width = size.width, height = size.height
    guard width > 0, pane.height >= height + 8, card.intersects(CGRect(origin: .zero, size: pane)) else { return .null }
    var x = min(max(0, card.midX - width / 2), pane.width - width)
    var y = min(card.maxY, pane.height - height - 4)
    if toolbar.isNull {
      let aboveZoom = pane.height - MapCornerLayout.zoomInset - MapCornerLayout.target - MapCornerLayout.gap - height
      if aboveZoom >= max(4, card.minY) { y = min(y, aboveZoom) }
      // Keep the row aligned with the card when avoiding Drag and Select.
      if modes.intersects(CGRect(x: x, y: y, width: width, height: height)) {
        let beside = modes.maxX + MapCornerLayout.gap
        let above = modes.minY - MapCornerLayout.gap - height
        if above >= max(4, card.minY - height) { y = above }
        else if beside + width <= pane.width - 4 { x = beside }
      }
    } else if toolbar.minY >= card.maxY {
      y = min(y, toolbar.minY - height - 2)
    }
    guard y >= 4, y + height >= card.minY else { return .null }
    return CGRect(x: x, y: y, width: width, height: height)
  }

  func covers(_ frame: CGRect) -> Bool {
    frame.intersects(card) || frame.intersects(toolbar)
  }
}

private struct MapActionTarget {
  let id: UUID
  let frame: CGRect
  let top: CGFloat
  let showToolbar: Bool
  let editing: Bool
  let projectedDock: Bool

  func projected(_ geometry: MapScrollGeometry, _ position: MapScrollPosition) -> MapActionFrames {
    let scale = geometry.scale
    let height = editing ? max(frame.height, position.editorHeight) : frame.height
    let card = CGRect(x: position.origin.x + frame.minX * scale, y: position.origin.y + frame.minY * scale,
                      width: frame.width * scale, height: height * scale)
    return MapActionFrames(card: card, pane: geometry.viewport, top: top, showToolbar: showToolbar, editing: editing, projectedDock: projectedDock)
  }
}

private struct MobileOverview: View {
  let cards: [NoteCard]
  let frames: [UUID: CGRect]
  let bounds: CGRect
  let geometry: MapScrollGeometry
  let position: MapScrollPosition
  let corners: MapCornerLayout
  let target: MapActionTarget?
  let setExpanded: (Bool) -> Void
  let center: (CGPoint) -> Void
  @State private var explicitlyOpened = false

  var body: some View {
    let actions = target?.projected(geometry, position)
    let covered = corners.overviewFrame.map {
      actions?.covers($0) == true || (target?.projectedDock == true &&
        actions?.dock(in: geometry.viewport, avoiding: corners.modeFrame).intersects($0) == true)
    } ?? false
    if corners.expanded && (!covered || explicitlyOpened) {
      MapOverview(cards: cards, frames: frames, bounds: bounds,
                  visible: geometry.visible(origin: position.origin), center: center) {
        explicitlyOpened = false
        setExpanded(false)
      }
      .padding(.bottom, corners.lift)
    } else {
      // Do not change the saved preference when making room for a
      // selection. The user can still open the panel explicitly.
      let size = MapCornerLayout.target
      let inset = MapControlMetrics.leading
      let button = CGRect(x: geometry.viewport.width - inset - size, y: geometry.viewport.height - inset - size,
                          width: size, height: size)
      if actions?.covers(button) != true {
        ShowOverviewButton {
          explicitlyOpened = true
          setExpanded(true)
        }
      }
    }
  }
}

// Only the floating controls follow scroll updates. Card layout stays in canvas points.
struct MapToolbarBesideLayer: PreferenceKey {
  static let defaultValue = false
  static func reduce(value: inout Bool, nextValue: () -> Bool) {
    value = value || nextValue()
  }
}

// Keep a PDF-selected row visible even when the excerpt extends below the pane.
private struct ProjectedCardDock: View {
  let modeFrame: CGRect
  let target: MapActionTarget
  let color: Int
  let geometry: MapScrollGeometry
  let position: MapScrollPosition
  let perform: (MapCardAction) -> Void

  var body: some View {
    let projection = target.projected(geometry, position)
    let frame = projection.dock(in: geometry.viewport, avoiding: modeFrame)
    if !frame.isNull {
      MapCardDock(color: color, perform: perform)
        .mapCardSurface(border: .clear, selected: true)
        .scaleEffect(frame.width / MapCardDock.width, anchor: .topLeading)
        .frame(width: frame.width, height: frame.height, alignment: .topLeading)
        .offset(x: frame.minX, y: frame.minY)
    }
  }
}

private struct FloatingCardActions: View {
  let target: MapActionTarget
  let color: Int
  let geometry: MapScrollGeometry
  let position: MapScrollPosition
  let perform: (MapCardAction) -> Void

  var body: some View {
    let bar = target.projected(geometry, position).toolbar
    if !bar.isNull {
      MapCardToolbar(color: color, availableWidth: bar.width, perform: perform)
        .background {
          if MapSelectionSample.enabled { MapSelectionSample.Marker(id: target.id).allowsHitTesting(false) }
        }
        .offset(x: bar.minX, y: bar.minY)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
          NotebookDivider.FloatingToolbarOverlay.post(source: "mindMap", frame: frame, cornerRadius: 8)
        }
        .onDisappear {
          NotebookDivider.FloatingToolbarOverlay.post(source: "mindMap", frame: .null, cornerRadius: 8)
        }
        .preference(key: MapToolbarBesideLayer.self, value: bar.minY < target.top)
    }
  }
}

// Observe the in-flight tap here alone. Reading it in ZoomCanvas would
// invalidate the buffered card views before the controls can be drawn.
private struct MapActionOverlay: View {
  let modeFrame: CGRect
  let position: MapScrollPosition
  let geometry: MapScrollGeometry
  let target: MapActionTarget?
  let cards: [NoteCard]
  let frames: [UUID: CGRect]
  let menuOpen: Bool
  let hidesLayer: Bool
  let action: (UUID, MapCardAction) -> Void

  private var current: MapActionTarget? {
    guard let id = position.presentingPassage ?? position.presentingCard, var frame = frames[id] else { return target }
    let projected = position.presentingPassage != nil
    if !projected { frame.size.height += MapCardDock.height }
    return MapActionTarget(id: id, frame: frame,
                           top: hidesLayer ? MapCornerLayout.layerInset : MapCornerLayout.toolbarTop,
                           showToolbar: position.presentingPassage == nil, editing: false, projectedDock: projected)
  }

  var body: some View {
    TransientOverlay(presented: !menuOpen && current != nil) {
      if let target = current, let card = cards.first(where: { $0.id == target.id }) {
        ZStack(alignment: .topLeading) {
          if target.projectedDock {
            ProjectedCardDock(modeFrame: modeFrame, target: target, color: card.colorIndex, geometry: geometry,
                              position: position) { action(target.id, $0) }
          }
          if target.showToolbar, !MindMapLayers.isAnchor(card) {
            FloatingCardActions(target: target, color: card.colorIndex, geometry: geometry,
                                position: position) { action(target.id, $0) }
          }
        }
        .id(target.id)
      }
    }
  }
}

struct MobileMapFit {
  enum Purpose { case opening, navigation, fit }
  private(set) var scale: CGFloat
  private(set) var center: CGPoint

  func stillCentered(in visible: CGRect, zoom: CGFloat) -> Bool {
    // Scroll offsets are rounded to device pixels. A deliberate pan or
    // zoom takes precedence over fitting again when the pane resizes.
    abs(scale - zoom) < 0.0001 &&
      abs(visible.midX - center.x) * zoom <= 1 && abs(visible.midY - center.y) * zoom <= 1
  }

  // A very large map can require less than 10%. Use the visible bounds,
  // independent of how far the imported cards are from the paper origin.
  static func overviewScale(bounds: CGRect, viewport: CGSize) -> CGFloat {
    guard !bounds.isEmpty, viewport.width > 0, viewport.height > 0 else { return 1 }
    let inset = 2 * MapControlMetrics.leading
    return min(max(1, viewport.width - inset) / bounds.width,
               max(1, viewport.height - inset) / bounds.height)
  }

  init(nodes: [CGRect], viewport: CGSize, purpose: Purpose, corners: MapCornerLayout? = nil,
       grip: CGRect = .null) {
    var map = CanvasViewport(viewportSize: viewport)
    map.zoomToFit(nodes: nodes)
    scale = map.zoomScale
    center = map.screenToCanvas(CGPoint(x: viewport.width / 2, y: viewport.height / 2))
    guard purpose != .navigation, !nodes.isEmpty else { return }
    let bounds = nodes.reduce(CGRect.null) { $0.union($1) }
    let visible = CGRect(origin: map.screenToCanvas(.zero),
                         size: CGSize(width: viewport.width / scale, height: viewport.height / scale))
    if !visible.contains(bounds) {
      // Keep large notebooks readable on first open. If the Mac center
      // lands on blank paper between branches, start at the first card.
      if purpose == .opening {
        if !nodes.contains(where: { $0.intersects(visible) }), let first = nodes.first {
          center = CGPoint(x: first.midX, y: first.midY)
        }
        return
      }
      scale = min(scale, Self.overviewScale(bounds: bounds, viewport: viewport))
      center = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    // Empty paper beneath a control is harmless. Test the individual
    // cards so a gap between branches doesn't cause an unnecessary pan.
    guard let corners, !bounds.isEmpty else { return }
    let gap = MapCornerLayout.gap
    let controls = [corners.overviewFrame, corners.modeFrame, corners.zoomFrame]
      .compactMap { $0 }.filter { !$0.isEmpty }.map { $0.insetBy(dx: -gap, dy: -gap) }
    let handle = grip.isEmpty ? CGRect.null : grip.insetBy(dx: -gap, dy: -gap)
    func overlaps(_ obstacles: [CGRect], scale: CGFloat, center: CGPoint) -> Bool {
      nodes.contains { card in
        let rect = CGRect(x: viewport.width / 2 + (card.minX - center.x) * scale,
                          y: viewport.height / 2 + (card.minY - center.y) * scale,
                          width: card.width * scale, height: card.height * scale)
        return obstacles.contains { $0.intersects(rect) }
      }
    }
    let hitsCorner = overlaps(controls, scale: scale, center: center)
    guard hitsCorner || (!handle.isEmpty && overlaps([handle], scale: scale, center: center)) else { return }

    // Moving the bottom card above the overview can push the first drop
    // target under the layer button or into drag autoscroll. Leave the
    // button's touch height clear, as well as the adjacent scrollbar.
    let inset = MapControlMetrics.leading
    let edge = MapCornerLayout.target + gap
    let top = MapCornerLayout.layerInset + edge
    // In a narrow split the bottom card also has to fit between Drag and
    // the overview, above the zoom row.
    let leading = corners.modeFrame.isEmpty ? inset : corners.modeFrame.maxX + gap
    let trailing = corners.overviewFrame.map { $0.minX - gap } ?? (viewport.width - edge)
    let beside = CGRect(x: leading, y: top, width: trailing - leading,
                        height: corners.zoomFrame.minY - gap - top)
    // If only the grip is in the way, a vertical pan can keep the
    // original zoom and both horizontal margins on a short branch.
    let rightInset = hitsCorner ? edge : inset
    let above = CGRect(x: inset, y: top, width: viewport.width - rightInset - inset,
                       height: (controls.map(\.minY).min() ?? viewport.height) - top)
    typealias Placement = (scale: CGFloat, center: CGPoint, distance: CGFloat)
    func placed(in area: CGRect) -> Placement {
      guard area.size.width > 0, area.size.height > 0 else { return (0, center, 0) }
      let next = min(scale, area.width / bounds.width, area.height / bounds.height)
      let x = (bounds.midX - center.x) * next + viewport.width / 2
      let y = (bounds.midY - center.y) * next + viewport.height / 2
      let halfWidth = bounds.width * next / 2
      let halfHeight = bounds.height * next / 2
      let dx = min(max(x, area.minX + halfWidth), area.maxX - halfWidth) - x
      let dy = min(max(y, area.minY + halfHeight), area.maxY - halfHeight) - y
      let point = CGPoint(x: center.x - dx / next, y: center.y - dy / next)
      return (next, point, hypot(dx, dy))
    }
    // Fitting around the overview can itself move a card under the
    // divider. Try the remaining strips only when a card would hit it.
    var best: Placement = (0, center, 0)
    func consider(_ candidate: Placement) {
      if candidate.scale > best.scale || (candidate.scale == best.scale && candidate.distance < best.distance) {
        best = candidate
      }
    }
    for area in [above, beside] {
      let candidate = placed(in: area)
      guard candidate.scale > 0 else { continue }
      guard area.intersects(handle), overlaps([handle], scale: candidate.scale, center: candidate.center) else {
        consider(candidate)
        continue
      }
      let strips: [(CGRectEdge, CGFloat)] = [
        (.minXEdge, handle.minX - area.minX), (.maxXEdge, area.maxX - handle.maxX),
        (.minYEdge, handle.minY - area.minY), (.maxYEdge, area.maxY - handle.maxY)
      ]
      for (edge, distance) in strips where distance > 0 {
        consider(placed(in: area.divided(atDistance: distance, from: edge).slice))
      }
    }
    guard best.scale > 0 else { return }
    scale = best.scale
    center = best.center
  }
}

private struct MapSearchJump: Equatable {
  let id: UUID
  let revision: Int
  let docked: Bool
}

// Isolate buffer.region reads so overscan shifts rebuild only buffered
// canvas rows rather than ZoomCanvas's scroll container and HUD chrome.
private struct BufferedMapContent<Content: View>: View {
  let buffer: MapRowBuffer
  let scale: CGFloat
  let content: (CGFloat, CGRect) -> Content

  var body: some View {
    content(scale, buffer.region)
  }
}

// Pinching changes the transform only. Keep hierarchy traversal and text measurement outside it.
private struct ZoomCanvas<Content: View>: View {
  let batch: MapBatchActions?
  let focused: Bool
  let focusBranch: ((UUID?) -> Void)?
  let memory: NotebookMapViewport?
  let layoutInset: CGPoint
  @State private var viewportReady = false
  let drag: MapDrag
  let commit: (UUID, MapDrop) -> Void
  let history: MapHistory
  let browsing: Bool
  let projection: MobileMapProjection
  let motion: MapFrameMotion
  let controlMetrics: MapControlMetrics
  let actionRowID: UUID?
  let projectedRowID: UUID?
  let keyboard: MapKeyboardFocus
  let keyAction: (MapKey) -> Void
  let editingTitleID: UUID?
  let editTitle: (NoteCard) -> Void
  let cards: [NoteCard]
  let frames: [UUID: CGRect]
  let bounds: CGRect
  let width: CGFloat
  let height: CGFloat
  let selection: UUID?
  private var focus: UUID? { selection ?? cards.first?.id }
  let search: MapSearch
  let searchJump: MapSearchJump?
  @Binding var zoom: CGFloat
  @Binding var overviewExpanded: Bool?
  let freeform: Bool
  private var arranging: Bool { position.arranging }
  @Binding var toolbarID: UUID?
  let action: (UUID, MapCardAction) -> Void
  let position: MapScrollPosition
  let resetPosition: (NoteCard) -> Void
  let activate: (NoteCard) -> Void
  let deselect: () -> Void
  let newNote: (CGPoint, CGPoint) -> Void
  @ViewBuilder let content: (CGFloat, CGRect) -> Content
  // Mount a buffer around the viewport. Geometry, navigation and drop
  // targets still use the complete map. Avoid rebuilding on each pan pixel.
  @Environment(\.displayScale) private var displayScale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private struct Pinch: Equatable {
    let point: CGPoint
    let location: UnitPoint
    var factor: CGFloat
  }
  @GestureState private var pinch: Pinch?
  private struct WheelAnchor {
    let canvas: CGPoint
    let pointer: CGPoint
  }
  @State private var wheelFactor: CGFloat?
  @State private var wheelAnchor: WheelAnchor?
  private enum ResizeTarget {
    case origin(CGPoint)
    case opening
    case fit(CGPoint)
  }
  @State private var resizeTarget: ResizeTarget?
  @State private var foldedReturn: UUID?
  @State private var openingFit: MobileMapFit?
  @State private var surfaceHeight: [MapSurface: CGFloat] = [:]
  @Environment(\.mapGripFrame) private var gripFrame
  @State private var viewportOrigin = CGPoint.zero
  @State private var viewportSize = CGSize.zero
  @State private var titleViewportHeight: CGFloat?
  @State private var fitRequest = 0
  @State private var animateNextFit = false
  @State private var fitCenter = CGPoint.zero
  @State private var zoomCenter: CGPoint?
  @State private var paperProbe = MapPaperOrigin.Probe()
  @State private var pendingFocus: Task<Void, Never>?
  @State private var hoveringPaper = false
  private struct MenuTarget {
    var point: CGPoint
    var cardID: UUID?
  }
  @State private var menu: MenuTarget?
  @Namespace private var scrollSpace

  // The keyboard can reduce a split map to a short strip. Allow room on
  // either side of the title for the two corner controls and their insets.
  private func showsCanvasControls(lift: CGFloat = 0) -> Bool {
    !position.previewsSearch(search) && !search.compactMatch &&
      (editingTitleID == nil || viewportSize.height >= 2 * (lift + OverviewProjection.size.height + 32) + 44)
  }

  private var minimumZoom: CGFloat {
    // Explicit Fit may have reserved space for the overview below 10%.
    min(zoom, 0.1, MobileMapFit.overviewScale(bounds: bounds, viewport: viewportSize))
  }

  private var acceptsKeyboardCommands: Bool {
    !browsing && editingTitleID == nil && !search.presented && !arranging && !position.selecting && menu == nil
  }

  private var acceptsBranchDrops: Bool {
    !browsing && !freeform && !position.selecting && editingTitleID == nil
  }

  private var cornerLayout: MapCornerLayout {
    MapCornerLayout(viewport: viewportSize, zoomWidth: controlMetrics.zoomWidth,
                    modeCount: 2, preference: overviewExpanded)
  }

  private var actionTarget: MapActionTarget? {
    // A Review jump can highlight a card without opening its actions.
    // Protect the measured selection, never the fallback navigation focus.
    guard let id = actionRowID ?? selection, var frame = frames[id] else { return nil }
    let docked = actionRowID != nil && projectedRowID == nil
    if let measured = surfaceHeight[docked ? .docked(id) : .plain(id)] {
      frame.size.height = measured
    } else if actionRowID == nil { return nil }
    return MapActionTarget(id: id, frame: frame,
                           top: search.hidesLayer ? MapCornerLayout.layerInset : MapCornerLayout.toolbarTop,
                           showToolbar: actionRowID != nil && menu == nil && toolbarID == id, editing: editingTitleID == id,
                           projectedDock: projectedRowID == id)
  }

  // The compact search preview reserves the full slot to keep it
  // stable. Once the dock appears, align the actual surface instead.
  private var readySearchJump: MapSearchJump? {
    guard let jump = searchJump else { return nil }
    if jump.docked, editingTitleID == nil, surfaceHeight[.docked(jump.id)] == nil { return nil }
    return jump
  }

  var body: some View {
    let scale = min(3, max(minimumZoom, zoom * (pinch?.factor ?? wheelFactor ?? 1)))
    let geometry = MapScrollGeometry(content: CGSize(width: width, height: height),
                                     viewport: viewportSize, scale: scale)
    let corners = cornerLayout
    let target = actionTarget
    // A sheet dismissal can overlap several keyboard resize passes. Finish
    // restoring the viewport before putting the new note under the tap.
    let placement = resizeTarget == nil ? position.placement : nil
    ScrollViewReader { proxy in
      VStack(spacing: 0) {
        GeometryReader { viewport in
          ScrollView([.horizontal, .vertical]) {
            BufferedMapContent(buffer: position.buffer, scale: scale, content: content)
              // Keep the canvas as a separate accessibility container. On
              // iOS 26 a lone card otherwise inherits the drop area's bounds.
              .accessibilityElement(children: .contain)
              .frame(width: width, height: height)
              .scaleEffect(scale, anchor: .topLeading)
            .frame(width: width * scale, height: height * scale, alignment: .topLeading)
            .background {
              MapPaperOrigin(probe: paperProbe, projection: projection,
                position: position, frames: frames, scale: scale, selection: selection,
                actions: acceptsBranchDrops ? .init(select: activate, editTitle: editTitle, drag: drag) : nil,
                cardAt: { point in
                guard menu == nil, editingTitleID == nil, !arranging, !position.selecting else { return nil }
                let canvas = CGPoint(x: point.x / scale, y: point.y / scale)
                guard let id = card(at: canvas)?.id, let rect = frames[id] else { return nil }
                return MapTouchFeedback.Hit(id: id, frame: rect.applying(CGAffineTransform(scaleX: scale, y: scale)),
                                            scale: scale)
              }, toggleCard: { id in
                position.selectionSeed = [id]
                if let selection { position.selectionSeed.insert(selection) }
                position.selecting = true
              }, openCard: { id, point in
                menu = MenuTarget(point: CGPoint(x: point.x / scale, y: point.y / scale), cardID: id)
              }) { delta, point, pointer, state in
                scrollZoom(delta, from: point, at: pointer, state: state)
              }.allowsHitTesting(false).accessibilityHidden(true)
            }
            .onGeometryChange(for: CGRect.self) { proxy in
              guard cards.count > 80 else { return CGRect.zero }
              let origin = proxy.frame(in: .named(scrollSpace)).origin
              let visible = geometry.visible(origin: origin)
              return visible.insetBy(dx: -128, dy: -128)
            } action: { visible in
              position.buffer.reveal(visible)
            }
            .onGeometryChange(for: MapViewportLocation.self) {
              MapViewportLocation(origin: $0.frame(in: .named(scrollSpace)).origin, scale: scale, inset: layoutInset)
            } action: { location in
              position.origin = location.paperOrigin(inset: layoutInset)
              if let scroll = paperProbe.view?.enclosingScroll,
                 scroll.isDragging || scroll.isDecelerating {
                foldedReturn = nil
                motion.cancel()
              }
              if viewportReady, resizeTarget == nil, !frames.isEmpty { memory?.record(location) }
            }
            .frame(minWidth: viewportSize.width, minHeight: viewportSize.height, alignment: .topLeading)
            .padding(.horizontal, geometry.inset.width)
            .padding(.vertical, geometry.inset.height)
            .background {
              // The background spans the scaled scroll content, so its local
              // tap location already includes all scrolling in both axes.
              Group {
                if browsing { Color.clear }
                else { MapPaperMenuGesture { menu = MenuTarget(point: geometry.canvasPoint($0)) } }
              }
              .contentShape(Rectangle())
              .onTapGesture { location in
                // At low zoom SwiftUI can deliver a tap inside a short
                // card to the paper. Check the unscaled layout first.
                if let hit = card(at: geometry.canvasPoint(location)) {
                  if !arranging, editingTitleID == nil, !position.selecting { activate(hit) }
                } else { deselect() }
              }
              .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { tap in
                let point = geometry.canvasPoint(tap.location)
                guard card(at: point) == nil else { return }
                newNote(point, viewportPoint(point, scale: scale))
              })
              .accessibilityHidden(true)
            }
            .overlay { MapDropMarker(drag: drag, frames: frames, geometry: geometry) }
            .onDrop(of: acceptsBranchDrops ? [MapDrag.type] : [],
                    delegate: MapDropDelegate(drag: drag, frames: frames, geometry: geometry, commit: commit))
            .id("Map origin")
          }
          .scrollIndicators(.hidden)
          .scrollDismissesKeyboard(search.presented ? .immediately : .automatic)
          // A hover recognizer on the overlay also intercepts finger input
          // on the empty space between the two tracks.
          .onHover { hoveringPaper = $0 }
          .accessibilityIdentifier("Mind map canvas")
          // Like the Mac, leave empty paper clear for writing. VoiceOver
          // can create a note at the viewport center without a spatial tap.
          .accessibilityValue(cards.isEmpty ? Text("No cards yet") : Text(""))
          .accessibilityActions {
            if cards.isEmpty && !browsing {
              Button("New Note") {
                let visible = geometry.visible(origin: position.origin)
                let point = CGPoint(x: visible.midX, y: visible.midY)
                newNote(point, viewportPoint(point, scale: scale))
              }
            }
          }
          .coordinateSpace(name: scrollSpace)
          .scrollDisabled(freeform && arranging).clipped().contentShape(Rectangle())
          .simultaneousGesture(
            MagnifyGesture().updating($pinch) { value, state, _ in
              if state == nil {
                let start = value.startAnchor
                let visible = geometry.visible(origin: position.origin)
                let point = CGPoint(x: visible.minX + start.x * visible.width,
                                    y: visible.minY + start.y * visible.height)
                state = Pinch(point: point, location: start, factor: value.magnification)
              }
              state?.factor = value.magnification
            }.onEnded { zoom = min(3, max(minimumZoom, zoom * $0.magnification)) })
          .onChange(of: pinch) { old, new in
            if old == nil, new != nil {
              openingFit = nil
              zoomCenter = nil
              wheelAnchor = nil
              motion.cancel()
            }
            // Also restore the anchor if the system cancels the gesture.
            if let gesture = new ?? old {
              proxy.scrollTo("Map origin", anchor: geometry.anchor(center: gesture.point, at: gesture.location))
            }
          }
          .onChange(of: viewport.frame(in: .global).origin, initial: true) { _, origin in
            viewportOrigin = origin
          }
          .onChange(of: viewport.size, initial: true) { _, size in
            guard size.width > 0, size.height > 0 else { return }
            if viewportReady, resizeTarget == nil {
              let visible = geometry.visible(origin: position.origin)
              // The keyboard can close before the scroll offset from
              // folding the branch reaches SwiftUI. Use the requested
              // frame for this resize unless the user has since panned.
              if let foldedReturn, let rect = frames[foldedReturn],
                 size.height > viewportSize.height, size.width == viewportSize.width {
                resizeTarget = .fit(CGPoint(x: rect.midX, y: rect.midY))
              } else if selection == nil, !search.presented, openingFit?.stillCentered(in: visible, zoom: scale) == true {
                resizeTarget = .opening
              } else {
                resizeTarget = .origin(visible.origin)
              }
              foldedReturn = nil
            }
            // An explicit close survives resizing. A temporary expansion in
            // a crowded pane returns to automatic placement on the next resize.
            if overviewExpanded == true { overviewExpanded = nil }
            viewportSize = size
          }
          .onChange(of: position.fitRequested) {
            if position.fitRequested && viewportSize.width > 0 { fitMap(.navigation) }
          }
          .onChange(of: fitRequest) {
            let shouldAnimate = animateNextFit
            animateNextFit = false
            guard !bounds.isNull else { return }
            MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion || !shouldAnimate) {
              proxy.scrollTo("Map origin", anchor: geometry.anchor(center: fitCenter))
            }
          }
          .onChange(of: scale) { _, _ in
            guard pinch == nil else { return }
            if let wheelAnchor {
              paperProbe.place(CGPoint(x: wheelAnchor.canvas.x * scale, y: wheelAnchor.canvas.y * scale),
                               at: wheelAnchor.pointer)
              if wheelFactor == nil { self.wheelAnchor = nil }
            } else if let zoomCenter {
              MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion || !viewportReady) {
                proxy.scrollTo("Map origin", anchor: geometry.anchor(center: zoomCenter))
              }
              self.zoomCenter = nil
            }
          }
          // ScrollViewReader ignores the canvas scale transform. Use the same
          // scaled anchor when a hidden result folds away and focus returns.
          .onChange(of: freeform) { center(search.current ?? focus, proxy, geometry) }
          .onChange(of: focus) { _, id in
            // The first card is a fallback for navigation, not a new target
            // when a tap on blank paper clears the selection.
            pendingFocus?.cancel()
            // Explicit navigation is handled by focusRequest, including a
            // second tap on the same highlight. Avoid a second center pass.
            guard selection != nil, id != position.requestedCard,
                  id != search.current, id != position.pendingTitleTap,
                  !motion.isSuppressingRecenter(for: id) else { return }
            // Recentring can mount a column of rich cards. Submit controls
            // and the linked passage before asking SwiftUI to do that work.
            let origin = position.origin
            let expectedScale = scale
            pendingFocus = Task { @MainActor in
              do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
              guard position.origin == origin, position.scale == expectedScale, position.titleCard == nil,
                    paperProbe.view?.enclosingScroll?.isDragging != true else { return }
              revealFocus(id, proxy, geometry)
            }
          }
          .onPreferenceChange(MapSurfaceHeight.self) { heights in
            let previous = surfaceHeight
            surfaceHeight = heights
            // Only move a freeform view when the toolbar would cover
            // the controls. Keep its horizontal position and leave a
            // new note at the point where the user placed it.
            guard let id = selection, id == toolbarID, id != position.pendingTitleTap,
                  previous[.docked(id)] == nil,
                  position.placement == nil, id != search.current,
                  let height = heights[.docked(id)], let frame = frames[id] else { return }
            let alignment = MapCornerLayout.selectionAlignment(height: geometry.viewport.height,
                                                               cardHeight: height * geometry.scale)
            if alignment != .center {
              let visible = geometry.visible(origin: position.origin)
              if freeform {
                let top = (frame.minY - visible.minY) * scale
                guard top < MapCornerLayout.searchStart, top + height * scale + 8 + MapCardToolbar.height > corners.zoomFrame.minY
                else { return }
              }
              let point = CGPoint(x: freeform ? visible.midX : frame.midX, y: frame.minY + height / 2)
              proxy.scrollTo("Map origin", anchor: geometry.anchor(center: point, at: alignment))
            }
          }
          .task(id: placement) {
            guard let placement else { return }
            // SwiftUI can report the full height while the scroll view is
            // still applying its offset for the shorter keyboard layout.
            await paperProbe.waitForHeight(geometry.viewport.height)
            await Task.yield()
            guard !Task.isCancelled, position.placement == placement else { return }
            if freeform, focus == placement.card, let rect = frames[placement.card] {
              paperProbe.place(CGPoint(x: rect.minX * scale, y: rect.minY * scale), at: placement.location)
            }
            position.placement = nil
          }
          .onChange(of: position.focusRequest) {
            foldedReturn = position.requestedCard.flatMap { id in
              cards.contains { $0.id == id && $0.isFolded } ? id : nil
            }
            // Inline docks can change tree geometry and still need recentering.
            let target = position.requestedCard ?? focus
            if motion.isSuppressingRecenter(for: target) {
              position.centeredCard = nil
              if viewportReady, resizeTarget == nil { position.requestedCard = nil }
              return
            }
            if target == nil || position.centeredCard != target || projectedRowID != target {
              center(target, proxy, geometry)
            }
            position.centeredCard = nil
            if viewportReady, resizeTarget == nil { position.requestedCard = nil }
          }
          .onChange(of: editingTitleID) { _, id in
            if id != nil { titleViewportHeight = viewportSize.height }
            center(id ?? selection, proxy, geometry)
            if id == nil, titleViewportHeight == viewportSize.height { titleViewportHeight = nil }
          }
          .onChange(of: history.revision) {
            if !history.lastWasBatch { revealFocus(arranging ? toolbarID : focus, proxy, geometry) }
          }
          .task(id: readySearchJump) {
            guard let searchJump = readySearchJump else { return }
            // ScrollViewReader resolves the anchor against the installed paper
            // size. A newly unfolded card and its dock can change that size.
            await Task.yield()
            guard !Task.isCancelled, searchJump.revision == search.jump else { return }
            center(searchJump.id, proxy, geometry)
          }
          // Resizing changes the half-viewport margins around the paper. Restore
          // its upper-left canvas point after the new scroll area is installed.
          .task(id: viewportSize) {
            guard viewportSize.width > 0, viewportSize.height > 0 else { return }
            switch resizeTarget {
            case .opening, .fit:
              await paperProbe.waitForHeight(viewportSize.height)
            default:
              // The keyboard and the inline editor's accessory bar can
              // resize the pane before the scroll view adopts its height.
              if searchJump != nil || titleViewportHeight != nil {
                await paperProbe.waitForHeight(viewportSize.height)
              }
            }
            await Task.yield()
            guard !Task.isCancelled else { return }
            if !viewportReady, let origin = position.restoreOrigin {
              position.restoreOrigin = nil
              let visible = geometry.visible(origin: origin)
              proxy.scrollTo("Map origin", anchor: geometry.anchor(center: visible.origin, at: .topLeading))
            } else if let target = position.requestedCard, frames[target] != nil {
              center(target, proxy, geometry)
              position.requestedCard = nil
            } else if position.fitRequested {
              fitMap(.navigation, animated: resizeTarget == nil)
            } else if let match = search.current, frames[match] != nil {
              // A change of scope can resize the search bar as it unfolds a
              // match. Restoring the old origin would undo the search jump.
              if searchJump?.revision == search.jump { center(match, proxy, geometry) }
            } else if let resizeTarget {
              if titleViewportHeight != nil {
                center(editingTitleID ?? focus, proxy, geometry)
              } else {
                switch resizeTarget {
                case .origin(let point):
                  if !freeform || position.placement == nil {
                    proxy.scrollTo("Map origin", anchor: geometry.anchor(center: point, at: .topLeading))
                  }
                case .opening:
                  // The user can zoom while the new pane size is settling.
                  // Only refit if the opening viewport is still in effect.
                  if openingFit != nil { fitMap(.opening) }
                case .fit(let point):
                  proxy.scrollTo("Map origin", anchor: geometry.anchor(center: point))
                }
              }
            } else if !viewportReady, let saved = memory?.location, !frames.isEmpty {
              let visible = geometry.visible(origin: saved.paperOrigin(inset: layoutInset))
              if frames.values.contains(where: { $0.intersects(visible) }) {
                proxy.scrollTo("Map origin", anchor: geometry.anchor(center: visible.origin, at: .topLeading))
              } else {
                fitMap(.navigation)
              }
            } else if frames.isEmpty {
              proxy.scrollTo("Map origin", anchor: geometry.anchor(center: .zero, at: .topLeading))
            } else if !viewportReady, selection == nil {
              fitMap(.opening)
            } else {
              center(search.current ?? focus, proxy, geometry)
            }
            if let height = titleViewportHeight, editingTitleID == nil, viewportSize.height >= height {
              titleViewportHeight = nil
            }
            resizeTarget = nil
            viewportReady = true
          }
        }
        .accessibilityHidden(position.selecting)
        .overlayPreferenceValue(MapSelectionBounds.self) { anchors in
          if position.selecting {
            MapSelectionOverlay(cards: cards, bounds: anchors, batch: batch, seed: position.selectionSeed) {
              position.selecting = false
            }
          }
        }
        .overlay(alignment: .topLeading) {
          if !arranging && editingTitleID == nil && !position.previewsSearch(search) {
            MobileMapScrollbars(geometry: geometry, bounds: bounds, position: position,
                                lift: corners.lift, proxy: proxy, hovering: hoveringPaper)
          }
        }
        .overlay(alignment: .bottomLeading) {
          if showsCanvasControls() {
            let stacked = corners.stackModes && !cards.isEmpty
            let controls = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
              : AnyLayout(HStackLayout(alignment: .bottom, spacing: MapCornerLayout.groupGap))
            controls {
              layoutControls(horizontal: stacked)
                .padding(.leading, -MapCornerLayout.modePadding)
                .padding(.bottom, stacked ? 0 : MapCornerLayout.modeLift)
              zoomControls(geometry)
            }
            .fixedSize()
            .padding(.leading, MapControlMetrics.leading)
            .padding(.bottom, MapCornerLayout.zoomInset)
          }
        }
        .overlay(alignment: .bottomTrailing) {
          if !cards.isEmpty && corners.fits && showsCanvasControls(lift: corners.lift) {
            MobileOverview(cards: cards, frames: frames, bounds: bounds, geometry: geometry,
                           position: position, corners: corners, target: target, setExpanded: { overviewExpanded = $0 }) { point in
              MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion) {
                proxy.scrollTo("Map origin", anchor: geometry.anchor(center: point))
              }
            }
            .id(target?.id)
            .padding(.trailing, MapControlMetrics.leading)
            .padding(.bottom, MapControlMetrics.leading)
          }
        }
        .overlay(alignment: .topLeading) {
          Group {
            if let target = menu {
              let point = target.point
              let anchor = viewportPoint(point, scale: scale)
              InWindowPopoverContainer(anchorFrame: CGRect(origin: anchor, size: .zero),
                                       containerWidth: viewportSize.width, containerHeight: viewportSize.height,
                                       popoverWidth: target.cardID == nil ? 160 : 258, onDismiss: { menu = nil }) {
                if let id = target.cardID, let card = cards.first(where: { $0.id == id }) {
                  StudyCardContextMenu(focusBranch: focusBranch.map { focus in { focus(id) } },
                                        card: card, editable: !browsing && !MindMapLayers.isAnchor(card),
                                        maxHeight: max(1, viewportSize.height - 32), editTitle: {
                    menu = nil
                    editTitle(card)
                  }, perform: { choice in
                    menu = nil
                    action(id, choice)
                  }, dismiss: { menu = nil })
                } else if target.cardID == nil {
                  Button {
                    menu = nil
                    newNote(point, anchor)
                  } label: {
                    Label("New Note", systemImage: "plus.rectangle")
                      .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.horizontal, 12)
                      .contentShape(Rectangle())
                  }
                  .buttonStyle(.plain)
                }
              }
              .frame(width: viewportSize.width, height: viewportSize.height)
            }
          }.allowsHitTesting(menu != nil)
        }
        if freeform && arranging {
          HStack {
            Text("Drag a card.").font(.caption).foregroundStyle(.secondary)
            if let card = cards.first(where: { $0.id == toolbarID }), card.mindPos != nil {
              Button("Reset position") { resetPosition(card) }.font(.caption).frame(minHeight: 44)
            }
            Button("Done") { endArrangement() }.frame(minHeight: 44)
          }.frame(minHeight: 44)
        }
      }
      // A scroll view touching the safe-area edge extends beneath the home
      // indicator. Keep its native bounds aligned with the measured viewport.
      .padding(.bottom, 1 / displayScale)
      .overlay(alignment: .topLeading) {
        MapActionOverlay(modeFrame: corners.modeFrame, position: position, geometry: geometry, target: target, cards: cards,
                         frames: frames, menuOpen: menu != nil,
                         hidesLayer: search.hidesLayer, action: action)
      }
    }
    // Hit testing uses the resting frames captured at lift. A fold, layout
    // change or a different map can invalidate those before a drop arrives.
    .onChange(of: frames) { drag.cancel() }
    .onChange(of: acceptsBranchDrops) { if !acceptsBranchDrops { drag.cancel() } }
    .onDisappear {
      pendingFocus?.cancel()
      position.finishPresentation()
      position.pendingTitleTap = nil
      drag.cancel()
      memory?.flush()
      position.selecting = false
      if arranging { endArrangement() }
    }
    .onChange(of: search.presented) { if search.presented { position.selecting = false } }
    .onChange(of: viewportSize) { menu = nil }
    .onChange(of: menu?.cardID.map { frames[$0] != nil }) { _, visible in
      if visible == false { menu = nil }
    }
    .background {
      MapKeyRoute(focus: keyboard, enabled: acceptsKeyboardCommands,
                  keys: MapKey.cardKeys + (focused ? [.leaveBranch] : []), action: keyAction)
    }
    .onAppear {
      motion.attach(probe: paperProbe, position: position)
      #if DEBUG
      LargeSplitCadenceDriver.startIfNeeded(paperProbe: paperProbe) { next in
        MotionTokens.withMotion(MotionTokens.camera, reduceMotion: true) { zoom = next }
      }
      #endif
    }
    .onChange(of: scale, initial: true) { _, value in position.scale = value }
  }

  private func card(at point: CGPoint) -> NoteCard? {
    guard bounds.contains(point) else { return nil }
    return cards.last { frames[$0.id]?.contains(point) == true }
  }

  private func viewportPoint(_ point: CGPoint, scale: CGFloat) -> CGPoint {
    CGPoint(x: position.origin.x + point.x * scale, y: position.origin.y + point.y * scale)
  }

  private func scrollZoom(_ delta: CGFloat, from paper: CGPoint, at pointer: CGPoint,
                          state: UIGestureRecognizer.State) {
    if wheelFactor == nil {
      openingFit = nil
      zoomCenter = nil
      motion.cancel()
      wheelAnchor = WheelAnchor(canvas: CGPoint(x: paper.x / zoom, y: paper.y / zoom), pointer: pointer)
    }
    let current = zoom * (wheelFactor ?? 1)
    let next = min(3, max(minimumZoom, current * CanvasViewport.scrollZoomFactor(deltaY: delta)))
    if state == .ended || state == .cancelled {
      zoom = next
      wheelFactor = nil
      // The last live frame may have already restored this anchor.
      if next == position.scale { wheelAnchor = nil }
    } else {
      wheelFactor = next / zoom
    }
  }

  private func revealFocus(_ id: UUID?, _ proxy: ScrollViewProxy, _ geometry: MapScrollGeometry) {
    // A note placed on visible paper stays under the touch when it becomes selected.
    if freeform, let id, let rect = frames[id],
       geometry.visible(origin: position.origin).contains(rect.origin) { return }
    center(id, proxy, geometry)
  }

  private func center(_ id: UUID?, _ proxy: ScrollViewProxy, _ geometry: MapScrollGeometry) {
    guard let id, var rect = frames[id] else { return }
    motion.cancel()
    motion.clearRecentFoldAnchor()
    if editingTitleID == id {
      let layer = !position.hidesCardControls(in: search) && !search.hidesLayer
      let focus = geometry.inlineTitleFocus(in: rect, reservingLayer: layer)
      proxy.scrollTo("Map origin", anchor: geometry.anchor(center: focus))
      return
    }
    let alignMatch = id == search.current && id == toolbarID && !search.previewOnly
    if projectedRowID == nil, let measured = surfaceHeight[.docked(id)] ?? surfaceHeight[.plain(id)] {
      rect.size.height = max(rect.size.height, measured)
    }
    let cardHeight = rect.height * geometry.scale
    let topClearance: CGFloat = (position.hidesCardControls(in: search) || search.hidesLayer)
      ? 12
      : MapCornerLayout.toolbarTop + 10
    let bottomMargin: CGFloat = 24
    let isTall = cardHeight > max(1, geometry.viewport.height - topClearance - bottomMargin)
    let target: CGPoint
    let alignment: UnitPoint
    if isTall && !alignMatch {
      target = CGPoint(x: rect.midX, y: rect.minY)
      let yFraction = min(0.45, max(0.02, topClearance / max(1, geometry.viewport.height)))
      alignment = UnitPoint(x: 0.5, y: yFraction)
    } else {
      target = CGPoint(x: rect.midX, y: rect.midY)
      alignment = alignMatch
        ? MapCornerLayout.searchAlignment(height: geometry.viewport.height, cardHeight: cardHeight)
        : UnitPoint.center
    }
    MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion || !viewportReady) {
      proxy.scrollTo("Map origin", anchor: geometry.anchor(center: target, at: alignment))
    }
  }

  private func endArrangement() {
    toolbarID = nil
    position.arranging = false
  }

  private func layoutControls(horizontal: Bool) -> some View {
    let layout = horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
    return layout {
      MapModeButton(selecting: false, active: !position.selecting && !arranging) {
        if arranging { endArrangement() }
        position.selecting = false
      }
      MapModeButton(selecting: true, active: position.selecting) {
        endArrangement()
        keyboard.abandon()
        position.selectionSeed = []
        position.selecting = true
      }.disabled(editingTitleID != nil)
    }
  }

  private func fitMap(_ purpose: MobileMapFit.Purpose, animated: Bool = true) {
    motion.cancel()
    motion.clearRecentFoldAnchor()
    let corners = cornerLayout
    let viewport = CGRect(origin: viewportOrigin, size: viewportSize)
    let grip = viewport.intersection(gripFrame).offsetBy(dx: -viewport.minX, dy: -viewport.minY)
    let fit = MobileMapFit(nodes: cards.compactMap { frames[$0.id] }, viewport: viewportSize, purpose: purpose,
                           corners: showsCanvasControls(lift: corners.lift) ? corners : nil, grip: grip)
    position.fitRequested = false
    zoomCenter = nil
    wheelAnchor = nil
    openingFit = purpose == .opening ? fit : nil
    let shouldAnimate = animated && purpose != .opening && viewportReady
    animateNextFit = shouldAnimate
    MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion || !shouldAnimate) {
      zoom = fit.scale
    }
    fitCenter = fit.center
    fitRequest += 1
  }

  private func zoomControls(_ geometry: MapScrollGeometry) -> some View {
    func change(_ target: CGFloat) {
      openingFit = nil
      let next = min(3, max(minimumZoom, target))
      guard next != zoom else { return }
      // A registered keyboard shortcut can outlive the render that supplied its action.
      let current = MapScrollGeometry(content: geometry.content, viewport: viewportSize, scale: zoom)
      let visible = current.visible(origin: position.origin)
      wheelAnchor = nil
      zoomCenter = CGPoint(x: visible.midX, y: visible.midY)
      MotionTokens.withMotion(MotionTokens.camera, reduceMotion: reduceMotion || !viewportReady) {
        zoom = next
      }
    }
    return MapZoomControls(scale: geometry.scale, metrics: controlMetrics, shortcuts: acceptsKeyboardCommands,
                           zoomOut: { change(zoom / 1.2) }, reset: { change(1) },
                           zoomIn: { change(zoom * 1.2) }, fit: { fitMap(.fit) })
  }
}

struct CardImage: View {
  @EnvironmentObject var store: Store
  let key: String?
  let topicID: UUID
  let limit: CGFloat
  // Expanding a scan changes its layout without triggering another decode.
  var displayLimit: CGFloat? = nil
  private struct Request: Equatable {
    let libraryID: UUID
    let topicID: UUID
    let key: String
    let pixels: Int
  }

  // A completed request with a nil image is a real lookup failure. While
  // loading, never show an error or reuse another library's preview.
  private struct Preview {
    let request: Request
    let image: UIImage?
  }

  @State private var preview: Preview?

  var body: some View {
    if let key, !key.isEmpty {
      let library = store.library
      let request = Request(libraryID: library.id, topicID: topicID, key: key, pixels: Int(limit * 3))
      // Group forwards task to its changing child. In a Form, replacing
      // the placeholder with the image can then restart the load forever.
      VStack(spacing: 0) {
        if let preview, preview.request == request {
          if let image = preview.image {
            Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: displayLimit ?? limit)
              .accessibilityLabel("Image excerpt")
          } else {
            Text("Image unavailable").font(.caption).foregroundStyle(.secondary)
          }
        } else {
          ProgressView().accessibilityLabel("Loading image")
        }
      }
      .task(id: request) {
        guard preview?.request != request || preview?.image == nil else { return }
        let url = await CardImageRecovery.shared.resolve(key, in: topicID, library: library, db: store.db)
        guard !Task.isCancelled else { return }
        let image = await Task.detached(priority: .utility) { () -> UIImage? in
          guard let url, let cg = try? ExcerptImage.saved(url).pixels(limit: request.pixels) else { return nil }
          return UIImage(cgImage: cg)
        }.value
        guard !Task.isCancelled else { return }
        preview = Preview(request: request, image: image)
      }
    }
  }
}

struct DeckDetail: View {
  private struct Member: Hashable { let topic: UUID; let card: UUID }
  let id: UUID
  @EnvironmentObject var store: Store
  @Environment(\.dismiss) private var dismiss
  @State private var cards: [NoteCard] = []
  @State private var due: Set<UUID> = []
  @State private var lastReview: Date?
  @State private var query = ""
  @State private var adding = false
  @State private var renaming = false
  @State private var deleting = false
  @State private var name = ""
  @State private var share: SharedFile?
  private var deck: CardDeck? { store.decks.first { $0.id == id } }

  @State private var revision = UUID()

  private func reload() async {
    guard let db = store.db else { return }
    do {
      let (members, pending, last) = try await Task.detached(priority: .userInitiated) { [id] in
        let plan = try StudySchedule.load(db, deck: id)
        return (try db.cardsForDeck(deckId: id), Set(plan.due(plan.ids)), try db.allDeckReviews()[id])
      }.value
      guard !Task.isCancelled else { return }
      cards = members
      due = pending
      lastReview = last
    } catch { if !Task.isCancelled { store.error = error.localizedDescription } }
  }

  var body: some View {
    List {
      Section {
        NavigationLink {
          Review(deck: id)
        } label: {
          Label("Review due cards (\(due.count))", systemImage: "rectangle.stack")
        }
        Button("Add cards", systemImage: "plus") { adding = true }
        Button("Share Anki TSV", systemImage: "square.and.arrow.up") {
          store.run { share = try SharedFile("Deck.tsv", text: AnkiExporter.export(cards: cards)) }
        }.disabled(cards.isEmpty)
      } footer: {
        if let lastReview { Text("Last reviewed \(lastReview.formatted())") }
      }
      Section("Cards (\(cards.count))") {
        ForEach(
          cards.filter {
            query.isEmpty || $0.searchableText.localizedCaseInsensitiveContains(query)
          }
        ) { card in
          let topic = store.topics.first { $0.id == card.topicId }
          NavigationLink(value: Member(topic: card.topicId, card: card.id)) {
            VStack(alignment: .leading) {
              Text(card.heading).lineLimit(3)
              Text(
                [topic?.title, due.contains(card.id) ? "Due" : nil].compactMap { $0 }.joined(
                  separator: " · ")
              )
              .font(.caption).foregroundStyle(.secondary)
            }
          }.swipeActions {
            Button("Remove", role: .destructive) {
              store.run {
                try store.db?.removeCardsFromDeck(cardIds: [card.id], deckId: id)
                revision = UUID()
              }
            }
          }
        }
      }
      Section {
        Button("Rename deck") {
          name = deck?.title ?? ""
          renaming = true
        }
        Button("Delete deck", role: .destructive) { deleting = true }
      }
    }
    .navigationDestination(for: Member.self) { member in
      if let topic = store.topics.first(where: { $0.id == member.topic }), let db = store.db {
        Reader(topic: topic, db: db, initialCard: member.card)
      } else {
        ContentUnavailableView("Notebook unavailable", systemImage: "book.closed")
      }
    }
    .navigationTitle(deck?.title ?? "Deck")
    .searchable(text: $query, prompt: "Find a card")
    .task(id: revision) { await reload() }
    .sheet(item: $share) { ShareSheet(file: $0) }
    .sheet(isPresented: $adding) {
      DeckPicker(existing: Set(cards.map(\.id))) { ids in
        guard let db = store.db else { return }
        try db.transaction { try db.addCardsToDeck(cardIds: ids, deckId: id) }
        revision = UUID()
      }
    }
    .alert("Rename deck", isPresented: $renaming) {
      TextField("Name", text: $name)
      Button("Save") {
        store.run {
          guard var updated = deck else { return }
          updated.title = name.trimmingCharacters(in: .whitespacesAndNewlines)
          updated.updatedAt = Date()
          try store.db?.updateDeck(updated)
          try store.refresh()
        }
      }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      Button("Cancel", role: .cancel) {}
    }
    .alert("Delete this deck?", isPresented: $deleting) {
      Button("Delete", role: .destructive) {
        store.run {
          try store.db?.deleteDeck(id: id)
          try store.refresh()
          dismiss()
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Notebook cards and their review schedules will be kept.")
    }
  }
}

private struct DeckPicker: View {
  let existing: Set<UUID>
  let save: ([UUID]) throws -> Void
  @EnvironmentObject var store: Store
  @Environment(\.dismiss) private var dismiss
  @State private var selection: Set<UUID> = []
  @State private var error: String?
  var body: some View {
    NavigationStack {
      List(store.topics) { topic in
        NavigationLink(topic.title) {
          DeckCandidates(topic: topic, existing: existing, selection: $selection)
        }
      }
      .navigationTitle("Choose notebooks")
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
    }
    .safeAreaInset(edge: .bottom) {
      Button("Add selected (\(selection.count))") {
        do {
          try save(Array(selection))
          dismiss()
        } catch { self.error = error.localizedDescription }
      }.buttonStyle(.borderedProminent).disabled(selection.isEmpty).padding()
    }
    .alert(
      "Could not add cards",
      isPresented: Binding(get: { error != nil }, set: { _ in error = nil })
    ) {
      Button("OK") {}
    } message: {
      Text(error ?? "")
    }
  }
}

private struct DeckCandidates: View {
  let topic: Topic
  let existing: Set<UUID>
  @Binding var selection: Set<UUID>
  @EnvironmentObject var store: Store
  @State private var cards: [NoteCard] = []
  @State private var query = ""
  @State private var error: String?
  var body: some View {
    let visible = cards.filter {
      query.isEmpty || $0.searchableText.localizedCaseInsensitiveContains(query)
    }
    let ids = Set(visible.map(\.id))
    let all = ids.isSubset(of: selection)
    List {
      if let error {
        Text(error).foregroundStyle(.red)
      } else if visible.isEmpty {
        Text("No matching cards left to add.")
      } else {
        Button(all ? "Clear visible" : "Select visible") {
          if all { selection.subtract(ids) } else { selection.formUnion(ids) }
        }
        ForEach(visible) { card in
          Button {
            if !selection.insert(card.id).inserted { selection.remove(card.id) }
          } label: {
            Label(
              card.heading,
              systemImage: selection.contains(card.id) ? "checkmark.circle.fill" : "circle"
            ).lineLimit(3)
          }.accessibilityValue(selection.contains(card.id) ? "Selected" : "Unselected")
        }
      }
    }
    .navigationTitle(topic.title)
    .searchable(text: $query, prompt: "Search cards and tags")
    .task {
      do {
        guard let db = store.db else { return }
        cards = NoteCard.filterMarginNoteDocumentRootCard(from: try db.cardsForTopic(id: topic.id))
          .filter { !existing.contains($0.id) }
      } catch { self.error = error.localizedDescription }
    }
  }
}

#if DEBUG
@MainActor private enum LargeSplitCadenceDriver {
  static let isEnabled = LibraryStorage.current.isolated
    && ["-isolatedStudyTest", "-largeStudy", "-profileCadence"].allSatisfy(CommandLine.arguments.contains)
    && !CommandLine.arguments.contains("-preferStudySnapshot")

  private static let targetZoom: CGFloat = 0.85
  private static let targetTravel: CGFloat = 3000
  private static let minimumTravel: CGFloat = 2500
  private static let expectedCards = 564
  private static let expectedPages = 441
  private static var didStart = false

  @MainActor private struct Axis {
    let scrollView: UIScrollView
    let start: CGPoint
    let range: ClosedRange<CGFloat>
    let distance: CGFloat
    var minY = CGFloat.infinity
    var maxY = -CGFloat.infinity

    var moved: CGFloat {
      maxY >= minY ? maxY - minY : 0
    }

    mutating func reset() {
      minY = .infinity
      maxY = -.infinity
      scrollView.setContentOffset(start, animated: false)
    }

    mutating func step(_ fraction: CGFloat) {
      let targetY = clamp(start.y + distance * fraction, to: range)
      scrollView.setContentOffset(CGPoint(x: start.x, y: targetY), animated: false)
      let currentY = scrollView.contentOffset.y
      minY = min(minY, currentY)
      maxY = max(maxY, currentY)
    }
  }

  static func startIfNeeded(
    paperProbe: MapPaperOrigin.Probe,
    setZoom: @escaping @MainActor (CGFloat) -> Void
  ) {
    guard isEnabled, !didStart else { return }
    didStart = true
    Task { @MainActor in
      await run(paperProbe: paperProbe, setZoom: setZoom)
    }
  }

  private static func log(_ message: String) {
    print(message)
    fflush(stdout)
  }

  private static func fail(_ message: String) {
    log("[LargeSplitCadence] ERROR: \(message)")
  }

  private static func clamp(_ value: CGFloat, to range: ClosedRange<CGFloat>) -> CGFloat {
    min(range.upperBound, max(range.lowerBound, value))
  }

  private static func axisRange(_ scrollView: UIScrollView, vertical: Bool) -> ClosedRange<CGFloat> {
    let insets = scrollView.adjustedContentInset
    let lower = vertical ? -insets.top : -insets.left
    let upper = vertical
      ? scrollView.contentSize.height - scrollView.bounds.height + insets.bottom
      : scrollView.contentSize.width - scrollView.bounds.width + insets.right
    return lower...max(lower, upper)
  }

  private static func isVisible(_ view: UIView, in window: UIWindow) -> Bool {
    let intersection = view.convert(view.bounds, to: window).intersection(window.bounds)
    return view.window === window
      && !view.isHidden
      && view.alpha > 0.01
      && !intersection.isNull
      && intersection.width >= 120
      && intersection.height >= 120
  }

  private static func findPDF(in view: UIView, window: UIWindow) -> (PDFView, UIScrollView)? {
    guard !view.isHidden, view.alpha > 0.01 else { return nil }
    if let pdfView = view as? PDFView,
       (pdfView.document?.pageCount ?? 0) > 0,
       let scrollView = pdfView.documentView?.enclosingScroll,
       isVisible(scrollView, in: window) {
      return (pdfView, scrollView)
    }
    return view.subviews.lazy.compactMap { findPDF(in: $0, window: window) }.first
  }

  private static func isClose(_ first: [CGFloat], _ second: [CGFloat]) -> Bool {
    zip(first, second).allSatisfy { abs($0 - $1) <= 1 }
  }

  private static func run(
    paperProbe: MapPaperOrigin.Probe,
    setZoom: @escaping @MainActor (CGFloat) -> Void
  ) async {
    let readyDeadline = ContinuousClock.now + .seconds(25)
    var previousSnapshot: [CGFloat]?
    var stableCount = 0
    var ready: (UIWindow, MapPaperOrigin.PaperView, UIScrollView, PDFView, UIScrollView)?

    while ContinuousClock.now < readyDeadline, ready == nil {
      if let paper = paperProbe.view as? MapPaperOrigin.PaperView,
         let window = paper.window,
         !paper.isHidden,
         paper.alpha > 0.01,
         let mapScroll = paper.enclosingScroll,
         isVisible(mapScroll, in: window),
         let (pdfView, pdfScroll) = findPDF(in: window, window: window) {
        window.layoutIfNeeded()
        let cards = paper.frames.count
        let pages = pdfView.document?.pageCount ?? 0
        if cards >= 500 && pages >= 400 {
          let snapshot: [CGFloat] = [
            CGFloat(cards * 2),
            CGFloat(pages * 2),
            paper.mapScale * 200,
            mapScroll.bounds.width,
            mapScroll.bounds.height,
            mapScroll.contentSize.width,
            mapScroll.contentSize.height,
            pdfScroll.bounds.width,
            pdfScroll.bounds.height,
            pdfScroll.contentSize.width,
            pdfScroll.contentSize.height
          ]
          stableCount = previousSnapshot.map { isClose($0, snapshot) ? stableCount + 1 : 1 } ?? 1
          previousSnapshot = snapshot
          if stableCount >= 3 {
            ready = (window, paper, mapScroll, pdfView, pdfScroll)
          }
        }
      }
      if ready == nil {
        do {
          try await Task.sleep(for: .milliseconds(150))
        } catch {
          return
        }
      }
    }

    guard let (window, paper, mapScroll, pdfView, pdfScroll) = ready else {
      return fail("Timed out waiting for stable split views")
    }
    let cardCount = paper.frames.count
    let pageCount = pdfView.document?.pageCount ?? 0
    guard cardCount == expectedCards, pageCount == expectedPages else {
      return fail("Unexpected fixture counts cards=\(cardCount) pages=\(pageCount)")
    }

    let zoomBefore = paper.mapScale
    setZoom(targetZoom)
    let zoomDeadline = ContinuousClock.now + .seconds(3)
    var previousZoomSize: [CGFloat] = [0, 0]
    var zoomStableCount = 0
    while ContinuousClock.now < zoomDeadline {
      window.layoutIfNeeded()
      let currentSize = [mapScroll.contentSize.width, mapScroll.contentSize.height]
      if abs(paper.mapScale - targetZoom) < 0.01 {
        zoomStableCount = isClose(previousZoomSize, currentSize) ? zoomStableCount + 1 : 1
        previousZoomSize = currentSize
        if zoomStableCount >= 2 { break }
      } else {
        zoomStableCount = 0
      }
      do {
        try await Task.sleep(for: .milliseconds(100))
      } catch {
        return
      }
    }
    window.layoutIfNeeded()
    guard abs(paper.mapScale - targetZoom) < 0.01 else {
      return fail("Zoom did not settle at \(targetZoom)")
    }

    let contentBounds = paper.frames.values.reduce(CGRect.null) { $0.union($1) }
    let mapX = axisRange(mapScroll, vertical: false)
    let mapY = axisRange(mapScroll, vertical: true)
    let pdfX = axisRange(pdfScroll, vertical: false)
    let pdfY = axisRange(pdfScroll, vertical: true)
    var mapStart = CGPoint(x: clamp(mapScroll.contentOffset.x, to: mapX), y: mapY.lowerBound)
    var mapMaxY = mapY.upperBound
    if !contentBounds.isNull {
      let topPoint = CGPoint(
        x: max(0, contentBounds.minX * paper.mapScale),
        y: max(0, contentBounds.minY * paper.mapScale)
      )
      let top = paper.convert(topPoint, to: mapScroll)
      mapStart = CGPoint(x: clamp(top.x - 16, to: mapX), y: clamp(top.y - 16, to: mapY))
      let bottom = paper.convert(CGPoint(x: 0, y: contentBounds.maxY * paper.mapScale), to: mapScroll).y
      let cardMaxY = clamp(bottom - mapScroll.bounds.height + 16, to: mapStart.y...mapY.upperBound)
      if cardMaxY > mapStart.y {
        mapMaxY = cardMaxY
      }
    }
    var mapAxis = Axis(
      scrollView: mapScroll,
      start: mapStart,
      range: mapY,
      distance: min(targetTravel, max(0, mapMaxY - mapStart.y))
    )
    let pdfStart = CGPoint(x: clamp(pdfScroll.contentOffset.x, to: pdfX), y: pdfY.lowerBound)
    var pdfAxis = Axis(
      scrollView: pdfScroll,
      start: pdfStart,
      range: pdfY,
      distance: min(targetTravel, max(0, pdfY.upperBound - pdfStart.y))
    )
    guard mapAxis.distance >= minimumTravel, pdfAxis.distance >= minimumTravel else {
      return fail("Insufficient scroll travel map=\(Int(mapAxis.distance)) pdf=\(Int(pdfAxis.distance))")
    }

    mapAxis.reset()
    pdfAxis.reset()
    log(
      "[LargeSplitCadence] start cards=\(cardCount) pages=\(pageCount) "
        + "zoomBefore=\(String(format: "%.2f", zoomBefore)) "
        + "zoom=\(String(format: "%.2f", paper.mapScale)) "
        + "mapStartY=\(Int(mapAxis.start.y.rounded())) mapDist=\(Int(mapAxis.distance.rounded())) "
        + "pdfStartY=\(Int(pdfAxis.start.y.rounded())) pdfDist=\(Int(pdfAxis.distance.rounded()))"
    )

    do {
      try await Task.sleep(for: .seconds(2))
      let phases: [(name: String, moveMap: Bool, movePDF: Bool)] = [
        ("ios-map", true, false),
        ("ios-pdf", false, true),
        ("ios-split", true, true)
      ]
      for (index, phase) in phases.enumerated() {
        guard paper.window === window, pdfView.window === window else {
          return fail("Split views detached before \(phase.name)")
        }
        mapAxis.reset()
        pdfAxis.reset()
        if index > 0 {
          try await Task.sleep(for: .milliseconds(250))
        }
        var ticks = 0
        let csv = try await FrameCadenceProbe.run(window: window, phase: phase.name, seconds: 4) { progress in
          ticks += 1
          let fraction = CGFloat(0.5 - 0.5 * cos(2 * .pi * min(1, max(0, progress))))
          if phase.moveMap { mapAxis.step(fraction) }
          if phase.movePDF { pdfAxis.step(fraction) }
        }
        guard ticks > 0 else {
          return fail("\(phase.name) recorded 0 ticks")
        }
        guard !phase.moveMap || mapAxis.moved >= minimumTravel else {
          return fail("\(phase.name) insufficient map movement \(Int(mapAxis.moved.rounded()))")
        }
        guard !phase.movePDF || pdfAxis.moved >= minimumTravel else {
          return fail("\(phase.name) insufficient pdf movement \(Int(pdfAxis.moved.rounded()))")
        }
        log(
          "[LargeSplitCadence] phase=\(phase.name) csv=\(csv.path) ticks=\(ticks) "
            + "mapMoved=\(Int(mapAxis.moved.rounded())) pdfMoved=\(Int(pdfAxis.moved.rounded()))"
        )
      }
      log("[LargeSplitCadence] done cards=\(cardCount) pages=\(pageCount)")
    } catch {
      fail(error.localizedDescription)
    }
  }
}
#endif
