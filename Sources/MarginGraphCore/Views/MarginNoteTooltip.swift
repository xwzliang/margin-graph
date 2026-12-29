import SwiftUI
#if os(macOS)
import AppKit

public struct TooltipContainerWidthEnvKey: EnvironmentKey {
    public static let defaultValue: CGFloat? = nil
}

public extension EnvironmentValues {
    var tooltipContainerWidth: CGFloat? {
        get { self[TooltipContainerWidthEnvKey.self] }
        set { self[TooltipContainerWidthEnvKey.self] = newValue }
    }
}

public struct TooltipContainerModifier: ViewModifier {
    @State private var containerWidth: CGFloat = 0

    static func labelFrame(for text: String, button: CGRect, size containerSize: CGSize) -> CGRect {
        let padding = max(0, min(8, containerSize.width / 2, containerSize.height / 2))
        let size = TooltipLabel.size(for: text)
        let width = min(ceil(size.width), max(0, containerSize.width - 2 * padding))
        let height = min(ceil(size.height), max(0, containerSize.height - 2 * padding))
        let x = min(max(padding, button.midX - width / 2), containerSize.width - padding - width)
        let below = button.maxY + padding
        let bottom = containerSize.height - padding - height
        let y = below <= bottom ? below : min(bottom, button.minY - padding - height)
        return CGRect(x: x, y: max(padding, y), width: width, height: height)
    }

    public func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
            .environment(\.tooltipContainerWidth, containerWidth)
            // Render outside any scrolling button group. Only the buttons
            // should be clipped as tools scroll under the fixed controls.
            .overlayPreferenceValue(HoveredTooltip.self) { item in
                if let item {
                    GeometryReader { geometry in
                        let containerGlobal = geometry.frame(in: .global)
                        let button = item.globalFrame.offsetBy(dx: -containerGlobal.minX, dy: -containerGlobal.minY)
                        // Reader toolbars host this overlay on the top strip alone.
                        // Paint over the next row, still clamped to the window.
                        let strip = geometry.size.height <= 60
                        let origin = strip ? containerGlobal.minY : 0
                        // An offscreen hosting view has no window. Allow one adjacent row
                        // there, as in a two-row reader toolbar.
                        let window = NSApp.mainWindow ?? NSApp.keyWindow
                        let height = strip ? (window?.contentView?.bounds.height ?? origin + 2 * geometry.size.height)
                            : geometry.size.height
                        let frame = Self.labelFrame(for: item.text, button: button.offsetBy(dx: 0, dy: origin),
                                                    size: CGSize(width: geometry.size.width, height: height))
                        TooltipLabel(text: item.text)
                            .frame(width: frame.width, height: frame.height)
                            .offset(x: frame.minX, y: frame.minY - origin)
                    }
                    .allowsHitTesting(false)
                }
            }
            .transformPreference(HoveredTooltip.self) { $0 = nil }
    }
}

public extension Notification.Name {
    static let marginGraphClearTooltips = Notification.Name("MarginGraph.clearTooltips")
}

public extension View {
    func tooltipContainer() -> some View {
        modifier(TooltipContainerModifier())
    }
}

private struct HoveredTooltip: PreferenceKey {
    struct Item: Equatable {
        let text: String
        let globalFrame: CGRect
    }

    static var defaultValue: Item? { nil }
    static func reduce(value: inout Item?, nextValue: () -> Item?) {
        if let next = nextValue() { value = next }
    }
}

extension View {
    func toolbarTooltipAnchor(_ text: String?) -> some View {
        background {
            if let text {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: HoveredTooltip.self,
                        value: HoveredTooltip.Item(text: text, globalFrame: proxy.frame(in: .global))
                    )
                }
            }
        }
    }
}

private struct TooltipLabel: View {
    let text: String

    static func size(for text: String) -> CGSize {
        let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        let size = (text as NSString).size(withAttributes: [.font: font])
        return CGSize(width: size.width + 18, height: size.height + 9)
    }

    var body: some View {
        Text(verbatim: text).lineLimit(1)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(MarginNoteTheme.tooltip)
                    .shadow(color: Color.black.opacity(0.25), radius: 3, y: 1.5)
            )
            .clipped()
            .allowsHitTesting(false)
    }
}

public struct MarginNoteTooltipModifier: ViewModifier {
    public var text: String
    @Environment(\.tooltipContainerWidth) var containerWidth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered: Bool = false
    @State private var buttonGlobalFrame: CGRect = .zero

