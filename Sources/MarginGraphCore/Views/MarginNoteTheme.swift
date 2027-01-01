import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

public struct MarginNoteTheme {
    // Dynamic platform colors also resolve in AppKit and UIKit bridges.
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        @Sendable func rgb(_ value: UInt32) -> (CGFloat, CGFloat, CGFloat) {
            (CGFloat(value >> 16) / 255, CGFloat((value >> 8) & 255) / 255, CGFloat(value & 255) / 255)
        }
        #if os(macOS)
        return Color(nsColor: NSColor(name: nil) { appearance in
            let (r,g,b) = rgb(appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light)
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        })
        #else
        return Color(uiColor: UIColor { traits in
            let (r,g,b) = rgb(traits.userInterfaceStyle == .dark ? dark : light)
            return UIColor(red: r, green: g, blue: b, alpha: 1)
        })
        #endif
    }

    public static let raised = adaptive(0xFFFFFF, 0x373533)
    public static let control = adaptive(0xF3F3F3, 0x302F2D)
    public static let quote = adaptive(0xF5EFE0, 0x393329)
    public static let warning = adaptive(0x914518, 0xF3B570)
    public static let destructive = adaptive(0xAC302A, 0xFF9489)
    public static let subtleInk = adaptive(0x595753, 0xC0BCB5)
    public static let tooltip = adaptive(0x373635, 0x504C48)

    public static var testAppearance: ColorScheme? {
        #if DEBUG
        #if os(macOS)
        guard Bundle.main.bundleIdentifier == "local.margingraph.ui-test" else { return nil }
        #else
        guard CommandLine.arguments.contains("-isolatedStudyTest") else { return nil }
        #endif
        switch UserDefaults.standard.string(forKey: "TestAppearance") {
        case "dark": return .dark
        case "light": return .light
        default: break
        }
        #endif
        return nil
    }

    // Navigation Sidebar
    public static let sidebarBackground = Color(red: 0.17, green: 0.18, blue: 0.20) // #2B2D32
    public static let sidebarActiveIndicator = Color(red: 0.23, green: 0.51, blue: 0.96) // #3B82F6
    public static let sidebarActiveBackground = Color(red: 0.22, green: 0.23, blue: 0.26)
    public static let sidebarTextInactive = Color(white: 0.65)
    public static let sidebarTextActive = Color.white
    public static let sidebarWidth: CGFloat = 72.0

    // Shelf & Canvas
    public static let shelfBackground = adaptive(0xFAF6EE, 0x222120)
    public static let canvasBackground = adaptive(0xEDE8DC, 0x1F1F1D)
    public static let headerBarBackground = adaptive(0xFAF6EE, 0x282725)
    public static let documentTabBarBackground = adaptive(0xEFEAE0, 0x262421)
    public static let separatorColor = adaptive(0xE0D9C9, 0x504C45)
    public static let documentPaperHex: UInt32 = 0xF8F2E2
    public static let documentPaper = adaptive(0xF8F2E2, 0x2E2C29)
    public static let documentPaperSurface = Color(.sRGB, red: 248/255, green: 242/255, blue: 226/255, opacity: 1)
    #if os(macOS)
    public static let documentPaperNSColor = NSColor(srgbRed: 248/255, green: 242/255, blue: 226/255, alpha: 1)
    #else
    public static let documentPaperUIColor = UIColor(red: 248/255, green: 242/255, blue: 226/255, alpha: 1)
    #endif
    public static let topToolbarHeight: CGFloat = 44.0
    public static let documentTabHeight: CGFloat = 32
    public static let topToolbarButtonSpacing: CGFloat = 6

    /// The notebook's visible symbols and control frames on macOS.
    /// Touch layouts can include the gaps in adjacent hit targets.
    public enum Toolbar {
        public static let selection = adaptive(0x2673D9, 0x80B9FF)
        public static let iconSize: CGFloat = 13
        public static let toolWidth: CGFloat = 30
        public static let studyInset: CGFloat = 8
        public static let documentInset: CGFloat = 14
        public static let groupSpacing: CGFloat = 12
        public static let utilitySpacing: CGFloat = 10
        public static let utilityWidth: CGFloat = 32
        public static let pageNumberWidth: CGFloat = 28
        public static let bookmarkWidth: CGFloat = 26
        public static let bookmarkSpacing: CGFloat = 2
        public static let disclosureWidth: CGFloat = 18
        public static let bibliographyIcon = "books.vertical"

        public static func studySpacing(available: CGFloat) -> CGFloat {
            min(topToolbarButtonSpacing, max(0, (available - 9 * toolWidth) / 8))
        }
    }

    enum Notes {
        static let ink = adaptive(0x1F1E1B, 0xF4EFE6)
        static let paper = adaptive(0xFCF9F2, 0x272624)
        static let teal = adaptive(0x1D63C6, 0x7AB8FF)
        static let muted = adaptive(0x655F54, 0xC2B9A9)
    }

    // Card Colors (Pastels strictly aligned with MarginNote 3)
    public static let cardDefault = adaptive(0xF5EFDC, 0x37332E)
    public static let cardBodyBackground = adaptive(0xF5EFDC, 0x37332E)
    public static let cardBorder = adaptive(0xD6CFBD, 0x686052)
    public static let cursorBlue = Color(red: 18/255.0, green: 101/255.0, blue: 221/255.0) // #1265dd
    public static let cursorBlueHex = "#1265dd"
    private static let draft = (red: CGFloat(209)/255, green: CGFloat(220)/255,
                                blue: CGFloat(235)/255, alpha: CGFloat(0.85))
    #if canImport(AppKit)
    static let pdfDraftColor = NSColor(srgbRed: draft.red, green: draft.green, blue: draft.blue, alpha: draft.alpha)
    public static let nsCursorColor = NSColor(srgbRed: 18/255.0, green: 101/255.0, blue: 221/255.0, alpha: 1.0)
    #else
    // PDF highlight annotations multiply against the page. Remove the
    // white component for the source-over touch overlay so it matches
    // the same paper color without washing out the letters underneath.
    static func pdfMultiplyOverlayColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) -> Color {
        let white = min(red, green, blue)
        let ink = 1 - white
        guard ink > 0.0001 else { return .clear }
        return Color(.sRGB, red: (red - white) / ink, green: (green - white) / ink,
                     blue: (blue - white) / ink, opacity: alpha * ink)
    }

    static func pdfHighlightOverlayUIColor(for base: UIColor, alpha: CGFloat = 0.65) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        let light = base.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        guard light.getRed(&r, green: &g, blue: &b, alpha: &a) else {
            return base.withAlphaComponent(alpha)
        }
        return UIColor(pdfMultiplyOverlayColor(red: r, green: g, blue: b, alpha: alpha * a))
    }

    static let pdfDraftColor: Color = pdfMultiplyOverlayColor(
        red: draft.red, green: draft.green, blue: draft.blue, alpha: draft.alpha
    )
    #endif
    public static let cardEditingBoxBackground = adaptive(0xEFEFEF, 0x383633)

    public static let cardPastels: [(background: Color, border: Color, accent: Color)] = [
        // MarginNote color indices 0...15:
        // 0: Yellow #f3eca0
        (Color(red: 245/255.0, green: 239/255.0, blue: 220/255.0), Color(red: 226/255.0, green: 217/255.0, blue: 130/255.0), Color(red: 243/255.0, green: 236/255.0, blue: 160/255.0)),
        // 1: Green #c3ebac
        (Color(red: 245/255.0, green: 239/255.0, blue: 220/255.0), Color(red: 169/255.0, green: 214/255.0, blue: 144/255.0), Color(red: 195/255.0, green: 235/255.0, blue: 172/255.0)),
        // 2: Blue #bfdbfe
        (Color(red: 245/255.0, green: 239/255.0, blue: 220/255.0), Color(red: 147/255.0, green: 197/255.0, blue: 253/255.0), Color(red: 191/255.0, green: 219/255.0, blue: 254/255.0)),
        // 3: Coral / Light Red #f2bab7
        (Color(red: 245/255.0, green: 239/255.0, blue: 220/255.0), Color(red: 230/255.0, green: 165/255.0, blue: 160/255.0), Color(red: 242/255.0, green: 186/255.0, blue: 183/255.0)),
        // 4: Light Purple / Lavender #e0c3e8
        (Color(red: 245/255.0, green: 239/255.0, blue: 220/255.0), Color(red: 205/255.0, green: 175/255.0, blue: 215/255.0), Color(red: 224/255.0, green: 195/255.0, blue: 232/255.0)),
        // 5: Orange #f6d2a9
        (Color(red: 245/255.0, green: 239/255.0, blue: 220/255.0), Color(red: 235/255.0, green: 190/255.0, blue: 145/255.0), Color(red: 246/255.0, green: 210/255.0, blue: 169/255.0)),
        // 6: Slate Gray #d5d8dc
        (Color(red: 245/255.0, green: 239/255.0, blue: 220/255.0), Color(red: 185/255.0, green: 190/255.0, blue: 195/255.0), Color(red: 213/255.0, green: 216/255.0, blue: 220/255.0)),
        // 7: Teal #b5e4de
        (Color(red: 245/255.0, green: 239/255.0, blue: 220/255.0), Color(red: 155/255.0, green: 205/255.0, blue: 198/255.0), Color(red: 181/255.0, green: 228/255.0, blue: 222/255.0)),
        // 8: Pink #f5cbe0
        (Color(red: 245/255.0, green: 239/255.0, blue: 220/255.0), Color(red: 225/255.0, green: 175/255.0, blue: 200/255.0), Color(red: 245/255.0, green: 203/255.0, blue: 224/255.0)),
        // 9: Lime #dbee9e
        (Color(red: 245/255.0, green: 239/255.0, blue: 220/255.0), Color(red: 195/255.0, green: 218/255.0, blue: 135/255.0), Color(red: 219/255.0, green: 238/255.0, blue: 158/255.0)),
        // 10: Aqua #bde6f1
        (Color(red: 245/255.0, green: 239/255.0, blue: 220/255.0), Color(red: 160/255.0, green: 205/255.0, blue: 220/255.0), Color(red: 189/255.0, green: 230/255.0, blue: 241/255.0)),
        // 11: Indigo #c9c7f2
        (Color(red: 245/255.0, green: 239/255.0, blue: 220/255.0), Color(red: 175/255.0, green: 170/255.0, blue: 225/255.0), Color(red: 201/255.0, green: 199/255.0, blue: 242/255.0)),
        // 12: Peach #f7d2be
        (Color(red: 245/255.0, green: 239/255.0, blue: 220/255.0), Color(red: 230/255.0, green: 185/255.0, blue: 160/255.0), Color(red: 247/255.0, green: 210/255.0, blue: 190/255.0)),
        // 13: Mint #b6ecc7
        (Color(red: 245/255.0, green: 239/255.0, blue: 220/255.0), Color(red: 155/255.0, green: 215/255.0, blue: 175/255.0), Color(red: 182/255.0, green: 236/255.0, blue: 199/255.0)),
        // 14: Periwinkle #c5d2ea
        (Color(red: 245/255.0, green: 239/255.0, blue: 220/255.0), Color(red: 170/255.0, green: 185/255.0, blue: 215/255.0), Color(red: 197/255.0, green: 210/255.0, blue: 234/255.0)),
        // 15: Warm Ochre #ebd8b7
        (Color(red: 245/255.0, green: 239/255.0, blue: 220/255.0), Color(red: 215/255.0, green: 190/255.0, blue: 150/255.0), Color(red: 235/255.0, green: 216/255.0, blue: 183/255.0))
    ]

    public static let paletteRGBValues: [(r: Double, g: Double, b: Double)] = [
        // 0: Yellow #f3eca0
        (243/255.0, 236/255.0, 160/255.0),
        // 1: Green #c3ebac
        (195/255.0, 235/255.0, 172/255.0),
        // 2: Blue #bfdbfe
        (191/255.0, 219/255.0, 254/255.0),
        // 3: Coral / Light Red #f2bab7
        (242/255.0, 186/255.0, 183/255.0),
        // 4: Light Purple / Lavender #e0c3e8
        (224/255.0, 195/255.0, 232/255.0),
        // 5: Orange #f6d2a9
        (246/255.0, 210/255.0, 169/255.0),
        // 6: Slate Gray #d5d8dc
        (213/255.0, 216/255.0, 220/255.0),
        // 7: Teal #b5e4de
        (181/255.0, 228/255.0, 222/255.0),
        // 8: Pink #f5cbe0
        (245/255.0, 203/255.0, 224/255.0),
        // 9: Lime #dbee9e
        (219/255.0, 238/255.0, 158/255.0),
        // 10: Aqua #bde6f1
        (189/255.0, 230/255.0, 241/255.0),
        // 11: Indigo #c9c7f2
        (201/255.0, 199/255.0, 242/255.0),
        // 12: Peach #f7d2be
        (247/255.0, 210/255.0, 190/255.0),
        // 13: Mint #b6ecc7
        (182/255.0, 236/255.0, 199/255.0),
        // 14: Periwinkle #c5d2ea
        (197/255.0, 210/255.0, 234/255.0),
        // 15: Warm Ochre #ebd8b7
        (235/255.0, 216/255.0, 183/255.0)
    ]

    // Keep PDF highlight colors and exported artwork independent of map appearance.
    private static let mapHeaders = paletteRGBValues.map { rgb in
        func packed(_ factor: Double) -> UInt32 {
            UInt32(rgb.r * factor) << 16 | UInt32(rgb.g * factor) << 8 | UInt32(rgb.b * factor)
        }
        return adaptive(packed(255), packed(82))
    }

    private static let mapBorders = cardPastels.map { palette in
        #if os(macOS)
        let light = NSColor(palette.border)
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? light.withAlphaComponent(0.42) : light
        })
        #else
        let light = UIColor(palette.border)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? light.withAlphaComponent(0.42) : light })
        #endif
    }

    public static func mapHeader(_ index: Int) -> Color {
        mapHeaders[((index % mapHeaders.count) + mapHeaders.count) % mapHeaders.count]
    }

    public static func cardColors(for colorIndex: Int) -> (background: Color, border: Color, accent: Color) {
        let idx = ((colorIndex % cardPastels.count) + cardPastels.count) % cardPastels.count
        let palette = cardPastels[idx]
        return (cardBodyBackground, mapBorders[idx], palette.accent)
    }

    // Badges
    public static let badgePDFRed = Color(red: 0.85, green: 0.25, blue: 0.20)
    public static let badgeGray = adaptive(0x706B63, 0xBFB9AE)
}

