import SwiftUI

struct ShelfMenuAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

public enum LibraryPanelLayout {
    public static let width: CGFloat = 620
    public static let height: CGFloat = 460
    public static let aliasWidth: CGFloat = 220
    public static let editorSpacing: CGFloat = 6
}

public struct LibraryStatusBadges: View {
    private let active: Bool
    private let isDefault: Bool

    public init(active: Bool, isDefault: Bool) {
        self.active = active
        self.isDefault = isDefault
    }

    public var body: some View {
        HStack(spacing: 8) {
            if active {
                Text("ACTIVE")
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.green, in: Capsule())
            }
            if isDefault {
                HStack(spacing: 3) {
                    Image(systemName: "star.fill").font(.system(size: 8)).accessibilityHidden(true)
                    Text("DEFAULT")
                }
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Color.blue, in: Capsule())
            }
        }
        .font(.system(size: 9.5, weight: .bold))
        .foregroundStyle(.white)
        .fixedSize()
    }
}

public struct LibraryLoadingOverlay: View {
    private let message: String

    public init(message: String) {
        self.message = message
    }

    public var body: some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
            VStack(spacing: 16) {
                ProgressView()
                    .controlSize(.large)
                Text(message)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
            }
            .environment(\.colorScheme, .dark)
            .padding(28)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(white: 0.15).opacity(0.94))
                    .shadow(color: .black.opacity(0.4), radius: 16, x: 0, y: 6)
            )
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

public enum ShelfMenuLayout {
    public static let width: CGFloat = 335
    public static let sidebarInset = MarginNoteTheme.sidebarWidth + 6
    public static let bottomInset: CGFloat = 16
    static let listHeight: CGFloat = 220
    static let documentWidth: CGFloat = 220
    static let folderWidth: CGFloat = 210
}

public extension View {
    func shelfMenuBackground(_ color: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        return background(shape.fill(color)
            .shadow(color: .black.opacity(0.24), radius: 14, x: 2, y: 5))
            .overlay(shape.stroke(Color.secondary.opacity(0.22), lineWidth: 0.5).allowsHitTesting(false))
    }
}

struct ShelfMenuLabel: View {
    let title: String
    let icon: String
    let tint: Color
    let submenu: Bool
    let textColor: Color
    let multiline: Bool

    init(title: String, icon: String, tint: Color = .primary, submenu: Bool = false,
         textColor: Color = .primary, multiline: Bool = false) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.submenu = submenu
        self.textColor = textColor
        self.multiline = multiline
    }

    @State private var hovered = false
    #if os(iOS)
    @ScaledMetric(relativeTo: .footnote) private var size = 12.5
    #else
    private let size = 12.5
    #endif

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundStyle(tint)
                .frame(width: 16)
            Text(verbatim: title)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(textColor)
                #if os(macOS)
                .lineLimit(multiline ? nil : 1)
                #else
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                #endif
            Spacer(minLength: 0)
            if submenu {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        #if os(iOS)
        .frame(minHeight: 44)
        #endif
        .background(hovered ? (textColor == .red ? Color.red : .secondary).opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
    }
}

// Both shelves use the same rows, separators and order. A missing callback
// hides an unsupported action, such as PDF import on a recording.
struct ShelfItemActions: View {
    let folder: Bool
    let canStudy: Bool
    let study: () -> Void
    let move: () -> Void
    let library: (() -> Void)?
    let rename: () -> Void
    let highlights: (() -> Void)?
    let export: (() -> Void)?
    let delete: () -> Void

    private var divider: some View {
        #if os(iOS)
        // The 44-point touch rows already leave space around separators.
        Divider()
        #else
        Divider().padding(.vertical, 2)
        #endif
    }

    var body: some View {
        Group {
            Button(action: study) {
                ShelfMenuLabel(title: "Add to Study…", icon: "book.fill",
                               tint: canStudy ? .accentColor : .secondary, textColor: canStudy ? .primary : .secondary)
            }.disabled(!canStudy)
            divider
            Button(action: move) {
                ShelfMenuLabel(title: "Move to…", icon: "folder", submenu: true)
            }
            if let library {
                Button(action: library) {
                    ShelfMenuLabel(title: "Move to Library…", icon: "externaldrive")
                }
            }
            if folder { divider }
            Button(action: rename) {
                ShelfMenuLabel(title: folder ? "Rename Folder…" : "Rename…", icon: "pencil")
            }
            divider
            if let highlights {
                Button(action: highlights) {
                    ShelfMenuLabel(title: "Import PDF Highlights…", icon: "highlighter")
                }
                divider
            }
            if let export {
                Button(action: export) {
                    ShelfMenuLabel(title: "Export to MarginNote Package (.marginpkg)…", icon: "square.and.arrow.up",
                                   multiline: true)
                }
                divider
            }
            Button(role: .destructive, action: delete) {
                ShelfMenuLabel(title: folder ? "Delete Folder" : "Delete", icon: "trash", tint: .red, textColor: .red)
            }
        }.buttonStyle(.plain)
    }
}

public enum RecentLibraries {
    public static let title = "Open Recent Library"
    public static let limit = 10

    // Desktop history uses paths. Mobile libraries keep their IDs when renamed.
    public static func recording<ID: Hashable>(_ opened: ID, in previous: [ID]) -> [ID] {
        var seen: Set<ID> = [opened]
        var result = [opened]
        for item in previous where seen.insert(item).inserted {
            result.append(item)
            if result.count == limit { break }
        }
        return result
    }
}

public enum LibraryCommand: String, CaseIterable {
    case open = "Open Document…"
    case backup = "Open MarginNote Database or Backup…"
    case manage = "Manage Libraries…"