    public init(text: String) {
        self.text = text
    }

    private var windowBounds: CGRect {
        if let win = NSApp.mainWindow ?? NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible && !$0.isMiniaturized }) {
            return CGRect(origin: .zero, size: win.contentView?.bounds.size ?? win.frame.size)
        }
        return .zero
    }

    public static func computeOffsets(
        buttonFrame: CGRect,
        text: String,
        boundaryWidth: CGFloat,
        boundaryHeight: CGFloat,
        padding: CGFloat = 8.0
    ) -> (x: CGFloat, y: CGFloat) {
        guard buttonFrame != .zero else { return (0, 32) }
        let size = TooltipLabel.size(for: text)
        let w = size.width
        let h = size.height

        let idealLeft = buttonFrame.midX - (w / 2.0)
        let idealRight = buttonFrame.midX + (w / 2.0)

        var shiftX: CGFloat = 0
        if idealRight > (boundaryWidth - padding) {
            shiftX = (boundaryWidth - padding) - idealRight
        }
        if idealLeft + shiftX < padding {
            shiftX = padding - idealLeft
        }

        var shiftY: CGFloat = 32.0
        if buttonFrame.maxY + 32.0 + h > boundaryHeight - padding {
            shiftY = -(buttonFrame.height + 8.0)
        }

        return (shiftX, shiftY)
    }

    public static func computeOffsets(
        buttonFrame: CGRect,
        text: String,
        windowSize: CGSize,
        padding: CGFloat = 8.0
    ) -> (x: CGFloat, y: CGFloat) {
        computeOffsets(
            buttonFrame: buttonFrame,
            text: text,
            boundaryWidth: windowSize.width,
            boundaryHeight: windowSize.height,
            padding: padding
        )
    }

    public func body(content: Content) -> some View {
        let visible = isHovered && !text.isEmpty
        let button = content
            .onHover { hovering in
                MotionTokens.withMotion(MotionTokens.micro, reduceMotion: reduceMotion) {
                    isHovered = hovering
                }
            }
            .onDisappear { isHovered = false }
            .onReceive(NotificationCenter.default.publisher(for: .marginGraphClearTooltips)) { _ in
                if isHovered { isHovered = false }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
                if isHovered { isHovered = false }
            }
        if containerWidth != nil {
            button.toolbarTooltipAnchor(visible ? text : nil)
        } else {
            button
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { buttonGlobalFrame = $0 }
                .overlay(alignment: .bottom) {
                    if visible, buttonGlobalFrame != .zero {
                        let frame = TooltipContainerModifier.labelFrame(for: text, button: buttonGlobalFrame, size: windowBounds.size)
                        TooltipLabel(text: text)
                            .frame(width: frame.width, height: frame.height)
                            .offset(x: frame.midX - buttonGlobalFrame.midX, y: frame.maxY - buttonGlobalFrame.maxY)
                    }
                }
        }
    }
}

public extension View {
    func marginNoteTooltip(_ text: String) -> some View {
        modifier(MarginNoteTooltipModifier(text: text))
    }

    /// Surrounds a button or icon with an invisible rectangular hit-testing area,
    /// making it significantly easier to click without changing its visual appearance.
    func enlargedHitTarget(width: CGFloat = 34, height: CGFloat = 32) -> some View {
        modifier(EnlargedHitTargetModifier(width: width, height: height))
    }
}

public struct EnlargedHitTargetModifier: ViewModifier {
    public var width: CGFloat
    public var height: CGFloat

    public init(width: CGFloat = 34, height: CGFloat = 32) {
        self.width = width
        self.height = height
    }

    public func body(content: Content) -> some View {
        content
            .frame(width: width, height: height)
            .contentShape(Rectangle())
    }
}
#else
public extension View {
    func tooltipContainer() -> some View { self }
}
#endif

public extension View {
    /// Extra information for an already named control. Preserve its VoiceOver label.
    func hoverHint(_ text: String) -> some View {
        #if os(macOS)
        marginNoteTooltip(text)
        #else
        self
        #endif
    }

    /// Icon-only controls keep a stable accessible name independent of the shortcut.
    func appTooltip(_ title: String, shortcut: String? = nil) -> some View {
        hoverHint(shortcut.map { title + " (" + $0 + ")" } ?? title).accessibilityLabel(title)
    }
}