public extension Notification.Name {
    static let notesFind = Notification.Name("marginGraphNotesFind")
    static let notesNew = Notification.Name("marginGraphNotesNew")
    static let marginGraphGoToPage = Notification.Name("marginGraphGoToPage")
    static let marginGraphZoomIn = Notification.Name("marginGraphZoomIn")
    static let marginGraphZoomOut = Notification.Name("marginGraphZoomOut")
    static let marginGraphZoomReset = Notification.Name("marginGraphZoomReset")
}

/// The desktop divider and its collapsed state use the same artwork on touch screens.
/// Each platform supplies its own hit regions and drag handling.
public enum NotebookDivider {
    private static let glyph = Color(white: 0.66)
    public static let heightFraction: CGFloat = 0.74
    public static let touchSize: CGFloat = 44
    public static let halfGap: CGFloat = 6
    public static let reach = touchSize + halfGap

    @MainActor public static func arrow(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 8.5, weight: .bold))
            .foregroundStyle(glyph)
            .frame(width: 14, height: 22)
    }

    @MainActor public static func surface<S: Shape>(_ shape: S) -> some View {
        shape.fill(MarginNoteTheme.documentPaper.opacity(0.82))
            .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
            .overlay(shape.stroke(Color.gray.opacity(0.22), lineWidth: 0.75))
    }

    public struct FloatingToolbarCutout: Equatable, Sendable {
        public let rect: CGRect
        public let cornerRadius: CGFloat
        public init(rect: CGRect, cornerRadius: CGFloat) {
            self.rect = rect
            self.cornerRadius = cornerRadius
        }
    }

    public struct FloatingToolbarCutoutShape: Shape {
        public let cutouts: [FloatingToolbarCutout]
        public init(cutouts: [FloatingToolbarCutout]) {
            self.cutouts = cutouts
        }
        public func path(in rect: CGRect) -> Path {
            var path = Path(rect)
            for cutout in cutouts where !cutout.rect.isNull && !cutout.rect.isEmpty {
                let hole = Path(
                    roundedRect: cutout.rect,
                    cornerSize: CGSize(width: cutout.cornerRadius, height: cutout.cornerRadius)
                )
                path = path.subtracting(hole)
            }
            return path
        }
    }

    public enum FloatingToolbarOverlay {
        public static let frameDidChange = Notification.Name("MarginGraph.floatingToolbarFrameDidChange")
        public static func post(source: String, frame: CGRect, cornerRadius: CGFloat = 10) {
            NotificationCenter.default.post(
                name: frameDidChange,
                object: nil,
                userInfo: ["source": source, "frame": frame, "radius": cornerRadius]
            )
        }
    }

    @MainActor public static func pill<Leading: View, Trailing: View>(
        @ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 1) {
            leading()
            Circle().fill(glyph)
                .frame(width: 3.5, height: 3.5)
                .padding(.horizontal, 1)
            trailing()
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(surface(Capsule()))
    }

    @MainActor public static func restore(leading: Bool) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: leading ? 0 : 14, bottomLeadingRadius: leading ? 0 : 14,
            bottomTrailingRadius: leading ? 14 : 0, topTrailingRadius: leading ? 14 : 0
        )
        return HStack(spacing: 0) {
            Spacer(minLength: leading ? 2 : 4)
            arrow(leading ? "chevron.right" : "chevron.left")
            Spacer(minLength: leading ? 4 : 2)
        }
        .frame(width: 26, height: 28)
        .background(surface(shape))
        .contentShape(shape)
    }
}