    public var shortcut: KeyboardShortcut {
        switch self {
        case .open: KeyboardShortcut("o")
        case .backup: KeyboardShortcut("o", modifiers: [.command, .shift])
        case .manage: KeyboardShortcut("l", modifiers: [.command, .shift])
        }
    }
}

public enum MainNavigationTab: String, CaseIterable, Identifiable {
    case document = "Document"
    case study = "Study"
    case notes = "Notes"
    case review = "Review"
    case reference = "Reference"

    public var id: String { rawValue }

    public var shortcut: KeyboardShortcut {
        let digit: KeyEquivalent = switch self {
        case .document: "1"
        case .study: "2"
        case .notes: "3"
        case .review: "4"
        case .reference: "5"
        }
        return KeyboardShortcut(digit, modifiers: .command)
    }

    public var icon: String {
        switch self {
        case .document: return "doc.text.fill"
        case .study: return "arrow.triangle.branch"
        case .notes: return "note.text"
        case .review: return "rectangle.stack.badge.play"
        case .reference: return "books.vertical"
        }
    }
}

struct ShelfDropOutline: View {
    let targeted: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .stroke(Color.accentColor, lineWidth: targeted ? 3 : 0)
            .padding(4)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Shared empty-state layout used across Document, Study, Notes, Review, and Reference
/// so every main tab shares the same icon weight, typography, spacing, and button styles.
struct ShelfEmptyState<Actions: View>: View {
    let icon: String
    let title: String
    var detail: String? = nil
    var minHeight: CGFloat = 300
    @ViewBuilder var actions: () -> Actions

    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var detailSize: CGFloat = 13
    #else
    private let detailSize: CGFloat = 13
    #endif

    init(icon: String, title: String, detail: String? = nil, minHeight: CGFloat = 300,
         @ViewBuilder actions: @escaping () -> Actions = { EmptyView() }) {
        self.icon = icon
        self.title = title
        self.detail = detail
        self.minHeight = minHeight
        self.actions = actions
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: detailSize))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 360)
            }
            actions()
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, minHeight: minHeight)
    }
}

/// Shared prominent/standard action button matching Document shelf's empty-state controls.
struct ShelfEmptyButton: View {
    let title: String
    var prominent: Bool = false
    let action: () -> Void

    var body: some View {
        let button = Button(title, action: action)
        #if os(iOS)
        button.buttonStyle(ShelfButtonStyle(kind: prominent ? .prominent : .standard, compact: true))
        #else
        if prominent {
            button.buttonStyle(.borderedProminent)
        } else {
            button.buttonStyle(.bordered)
        }
        #endif
    }
}

struct EmptyDocumentShelf: View {
    let folderName: String?
    let hasParent: Bool
    let searching: Bool
    let onImport: () -> Void
    let onCreate: () -> Void
    let onBack: () -> Void
    var onSample: (() -> Void)?

    #if os(iOS)
    private let instructions = "This folder is empty. Create a subfolder, use Move to… below a document to move it here, or import a new file."
    #else
    private let instructions = "This folder is empty. Create a subfolder, right-click any document to move it here, or import a new file."
    #endif

    var body: some View {
        ShelfEmptyState(
            icon: searching ? "magnifyingglass" : folderName == nil ? "doc.badge.plus" : "folder",
            title: searching ? "No Documents Found" : folderName ?? "No Documents",
            detail: searching ? "Try a different title or clear the search." : (folderName != nil ? instructions : nil)
        ) {
            if !searching {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { actions }.fixedSize(horizontal: true, vertical: false)
                    VStack(spacing: 4) { actions }
                }
                #if os(iOS)
                if folderName == nil, let onSample {
                    Button("Try a sample PDF", action: onSample)
                        .buttonStyle(ShelfButtonStyle(kind: .link))
                }
                #endif
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if folderName == nil {
            ShelfEmptyButton(title: "Import Document / Media…", prominent: true, action: onImport)
            ShelfEmptyButton(title: "Create Folder", action: onCreate)
        } else {
            ShelfEmptyButton(title: "New Subfolder", prominent: true, action: onCreate)
                .accessibilityIdentifier("shelf.empty.create")
            ShelfEmptyButton(title: "Import to Folder…", action: onImport)
            ShelfEmptyButton(title: hasParent ? "Back to Parent Folder" : "Back to All Documents", action: onBack)
        }
    }
}

struct ShelfTitle: View {
    let title: String
    var folder = false
    #if os(iOS)
    @ScaledMetric(relativeTo: .caption) private var scale: CGFloat = 1
    #else
    private let scale: CGFloat = 1
    #endif

    var body: some View {
        Text(verbatim: title)
            .font(.system(size: (folder ? 11.5 : 11) * scale, weight: folder ? .medium : .regular))
            .foregroundStyle(.primary)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 28 * scale, alignment: .top)
    }
}

/// The catalog stores zero-based pages for books and whole seconds for media.
/// Never open a PDF, asset or database to draw a tile.
struct ReadingProgress: Equatable {
    let label: String
    let compact: String

    init?(_ book: Document, position: Int? = nil, total: Int? = nil) {
        let count = total ?? book.totalPages
        guard count > 0, position != nil || book.lastVisited != nil ||
                book.lastPageIndex > 0 || book.lastPageOffsetY > 0 else { return nil }
        let index = max(0, position ?? book.lastPageIndex)
        if book.isMedia {
            let time = min(index, count)
            compact = MediaDocumentHelper.formatDuration(Double(time))
            label = compact + " / " + MediaDocumentHelper.formatDuration(Double(count))
        } else {
            let page = min(index, count - 1) + 1
            let percent = Int((Double(page) / Double(count) * 100).rounded())
            compact = "\(page == count ? 100 : min(99, percent))%"
            label = "p. \(page) / \(count) · " + compact
        }
    }

    static func seconds(_ value: Double) -> Int {
        guard value.isFinite, value > 0, value < Double(Int32.max) else { return 0 }
        return Int(value.rounded())
    }
}

struct ShelfDocumentCover: View {
    let title: String
    let format: DocumentFormatStyle
    let cardCount: Int
    let thumbnail: Image?

    let progress: ReadingProgress?

    private var placeholder: String {
        switch format.docType {
        case "video": "film.fill"
        case "audio": "waveform.circle.fill"
        case "pdf", "": "book.closed.fill"
        default: format.symbol
        }
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(Color(red: 0.93, green: 0.91, blue: 0.86))
            .frame(height: ShelfLayout.coverHeight)
            .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
            .overlay {
                if let thumbnail {
                    thumbnail.resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: placeholder)
                            .font(.system(size: 38))
                            .foregroundStyle(.secondary.opacity(0.6))
                        Text(verbatim: title)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .padding(.horizontal, 10)
                    }
                }
            }
            .overlay(alignment: .topLeading) { format.badge }
            .overlay(alignment: .bottom) {
                if let progress {
                    Text(verbatim: progress.label)
                        .font(.system(size: 10, weight: .medium)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.black.opacity(0.72), in: Capsule())
                        .padding(5).allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topTrailing) {
                if cardCount > 0 {
                    Text(String(cardCount))
                        .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 3)
                        .background(MarginNoteTheme.badgeGray.opacity(0.85), in: RoundedRectangle(cornerRadius: 2))
                        .padding(5)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: format.docType.uppercased()))
            .accessibilityHint(progress?.label ?? "")
            .accessibilityValue(cardCount > 0 ? "\(cardCount) \(cardCount == 1 ? "card" : "cards")" : "")
    }
}

// Keep the visible footer 6 points below the title. The extra mobile tap
// area extends into the grid gap, without touching the title or next cover.
struct ShelfFooter<Detail: View>: View {
    let active: Bool
    let label: String
    let action: () -> Void
    var selecting = false
    var cloudID: CloudID?
    var cloudTitle = ""
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            detail()
                .font(.system(size: 9.5))
                .frame(maxWidth: .infinity, minHeight: 16, alignment: .leading)
                .padding(.leading, 4)
                .padding(.top, 6)
            Button(action: action) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary.opacity(0.75))
                    .frame(width: 22, height: 16)
                    .background(active ? Color.secondary.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 3))
                    .anchorPreference(key: ShelfMenuAnchor.self, value: .bounds) { active ? $0 : nil }
                    .padding(.trailing, 4).padding(.top, 6)
                    #if os(iOS)
                    .frame(width: 44, height: 44, alignment: .topTrailing)
                    #endif
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverHint("More actions")
            .accessibilityLabel(label)
            .opacity(selecting ? 0 : 1)
            .allowsHitTesting(!selecting)
            .accessibilityHidden(selecting)
        }
        .overlay(alignment: .top) {
            if let cloudID, !selecting {
                CloudItemButton(id: cloudID, title: cloudTitle)
                    #if os(macOS)
                    .padding(.top, 6)
                    #endif
            }
        }
    }
}

struct ShelfFolderCover: View {
    let itemCount: Int

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.94, green: 0.94, blue: 0.96),
                            Color(red: 0.88, green: 0.89, blue: 0.92)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(height: ShelfLayout.coverHeight)
                .shadow(color: .black.opacity(0.08), radius: 4, x: 0, y: 2)

            VStack(spacing: 12) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 54))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [
                                Color(red: 0.28, green: 0.58, blue: 0.96),
                                Color(red: 0.16, green: 0.44, blue: 0.86)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .shadow(color: Color.blue.opacity(0.2), radius: 3, x: 0, y: 2)

                Text("\(itemCount) \(itemCount == 1 ? "item" : "items")")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(MarginNoteTheme.raised.opacity(0.8), in: Capsule())
            }
        }
    }
}

struct ShelfTabLabel: View {
    let tab: MainNavigationTab
    let isSelected: Bool
    var verticalPadding: CGFloat = 8

    static let captionSize: CGFloat = 10
    var bottomBarSize: CGFloat?

    private var label: some View {
        VStack(spacing: 4) {
            Image(systemName: tab.icon)
                .font(.system(size: 19, weight: .medium))
                .frame(height: 22)
            Text(tab.rawValue)
                .font(.system(size: bottomBarSize ?? Self.captionSize, weight: isSelected ? .medium : .regular))
                .lineLimit(1)
                .minimumScaleFactor(0.9)
        }
        .foregroundStyle(isSelected ? MarginNoteTheme.sidebarTextActive : MarginNoteTheme.sidebarTextInactive)
        .frame(maxWidth: .infinity)
    }

    var body: some View {
        let indicator = isSelected ? MarginNoteTheme.sidebarActiveIndicator : Color.clear
        Group {
            if bottomBarSize != nil {
                label.frame(minHeight: 54)
                    .overlay(alignment: .top) { indicator.frame(height: 3) }
            } else {
                label
                    .padding(.vertical, verticalPadding)
                    .frame(minHeight: 48)
                    .overlay(alignment: .leading) { indicator.frame(width: 3) }
            }
        }
        .background(isSelected ? MarginNoteTheme.sidebarActiveBackground : Color.clear, ignoresSafeAreaEdges: [])
        .contentShape(Rectangle())
    }
}