struct DocumentFormatStyle {
    let docType: String

    init(_ type: String) {
        docType = type.lowercased()
    }

    var symbol: String {
        switch docType {
        case "video": return "video.fill"
        case "audio": return "waveform"
        case "comic": return "photo.stack.fill"
        case "markdown": return "arrow.down.doc.fill"
        case "text", "rst": return "doc.plaintext.fill"
        case "rtf", "djvu": return "doc.richtext.fill"
        case "html": return "safari.fill"
        case "chm": return "questionmark.folder.fill"
        case "latex": return "function"
        case "org": return "checklist"
        case "asciidoc": return "text.alignleft"
        case "epub", "mobi", "azw3", "pdb", "fb2": return "book.closed.fill"
        default: return "doc.text.fill"
        }
    }

    private var formatColor: Color? {
        switch docType {
        case "video": return Color(red: 0.15, green: 0.45, blue: 0.85)
        case "audio": return Color(red: 0.12, green: 0.60, blue: 0.42)
        case "comic": return Color(red: 0.88, green: 0.28, blue: 0.55)
        case "mobi": return Color(red: 0.35, green: 0.55, blue: 0.85)
        case "azw3": return Color(red: 0.85, green: 0.48, blue: 0.12)
        case "pdb": return Color(red: 0.40, green: 0.55, blue: 0.30)
        case "docx": return Color(red: 0.16, green: 0.42, blue: 0.82)
        case "odt": return Color(red: 0.28, green: 0.35, blue: 0.78)
        case "chm": return Color(red: 0.10, green: 0.55, blue: 0.70)
        case "djvu": return Color(red: 0.65, green: 0.35, blue: 0.15)
        case "latex": return Color(red: 0.15, green: 0.55, blue: 0.45)
        case "asciidoc": return Color(red: 0.85, green: 0.35, blue: 0.25)
        case "org": return Color(red: 0.45, green: 0.35, blue: 0.65)
        case "rst": return Color(red: 0.25, green: 0.50, blue: 0.65)
        case "fb2": return Color(red: 0.75, green: 0.45, blue: 0.15)
        case "text": return Color(red: 0.45, green: 0.45, blue: 0.50)
        case "markdown": return Color(red: 0.20, green: 0.65, blue: 0.70)
        case "rtf": return Color(red: 0.50, green: 0.35, blue: 0.75)
        case "html": return Color(red: 0.20, green: 0.60, blue: 0.35)
        case "epub": return Color.orange
        default: return nil
        }
    }