struct ShelfNotebookCover: View {
    let thumbnail: Image?
    let cardCount: Int

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 3)
                .fill(Color(red: 0.92, green: 0.90, blue: 0.85))
                .frame(height: 180)
                .shadow(color: .black.opacity(0.12), radius: 4, x: 0, y: 2)

            // Mini preview representation of mindmap cards
            VStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        miniCard(color: Color(red: 0.99, green: 0.97, blue: 0.85),
                                 stroke: Color(red: 0.90, green: 0.86, blue: 0.68),
                                 width: 95)
                        Spacer()
                    }
                    HStack {
                        Spacer()
                        miniCard(color: Color(red: 0.90, green: 0.94, blue: 0.99),
                                 stroke: Color(red: 0.76, green: 0.85, blue: 0.96),
                                 width: 85)
                    }
                    HStack {
                        miniCard(color: Color(red: 0.91, green: 0.97, blue: 0.90),
                                 stroke: Color(red: 0.78, green: 0.90, blue: 0.75),
                                 width: 90)
                        Spacer()
                    }
                }
                .padding(.top, 24)
                .padding(.horizontal, 10)

                Spacer()
            }
            .frame(height: 180)

            // Top Left: Mini Document Cover Thumbnail (MarginNote 3 signature)
            if let thumb = thumbnail {
                thumb
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                    .overlay(
                        RoundedRectangle(cornerRadius: 2)
                            .stroke(Color.white.opacity(0.9), lineWidth: 0.8)
                    )
                    .shadow(color: .black.opacity(0.25), radius: 2, x: 0, y: 1)
                    .padding(6)
            } else {
                HStack(spacing: 0) {
                    Image(systemName: "book.closed.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .background(Color(red: 0.85, green: 0.35, blue: 0.25), in: RoundedRectangle(cornerRadius: 2))
                }
                .padding(6)
            }

            // Top Right: Card Count Badge
            if cardCount > 0 {
                HStack {
                    Spacer()
                    Text("\(cardCount)")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .background(MarginNoteTheme.badgeGray.opacity(0.85), in: RoundedRectangle(cornerRadius: 2))
                        .padding(5)
                }
            }
        }

    }

    private func miniCard(color: Color, stroke: Color, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            RoundedRectangle(cornerRadius: 1)
                .fill(Color.black.opacity(0.35))
                .frame(width: width * 0.55, height: 2.5)
            RoundedRectangle(cornerRadius: 1)
                .fill(Color.black.opacity(0.18))
                .frame(width: width * 0.75, height: 2)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
        .frame(width: width, height: 24, alignment: .leading)
        .background(color)
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .overlay(
            RoundedRectangle(cornerRadius: 2)
                .stroke(stroke, lineWidth: 0.8)
        )
    }
}

struct ShelfDeckCover: View {
    let dueCount: Int
    let totalCount: Int

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 3)
                .fill(Color(red: 0.92, green: 0.90, blue: 0.85))
                .frame(height: 180)
                .shadow(color: .black.opacity(0.12), radius: 4, x: 0, y: 2)

            // Flashcard deck preview
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(red: 0.99, green: 0.98, blue: 0.93))
                    .frame(width: 120, height: 36)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(Color(red: 0.85, green: 0.82, blue: 0.76), lineWidth: 0.8)
                    )
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(red: 0.99, green: 0.98, blue: 0.93))
                    .frame(width: 126, height: 42)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(Color(red: 0.85, green: 0.82, blue: 0.76), lineWidth: 0.8)
                    )
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(red: 0.99, green: 0.98, blue: 0.93))
                    .frame(width: 132, height: 48)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(Color(red: 0.85, green: 0.82, blue: 0.76), lineWidth: 0.8)
                    )
            }
            .padding(.top, 24)
            .frame(maxWidth: .infinity)

            // Top-Left Due Count Badge
            if dueCount > 0 {
                Text("\(dueCount)")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color(red: 0.85, green: 0.25, blue: 0.20), in: RoundedRectangle(cornerRadius: 2))
                    .padding(5)
            }

            // Top-Right Total Count Badge
            HStack {
                Spacer()
                Text("\(totalCount)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(MarginNoteTheme.badgeGray.opacity(0.85), in: RoundedRectangle(cornerRadius: 2))
                    .padding(5)
            }
        }

    }
}

#if os(macOS)
private struct CoverHover: ViewModifier {
    let radius: CGFloat
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(Color.accentColor.opacity(hovering ? 0.45 : 0), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(hovering ? 0.13 : 0), radius: 6, y: 4)
            .motionAnimation(MotionTokens.micro, value: hovering)
            .onHover { hovering = $0 }
            .onDisappear { hovering = false }
    }
}
#endif

extension View {
    func shelfSelection(enabled: Bool, selected: Bool, cornerRadius: CGFloat) -> some View {
        self
        #if os(macOS)
        .modifier(CoverHover(radius: cornerRadius))
        #endif
        .overlay(alignment: .bottomTrailing) {
            if enabled {
                ZStack {
                    Circle()
                        .fill(selected ? Color.accentColor : Color.white.opacity(0.85))
                        .frame(width: 22, height: 22)
                        .shadow(color: .black.opacity(0.25), radius: 2)
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                    } else {
                        Circle()
                            .stroke(Color.gray.opacity(0.6), lineWidth: 1.5)
                            .frame(width: 20, height: 20)
                    }
                }
                .padding(6)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius)
                .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 2.5)
                .allowsHitTesting(false)
        }
    }
}

/// Unified toolbar pill used across all five main pages (`Document`, `Study`, `Notes`, `Review`, `Reference`)
/// so primary actions (`Import`, `+ New`) and secondary actions share identical visual chrome and proportions.
public struct ShelfToolbarPill: View {
    public enum Kind {
        case primary
        case secondary
        case active
    }

    public let title: String
    public let icon: String?
    public var trailingIcon: String?
    public var kind: Kind
    public var iconOnly: Bool
    public var compact: Bool

    public init(
        title: String,
        icon: String? = nil,
        trailingIcon: String? = nil,
        kind: Kind = .secondary,
        iconOnly: Bool = false,
        compact: Bool = false
    ) {
        self.title = title
        self.icon = icon
        self.trailingIcon = trailingIcon
        self.kind = kind
        self.iconOnly = iconOnly
        self.compact = compact
    }

    private var fill: Color {
        switch kind {
        case .primary: return Color.accentColor.opacity(0.12)
        case .secondary: return Color.secondary.opacity(0.10)
        case .active: return Color.accentColor.opacity(0.16)
        }
    }

    private var foreground: Color {
        switch kind {
        case .primary, .active: return Color.accentColor
        case .secondary: return Color.primary
        }
    }

    public var body: some View {
        HStack(spacing: 5) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: compact ? 11.5 : 12.5, weight: kind == .primary ? .semibold : .medium))
            }
            if !iconOnly {
                Text(title)
                    .font(.system(size: compact ? 12 : 13, weight: kind == .active ? .semibold : .medium))
                    .lineLimit(1)
            }
            if let trailingIcon, !iconOnly {
                Image(systemName: trailingIcon)
                    .font(.system(size: 8, weight: .semibold))
            }
        }
        .fixedSize()
        .padding(.horizontal, compact ? 8 : 10)
        .padding(.vertical, compact ? 4 : 5)
        .background(fill, in: RoundedRectangle(cornerRadius: 6))
        .foregroundStyle(foreground)
        .hoverHint(iconOnly ? title : "")
    }
}

/// Unified inline search bar shared across all five main pages (`Document`, `Study`, `Notes`, `Review`, `Reference`)
/// on macOS and iOS: neutral grey fill, subtle accent focus border, clear-text button, always-visible `×` close button,
/// auto-focus on appear, and Escape dismissal.
public struct ShelfSearchBar<Trailing: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var text: String
    let placeholder: String
    let accessibilityLabel: String
    let focus: FocusState<Bool>.Binding
    let onSubmit: () -> Void
    let onClose: () -> Void
    @ViewBuilder let trailing: () -> Trailing

    public init(
        text: Binding<String>,
        placeholder: String,
        accessibilityLabel: String? = nil,
        focus: FocusState<Bool>.Binding,
        onSubmit: @escaping () -> Void = {},
        onClose: @escaping () -> Void,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        _text = text
        self.placeholder = placeholder
        self.accessibilityLabel = accessibilityLabel ?? placeholder
        self.focus = focus
        self.onSubmit = onSubmit
        self.onClose = onClose
        self.trailing = trailing
    }

    private func close() {
        text = ""
        focus.wrappedValue = false
        MotionTokens.withMotion(
            MotionTokens.micro,
            reduceMotion: reduceMotion,
            fallback: MotionTokens.reduceMotionCrossfade
        ) {
            onClose()
        }
    }

    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused(focus)
                .accessibilityLabel(accessibilityLabel)
                #if os(iOS)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                #endif
                .onSubmit {
                    focus.wrappedValue = false
                    onSubmit()
                }

            trailing()

            if !text.isEmpty {
                Button {
                    text = ""
                    focus.wrappedValue = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        #if os(iOS)
                        .frame(width: 36, height: 40)
                        #else
                        .frame(width: 22, height: 22)
                        #endif
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
                .appTooltip("Clear Search")
            }

            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    #if os(iOS)
                    .frame(width: 36, height: 40)
                    #else
                    .frame(width: 24, height: 24)
                    #endif
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Search")
            .appTooltip("Close Search", shortcut: "Esc")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        #if os(iOS)
        .frame(minHeight: 40)
        #else
        .padding(.vertical, 5)
        #endif
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(focus.wrappedValue ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1.5)
                .allowsHitTesting(false)
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                focus.wrappedValue = true
            }
        }
        #if os(macOS)
        .onExitCommand(perform: close)
        #else
        .onKeyPress(.escape) { close(); return .handled }
        #endif
    }
}

public extension ShelfSearchBar where Trailing == EmptyView {
    init(
        text: Binding<String>,
        placeholder: String,
        accessibilityLabel: String? = nil,
        focus: FocusState<Bool>.Binding,
        onSubmit: @escaping () -> Void = {},
        onClose: @escaping () -> Void
    ) {
        self.init(text: text, placeholder: placeholder, accessibilityLabel: accessibilityLabel,
                  focus: focus, onSubmit: onSubmit, onClose: onClose) {
            EmptyView()
        }
    }
}

/// Shared shelf artwork. Mobile adds hit area outside the visible background.
struct ShelfHeaderLabel: View {
    enum Action: Equatable {
        case importDocument, newFolder(nested: Bool), manageLibraries
        case selection(active: Bool), selectAll(selected: Bool)

        var title: String {
            switch self {
            case .importDocument: return "Import"
            case .newFolder(let nested): return nested ? "New Subfolder" : "New Folder"
            case .manageLibraries: return "Manage Libraries…"
            case .selection(let active): return active ? "Done" : "Select"
            case .selectAll(let selected): return selected ? "Deselect All" : "Select All"
            }
        }

        var icon: String {
            switch self {
            case .importDocument: return "square.and.arrow.down"
            case .newFolder: return "folder.badge.plus"
            case .manageLibraries: return "books.vertical"
            case .selection(let active): return active ? "checkmark.circle.fill" : "checkmark.circle"
            case .selectAll(let selected): return selected ? "checkmark.square.fill" : "square"
            }
        }
    }

    let action: Action
    var iconOnly = false

    var body: some View {
        let kind: ShelfToolbarPill.Kind
        switch action {
        case .importDocument: kind = .primary
        case .selection(active: true): kind = .active
        default: kind = .secondary
        }
        return ShelfToolbarPill(title: action.title, icon: action.icon, kind: kind, iconOnly: iconOnly)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(action.title)
    }
}