    var iconColor: Color {
        formatColor ?? Color(red: 0.85, green: 0.35, blue: 0.25)
    }

    private var abbreviation: String {
        switch docType {
        case "text": return "TXT"
        case "markdown": return "MD"
        case "latex": return "TEX"
        case "asciidoc": return "ADOC"
        default: return docType.isEmpty ? "PDF" : docType.uppercased()
        }
    }

    var badge: some View {
        HStack(spacing: 3) {
            if docType == "video" || docType == "audio" {
                Image(systemName: symbol).font(.system(size: 7.5))
            }
            Text(abbreviation).font(.system(size: 8.5, weight: .bold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(formatColor ?? MarginNoteTheme.badgePDFRed, in: RoundedRectangle(cornerRadius: 2))
        .padding(5)
    }
}

struct DocumentTabLabel: View {
    let format: DocumentFormatStyle
    let title: String
    let active: Bool
    let count: Int
    var showsFormat = true
    var progress: ReadingProgress?

    func showing(_ progress: ReadingProgress?) -> Self {
        var label = self
        label.progress = progress
        return label
    }

    @ScaledMetric(relativeTo: .caption) private var titleSize: CGFloat = 11.5

    private var tabTitleMaxWidth: CGFloat {
        switch count {
        case 0...2:
            return 160
        case 3...4:
            return 125
        case 5...7:
            return 95
        case 8...10:
            return 75
        default:
            return 60
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            if showsFormat {
                Image(systemName: format.symbol)
                    .font(.system(size: 10))
                    .foregroundStyle(format.iconColor)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.system(size: titleSize, weight: active ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(active ? Color.primary : Color.secondary)
                if let progress {
                    ViewThatFits(in: .horizontal) {
                        Text(verbatim: progress.label).fixedSize()
                        Text(verbatim: progress.compact)
                    }
                    .lineLimit(1).font(.system(size: 9)).monospacedDigit()
                    .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: tabTitleMaxWidth, alignment: .leading)
        }
    }
}

struct MindMapGrid: View {
    let origin: CGPoint
    let scale: CGFloat
    var lineColor = MarginNoteTheme.separatorColor.opacity(0.4)

    var body: some View {
        Canvas { context, size in
            let spacing = max(16, 40 * scale)
            var path = Path()
            var x = origin.x.truncatingRemainder(dividingBy: spacing)
            while x < size.width {
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                x += spacing
            }
            var y = origin.y.truncatingRemainder(dividingBy: spacing)
            while y < size.height {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                y += spacing
            }
            context.stroke(path, with: .color(lineColor), lineWidth: 0.75)
        }
    }
}

extension View {
    func mapCardEmphasis(dragging: Bool, dimmed: Bool) -> some View {
        opacity(dragging ? 0.78 : (dimmed ? 0.28 : 1))
            .shadow(color: dragging ? .black.opacity(0.25) : .clear, radius: 10, y: 5)
            .motionAnimation(MotionTokens.micro, value: dragging)
            .motionAnimation(MotionTokens.micro, value: dimmed)
    }

    func mapCardSurface(border: Color, selected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        return background(MarginNoteTheme.cardBodyBackground)
            .clipShape(shape)
            .overlay {
                ZStack {
                    shape.strokeBorder(border, lineWidth: 1)
                        .opacity(selected ? 0 : 1)
                    shape.strokeBorder(MarginNoteTheme.cursorBlue, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .opacity(selected ? 1 : 0)
                }
                .allowsHitTesting(false)
            }
            .shadow(color: selected ? Color(red: 0.10, green: 0.40, blue: 0.85).opacity(0.20) : .black.opacity(0.14),
                    radius: selected ? 8 : 6, y: selected ? 4 : 3)
            .shadow(color: .black.opacity(0.06), radius: 1.5, y: 1)
            .motionAnimation(MotionTokens.micro, value: selected)
            .contentShape(shape)
    }
}

struct MapCardTags: View {
    let card: NoteCard

    var body: some View {
        let cardColors = MarginNoteTheme.cardColors(for: card.colorIndex)
        HStack(spacing: 4) {
            ForEach(card.tags.prefix(3), id: \.self) { tag in
                Text("#\(tag)")
                    .font(.system(size: 9)).lineLimit(1)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(cardColors.accent.opacity(0.35), in: RoundedRectangle(cornerRadius: 3))
                    .foregroundStyle(MarginNoteTheme.Notes.ink)
            }
        }
    }
}

struct MapVideoBadge: View {
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "video.fill")
                .font(.system(size: 9))
            Text(text)
                .font(.system(size: 9.5, weight: .medium))
        }
        .padding(.horizontal, 5.5)
        .padding(.vertical, 2.5)
        .background(Color.black.opacity(0.07), in: RoundedRectangle(cornerRadius: 3))
        .foregroundStyle(MarginNoteTheme.Notes.ink)
    }
}

extension NoteCard {
    func formatVideoTimestamp(_ seconds: Double) -> String {
        let totalSec = max(0, Int(seconds.rounded()))
        let h = totalSec / 3600
        let m = (totalSec % 3600) / 60
        let s = totalSec % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        } else {
            return String(format: "%02d:%02d", m, s)
        }
    }

    var mapVideoBadge: String? {
        guard let start = videoStartTime else {
            return mediaType == "video" ? "Video Note" : nil
        }
        if let end = videoEndTime, end > start {
            return "\(formatVideoTimestamp(start)) - \(formatVideoTimestamp(end))"
        }
        return formatVideoTimestamp(start)
    }
}

private enum InterfaceTheme: String, CaseIterable {
    case system, light, dark

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }
}

/// Device-local preferences apply to all library and reader windows.
public struct AppSettings: ViewModifier {
    @Binding private var presented: Bool
    @AppStorage("MarginGraph.InterfaceTheme") private var theme = InterfaceTheme.system
    @ObservedObject private var dictionaryManager = DictionaryManager.shared
    @ObservedObject private var pomodoro = PomodoroManager.shared
    @State private var showDictionaries = false