public enum ShelfLayout {
    static let coverWidth: CGFloat = 148
    static let coverHeight: CGFloat = 180
    static let footerExtraHeight: CGFloat = 44 - (6 + 16)
    static let padding: CGFloat = 28
    static let rowSpacing: CGFloat = 28
    static let columns = [GridItem(.adaptive(minimum: coverWidth, maximum: 170), spacing: 24)]
    #if os(iOS)
    public static let toolbarHeight: CGFloat = 54
    #else
    public static let toolbarHeight: CGFloat = MarginNoteTheme.topToolbarHeight
    #endif
}

/// Permanently mounted host for transient overlays.
/// Insertion is un-animated so `InWindowPopoverContainer` owns its entrance,
/// while dismissal drops interaction immediately and fades out with `popoverExit`.
public struct TransientOverlay<Content: View>: View {
    public let presented: Bool
    private let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(presented: Bool, @ViewBuilder content: @escaping () -> Content) {
        self.presented = presented
        self.content = content
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            if presented {
                content()
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(presented)
        .accessibilityHidden(!presented)
        .animation(
            presented ? nil : MotionTokens.animation(
                MotionTokens.popoverExit,
                reduceMotion: reduceMotion,
                fallback: MotionTokens.reduceMotionCrossfade
            ),
            value: presented
        )
    }
}

extension View {
    func shelfPopup<Request, Content: View>(_ menu: Binding<Request?>, identifier: String,
                                            @ViewBuilder content: @escaping (Request) -> Content) -> some View {
        overlayPreferenceValue(ShelfMenuAnchor.self) { anchor in
            TransientOverlay(presented: menu.wrappedValue != nil) {
                if let request = menu.wrappedValue {
                    GeometryReader { proxy in
                        let size = proxy.size
                        let fallback = CGRect(x: (size.width - 44) / 2, y: 0, width: 44, height: 44)
                        InWindowPopoverContainer(anchorFrame: anchor.map { proxy[$0] } ?? fallback,
                                                 containerWidth: size.width, containerHeight: size.height,
                                                 popoverWidth: 170, shelfStyle: true,
                                                 onDismiss: { menu.wrappedValue = nil }) {
                            #if os(iOS)
                            MenuScroll(availableHeight: max(0, size.height - 32), identifier: identifier) {
                                content(request)
                            }
                            #else
                            content(request)
                            #endif
                        }
                    }
                }
            }
        }
    }
}

/// Pure SwiftUI segmented sort picker (`Recent | Name`) with deterministic layout bounds
/// matching the Notes mode picker chrome, avoiding UIKit `UISegmentedControl` overflow inside `ViewThatFits`.
struct ShelfSortPicker: View {
    let label: String
    @Binding var recent: Bool
    var width: CGFloat = 130

    var body: some View {
        HStack(spacing: 2) {
            segment("Recent", selected: recent) { recent = true }
            segment("Name", selected: !recent) { recent = false }
        }
        .padding(.horizontal, 2)
        .frame(width: width)
        .background {
            RoundedRectangle(cornerRadius: 7)
                .fill(Color.secondary.opacity(0.10))
                #if os(iOS)
                .frame(height: 30)
                #else
                .frame(height: 28)
                #endif
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        .motionAnimation(MotionTokens.micro, value: recent)
    }

    private func segment(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                .lineLimit(1)
                .foregroundStyle(selected ? Color.primary : Color.secondary)
                .frame(maxWidth: .infinity)
                #if os(iOS)
                .frame(height: 26)
                #else
                .frame(height: 24)
                #endif
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 5.5)
                            .fill(MarginNoteTheme.raised)
                            .shadow(color: .black.opacity(0.08), radius: 1.5, y: 0.5)
                    }
                }
                #if os(iOS)
                .frame(minHeight: 44)
                #else
                .frame(height: 28)
                #endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Shared right-side toolbar cluster used across `Document`, `Study`, and `Review`
/// so sort picker, Select/Done, optional Select All, and Grid/List view toggle are
/// pixel-identical across all three shelves on macOS and iOS.
struct ShelfTrailingControls<Leading: View, Trailing: View>: View {
    let sortLabel: String
    let kind: String
    @Binding var recent: Bool
    @Binding var list: Bool
    let selecting: Bool
    var iconOnly: Bool = false
    var inlineSort: Bool = true
    let onToggleSelecting: () -> Void
    var allSelected: Bool = false
    var canSelectAll: Bool = true
    var onToggleSelectAll: (() -> Void)? = nil
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing

    init(
        sortLabel: String,
        kind: String,
        recent: Binding<Bool>,
        list: Binding<Bool>,
        selecting: Bool,
        iconOnly: Bool = false,
        inlineSort: Bool = true,
        onToggleSelecting: @escaping () -> Void,
        allSelected: Bool = false,
        canSelectAll: Bool = true,
        onToggleSelectAll: (() -> Void)? = nil,
        @ViewBuilder leading: @escaping () -> Leading = { EmptyView() },
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) {
        self.sortLabel = sortLabel
        self.kind = kind
        _recent = recent
        _list = list
        self.selecting = selecting
        self.iconOnly = iconOnly
        self.inlineSort = inlineSort
        self.onToggleSelecting = onToggleSelecting
        self.allSelected = allSelected
        self.canSelectAll = canSelectAll
        self.onToggleSelectAll = onToggleSelectAll
        self.leading = leading
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 8) {
            if inlineSort {
                leading()
                ShelfSortPicker(label: sortLabel, recent: $recent, width: 130)
            }
            Button(action: onToggleSelecting) {
                ShelfHeaderLabel(action: .selection(active: selecting), iconOnly: iconOnly)
                    #if os(iOS)
                    .frame(minWidth: 44, minHeight: 44)
                    #endif
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(selecting ? "Done" : "Select")
            if selecting, let onToggleSelectAll {
                Button(action: onToggleSelectAll) {
                    ShelfHeaderLabel(action: .selectAll(selected: allSelected), iconOnly: iconOnly)
                        #if os(iOS)
                        .frame(minWidth: 44, minHeight: 44)
                        #endif
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(allSelected ? "Deselect All" : "Select All")
                .disabled(!canSelectAll)
            }
            Button { list.toggle() } label: {
                Image(systemName: list ? "square.grid.2x2" : "list.bullet")
                    .font(.system(size: 14))
                    #if os(iOS)
                    .frame(width: 36, height: 44)
                    #else
                    .frame(width: 28, height: 28)
                    #endif
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .appTooltip(list ? "Show \(kind) grid" : "Show \(kind) list")
            trailing()
        }
        .fixedSize()
    }
}

struct ShelfBrowser<Item: Identifiable, Tile: View, Empty: View, Batch: View, Tools: View>: View {
    let results: [Item]
    let kind: String
    let newLabel: String
    let filterLabel: String
    let sortLabel: String
    let searchPrompt: String
    let searchLabel: String
    let filter: String
    let filtering: Bool
    @Binding var query: String
    @Binding var searching: Bool
    @Binding var recent: Bool
    @Binding var list: Bool
    @Binding var selecting: Bool
    @Binding var selected: Set<UUID>
    @FocusState.Binding var typing: Bool
    var reviewByTag: (() -> Void)? = nil
    let create: () -> Void
    let showFilter: () -> Void
    @ViewBuilder let tile: (Item) -> Tile
    @ViewBuilder let empty: () -> Empty
    @ViewBuilder let batch: () -> Batch
    @ViewBuilder let tools: () -> Tools
    @State private var availableWidth: CGFloat = 900
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func header(inlineSort: Bool) -> some View {
        HStack(spacing: 8) {
            Button(action: create) {
                ShelfToolbarPill(title: "New", icon: "plus", kind: .primary)
                    #if os(iOS)
                    .frame(minWidth: 44, minHeight: 44)
                    #endif
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(newLabel)
            tools()
            Spacer(minLength: 4)
            Button {
                typing = false
                showFilter()
            } label: {
                ViewThatFits(in: .horizontal) {
                    ShelfToolbarPill(title: filter, trailingIcon: "chevron.down", kind: .secondary)
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .foregroundStyle(.primary)
                        .hoverHint(filterLabel)
                }
                #if os(iOS)
                .frame(minWidth: 44, minHeight: 44)
                #endif
                .contentShape(Rectangle())
            }
            .accessibilityLabel(filterLabel).accessibilityValue(filter)
            .anchorPreference(key: ShelfMenuAnchor.self, value: .bounds) { filtering ? $0 : nil }
            Spacer(minLength: 4)
            ShelfTrailingControls(
                sortLabel: sortLabel,
                kind: kind,
                recent: $recent,
                list: $list,
                selecting: selecting,
                inlineSort: inlineSort,
                onToggleSelecting: {
                    if selecting { selecting = false; selected.removeAll() } else { selecting = true }
                },
                leading: {
                    if let reviewByTag {
                        Button {
                            typing = false
                            reviewByTag()
                        } label: {
                            ShelfToolbarPill(title: "Review by Tag", icon: "tag", kind: .primary)
                                #if os(iOS)
                                .frame(minWidth: 44, minHeight: 44)
                                #endif
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Review by Tag")
                    }
                }
            )
        }
        .buttonStyle(.plain)
        .font(.system(size: 13))
        .frame(minHeight: ShelfLayout.toolbarHeight)
    }

    private var search: some View {
        ShelfSearchBar(
            text: $query,
            placeholder: searchPrompt,
            accessibilityLabel: searchLabel,
            focus: $typing,
            onClose: { searching = false }
        )
    }

    private func content(_ results: [Item], width: CGFloat) -> some View {
        ScrollView {
            if results.isEmpty {
                empty()
            } else if list {
                LazyVStack(spacing: 0) {
                    ForEach(results) { tile($0) }
                }.padding(.horizontal, 24)
            } else {
                #if os(iOS)
                let extra = ShelfLayout.footerExtraHeight
                #else
                let extra: CGFloat = 0
                #endif
                LazyVGrid(columns: ShelfLayout.columns, spacing: ShelfLayout.rowSpacing - extra) {
                    ForEach(results) { tile($0) }
                }
                .padding(.horizontal, min(ShelfLayout.padding, max(8, (width - 320) / 2)))
                .padding(.top, ShelfLayout.padding).padding(.bottom, ShelfLayout.padding - extra)
            }
        }.scrollDismissesKeyboard(.interactively)
        #if os(iOS)
        .modifier(PullToSync())
        #endif
    }

    var body: some View {
        let width = availableWidth
        let inlineSort = width >= (reviewByTag == nil ? 640 : 780)
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                header(inlineSort: inlineSort)
                    .padding(.horizontal, min(24, max(8, (width - 344) / 2)))
                ZStack {
                    if searching {
                        search
                            .padding(.horizontal, inlineSort ? 24 : 16)
                            .padding(.bottom, inlineSort ? 8 : 0)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                    }
                }
                .allowsHitTesting(searching)
                if !inlineSort {
                    ZStack {
                        ShelfSortPicker(label: sortLabel, recent: $recent, width: 170)
                        if let reviewByTag {
                            HStack {
                                Spacer()
                                Button {
                                    typing = false
                                    reviewByTag()
                                } label: {
                                    ViewThatFits(in: .horizontal) {
                                        Label("Review by Tag", systemImage: "tag").fixedSize()
                                        Label("Tags", systemImage: "tag").fixedSize()
                                        Image(systemName: "tag").hoverHint("Review by Tag")
                                    }
                                    .font(.system(size: 13, weight: .medium))
                                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).foregroundStyle(Color.accentColor)
                                .accessibilityLabel("Review by Tag")
                                .frame(maxWidth: max(44, (width - 190) / 2 - 16), alignment: .trailing)
                                .padding(.trailing, 8)
                            }
                        }
                    }
                    .padding(.top, searching ? 8 : 0).padding(.bottom, reviewByTag == nil ? 10 : 6)
                }
            }
            .background(MarginNoteTheme.headerBarBackground)
            Divider()
            content(results, width: width)
            if selecting { batch() }
        }
        .motionAnimation(MotionTokens.micro, value: searching, reduceMotionFallback: MotionTokens.reduceMotionCrossfade)
        .onChange(of: searching) { _, active in
            if !active {
                query = ""
                typing = false
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
        .background(MarginNoteTheme.shelfBackground)
    }
}

struct ShelfSelectionBar: View {
    let shown: Set<UUID>
    @Binding var selected: Set<UUID>
    let label: String
    let remove: () -> Void

    var body: some View {
        let all = !shown.isEmpty && shown.isSubset(of: selected)
        return HStack {
            Button {
                if all { selected.subtract(shown) } else { selected.formUnion(shown) }
            } label: {
                Text(all ? "Deselect All" : "Select All").frame(minHeight: 44).contentShape(Rectangle())
            }.disabled(shown.isEmpty)
            Divider().frame(height: 18)
            Text("\(selected.count) Selected").fontWeight(.semibold)
            Divider().frame(height: 18)
            Button(role: .destructive, action: remove) {
                Image(systemName: "trash").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .foregroundStyle(selected.isEmpty ? Color.secondary : Color.red)
            .appTooltip(label).disabled(selected.isEmpty)
        }.font(.system(size: 13)).buttonStyle(.plain).padding(.leading, 12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.15), radius: 8, y: 3).padding(.bottom, 6)
    }
}

// MARK: - Add To Study Notebook Sheet

public struct AddToStudyNotebookSheet: View {
    public var topics: [Topic]
    public var selectedDocuments: [Document]
    public var onConfirm: (UUID?, String?) -> Void
    public var onCancel: () -> Void

    @State private var mode: Int = 0 // 0: Existing, 1: New
    @State private var selectedTopicID: UUID? = nil
    @State private var newTopicTitle: String = ""
    @State private var searchText: String = ""

    public init(
        topics: [Topic],
        selectedDocuments: [Document],
        onConfirm: @escaping (UUID?, String?) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.topics = topics
        self.selectedDocuments = selectedDocuments
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        let defaultTitle = selectedDocuments.count == 1 ? selectedDocuments[0].title : "Study Notebook"
        _newTopicTitle = State(initialValue: defaultTitle)
        _selectedTopicID = State(initialValue: topics.first?.id)
        _mode = State(initialValue: topics.isEmpty ? 1 : 0)
    }

    private var filteredTopics: [Topic] {
        let topics = topics.filter { !$0.isBackup }
        if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return topics
        }
        return topics.filter { $0.title.localizedCaseInsensitiveContains(searchText) }
    }

    public var body: some View {
        #if os(iOS)
        ScrollView {
            contents.frame(maxWidth: 380)
                .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(400), .large])
        #else
        contents.frame(width: 380, height: 340)
        #endif
    }

    private var contents: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Add to Study Notebook")
                        .font(.headline)
                    Text("\(selectedDocuments.count) document\(selectedDocuments.count == 1 ? "" : "s") selected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Divider()

            // Mode Picker
            Picker("", selection: $mode) {
                Text("Existing Notebook").tag(0)
                Text("New Notebook").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .disabled(topics.isEmpty)

            if mode == 0 && !topics.isEmpty {
                // Existing notebook selection
                VStack(spacing: 8) {
                    if topics.count > 5 {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            TextField("Search notebooks…", text: $searchText)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                        }
                        .padding(6)
                        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                        .padding(.horizontal, 20)
                    }

                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(filteredTopics, id: \.id) { topic in
                                let isSelected = (selectedTopicID == topic.id)
                                Button {
                                    selectedTopicID = topic.id
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "book.closed.fill")
                                            .font(.system(size: 14))
                                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(topic.title)
                                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)

                                            Text("\(topic.bookMD5List.count) document\(topic.bookMD5List.count == 1 ? "" : "s")")
                                                .font(.system(size: 10))
                                                .foregroundStyle(.secondary)
                                        }

                                        Spacer()

                                        if isSelected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.system(size: 15))
                                                .foregroundStyle(Color.accentColor)
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6)
                                            .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(isSelected ? .isSelected : [])
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                    .frame(height: 170)
                }
            } else {
                // New notebook creation
                VStack(alignment: .leading, spacing: 10) {
                    Text("Notebook Name")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)

                    TextField("Enter notebook name", text: $newTopicTitle)
                        .textFieldStyle(.roundedBorder)

                    Text("Selected documents will be opened in tabs within this new study notebook.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .frame(height: 170)
            }

            Divider()

            // Footer
            HStack {
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)

                Spacer()

                Button("Open in Study") {
                    if mode == 0 {
                        onConfirm(selectedTopicID, nil)
                    } else {
                        onConfirm(nil, newTopicTitle)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(mode == 1 && newTopicTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .disabled(mode == 0 && !filteredTopics.contains { $0.id == selectedTopicID })
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            #if os(iOS)
            .controlSize(.large)
            #endif
        }
    }
}