    public init(presented: Binding<Bool>) {
        self._presented = presented
    }

    public func body(content: Content) -> some View {
        content
            .disabled(presented)
            .accessibilityHidden(presented)
            .overlay {
                if presented {
                    ZStack {
                        Color.black.opacity(0.32).ignoresSafeArea()
                            .onTapGesture { presented = false }.accessibilityHidden(true)
                        VStack(spacing: 0) {
                            HStack {
                                Text("Settings").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                                Spacer()
                                Button("Done") { presented = false }
                                    .buttonStyle(.plain).foregroundStyle(Color.accentColor)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .keyboardShortcut(.cancelAction)
                            }
                            Divider()
                            ScrollView {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Appearance").font(.headline).padding(.vertical, 6)
                                    ForEach(InterfaceTheme.allCases, id: \.self) { choice in
                                        Button { theme = choice } label: {
                                            HStack(spacing: 12) {
                                                Image(systemName: choice.symbol).frame(width: 20)
                                                Text(choice.rawValue.capitalized)
                                                Spacer()
                                                if theme == choice {
                                                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                                }
                                            }
                                            .padding(.horizontal, 12).frame(minHeight: 44)
                                            .background(theme == choice ? Color.accentColor.opacity(0.12) : Color.clear,
                                                        in: RoundedRectangle(cornerRadius: 9))
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(choice.rawValue.capitalized)
                                        .accessibilityAddTraits(theme == choice ? .isSelected : [])
                                    }
                                    Divider().padding(.vertical, 8)
                                    Text("Pomodoro Timer").font(.headline).padding(.vertical, 6)
                                    Toggle(isOn: $pomodoro.isEnabled) {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text("Break Reminder")
                                            Text("Remind you to take a break while reading")
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.horizontal, 12).frame(minHeight: 44)
                                    .accessibilityIdentifier("settings.pomodoro.enabled")
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 12) {
                                            Image(systemName: "timer").frame(width: 20)
                                            Text("Duration")
                                            Spacer()
                                            Text("\(pomodoro.durationMinutes) min")
                                                .monospacedDigit()
                                                .foregroundStyle(.secondary)
                                                .accessibilityIdentifier("settings.pomodoro.durationValue")
                                            Stepper("Duration", value: $pomodoro.durationMinutes, in: PomodoroManager.durationRange)
                                                .labelsHidden()
                                                .accessibilityLabel("Pomodoro duration in minutes")
                                                .accessibilityValue("\(pomodoro.durationMinutes) minutes")
                                                .accessibilityIdentifier("settings.pomodoro.durationStepper")
                                        }
                                        .padding(.horizontal, 12).frame(minHeight: 44)
                                        HStack(spacing: 8) {
                                            ForEach(PomodoroManager.presetDurations, id: \.self) { minutes in
                                                let selected = pomodoro.durationMinutes == minutes
                                                #if os(iOS)
                                                let presetHeight: CGFloat = 44
                                                #else
                                                let presetHeight: CGFloat = 28
                                                #endif
                                                Button {
                                                    pomodoro.durationMinutes = minutes
                                                } label: {
                                                    Text("\(minutes)m")
                                                        .font(.caption.weight(selected ? .semibold : .regular))
                                                        .monospacedDigit()
                                                        .frame(maxWidth: .infinity, minHeight: presetHeight)
                                                        .background(
                                                            selected ? Color.accentColor.opacity(0.16) : MarginNoteTheme.control,
                                                            in: RoundedRectangle(cornerRadius: 8)
                                                        )
                                                        .foregroundStyle(selected ? Color.accentColor : .primary)
                                                        .overlay(
                                                            RoundedRectangle(cornerRadius: 8)
                                                                .stroke(selected ? Color.accentColor.opacity(0.45) : Color.clear, lineWidth: 1)
                                                        )
                                                        .contentShape(Rectangle())
                                                }
                                                .buttonStyle(.plain)
                                                .accessibilityLabel("\(minutes) minutes")
                                                .accessibilityAddTraits(selected ? .isSelected : [])
                                                .accessibilityIdentifier("settings.pomodoro.preset.\(minutes)")
                                            }
                                        }
                                        .padding(.horizontal, 12)
                                        if pomodoro.isEnabled {
                                            HStack(spacing: 6) {
                                                Image(systemName: pomodoro.isCountingDown ? "clock.fill" : "clock")
                                                    .font(.caption)
                                                    .foregroundStyle(pomodoro.isCountingDown ? Color.accentColor : .secondary)
                                                Text(pomodoro.statusDescription)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .monospacedDigit()
                                                Spacer()
                                                if pomodoro.elapsedSeconds > 0 || pomodoro.isSnoozed {
                                                    Button("Reset") {
                                                        pomodoro.reset()
                                                    }
                                                    .buttonStyle(.plain)
                                                    .font(.caption.weight(.medium))
                                                    .foregroundStyle(Color.accentColor)
                                                    .frame(minWidth: 44, minHeight: 28)
                                                }
                                            }
                                            .padding(.horizontal, 12)
                                            .padding(.top, 2)
                                        }
                                    }
                                    .opacity(pomodoro.isEnabled ? 1 : 0.55)
                                    .disabled(!pomodoro.isEnabled)
                                    Divider().padding(.vertical, 8)
                                    Text("Dictionaries").font(.headline).padding(.vertical, 6)
                                    Toggle("Apple Built-in Dictionary", isOn: $dictionaryManager.useAppleDictionary)
                                        .padding(.horizontal, 12).frame(minHeight: 40)
                                    Button { showDictionaries = true } label: {
                                        HStack(spacing: 12) {
                                            Image(systemName: "book.closed").frame(width: 20)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text("Manage Offline Dictionaries…")
                                                let count = dictionaryManager.installedPacks.count
                                                Text(count == 0 ? "Download ECDICT / CC-CEDICT or import files" : "\(count) offline pack\(count == 1 ? "" : "s") installed")
                                                    .font(.caption).foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                                        }
                                        .padding(.horizontal, 12).frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }.padding(.top, 8)
                            }.frame(maxHeight: 460)
                        }
                        .padding(.horizontal, 18).padding(.vertical, 12)
                        .frame(maxWidth: 380)
                        .background(MarginNoteTheme.raised, in: RoundedRectangle(cornerRadius: 16))
                        .shadow(color: .black.opacity(0.16), radius: 16, y: 5)
                        .padding(12)
                        .accessibilityElement(children: .contain)
                        .accessibilityAddTraits(.isModal)
                    }
                }
            }
            .onAppear {
                pomodoro.setSettingsPresented(presented)
            }
            .onChange(of: presented) { _, isPresented in
                pomodoro.setSettingsPresented(isPresented)
            }
            .sheet(isPresented: $showDictionaries) {
                DictionarySettingsView(manager: dictionaryManager, onDismiss: { showDictionaries = false })
            }
            .preferredColorScheme(MarginNoteTheme.testAppearance ?? theme.scheme)
    }
}

#if os(macOS)
import ObjectiveC.runtime

public extension NSScrollView {
    @objc private func mg_setScrollerStyle(_ style: NSScroller.Style) {
        mg_setScrollerStyle(.overlay)
    }

    @objc private func mg_tile() {
        if scrollerStyle != .overlay {
            mg_setScrollerStyle(.overlay)
        }
        mg_tile()
    }

    private static let installFloatingOverlayOnce: Void = {
        UserDefaults.standard.set("WhenScrolling", forKey: "AppleShowScrollBars")
        let cls: AnyClass = NSScrollView.self
        for (orig, repl) in [
            (#selector(setter: NSScrollView.scrollerStyle), #selector(NSScrollView.mg_setScrollerStyle(_:))),
            (#selector(NSScrollView.tile), #selector(NSScrollView.mg_tile))
        ] {
            guard let m1 = class_getInstanceMethod(cls, orig),
                  let m2 = class_getInstanceMethod(cls, repl) else { continue }
            if class_addMethod(cls, orig, method_getImplementation(m2), method_getTypeEncoding(m2)) {
                class_replaceMethod(cls, repl, method_getImplementation(m1), method_getTypeEncoding(m1))
            } else {
                method_exchangeImplementations(m1, m2)
            }
        }
    }()

    /// Forces every NSScrollView in the macOS app (SwiftUI ScrollView, List,
    /// TextEditor, PDFView, sheets, and popovers) to use floating overlay
    /// scrollers instead of reserving a permanent legacy scrollbar track.
    static func installFloatingOverlayScrollers() {
        _ = installFloatingOverlayOnce
    }
}
#endif
