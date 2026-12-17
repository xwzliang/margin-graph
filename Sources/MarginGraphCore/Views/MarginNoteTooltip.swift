import SwiftUI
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

    static func labelFrame(for text: String, button: CGRect, width: CGFloat) -> CGRect {
        let padding: CGFloat = 8
        let size = TooltipLabel.size(for: text)
        let labelWidth = min(ceil(size.width), max(0, width - 2 * padding))
        let x = min(max(padding, button.midX - labelWidth / 2), width - padding - labelWidth)
        return CGRect(x: x, y: button.maxY + padding, width: labelWidth, height: ceil(size.height))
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
                        let button = geometry[item.bounds]
                        let frame = Self.labelFrame(for: item.text, button: button, width: geometry.size.width)
                        TooltipLabel(text: item.text)
                            .frame(width: frame.width)
                            .offset(x: frame.minX, y: frame.minY)
                    }
                    .allowsHitTesting(false)
                }
            }
    }
}

public extension View {
    func tooltipContainer() -> some View {
        modifier(TooltipContainerModifier())
    }
}

private struct HoveredTooltip: PreferenceKey {
    struct Item {
        let text: String
        let bounds: Anchor<CGRect>
    }

    static var defaultValue: Item? { nil }
    static func reduce(value: inout Item?, nextValue: () -> Item?) {
        if let next = nextValue() { value = next }
    }
}

extension View {
    func toolbarTooltipAnchor(_ text: String?) -> some View {
        anchorPreference(key: HoveredTooltip.self, value: .bounds) { bounds in
            text.map { HoveredTooltip.Item(text: $0, bounds: bounds) }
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
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(red: 0.22, green: 0.22, blue: 0.22).opacity(0.95))
                    .shadow(color: Color.black.opacity(0.25), radius: 3, y: 1.5)
            )
            .fixedSize(horizontal: false, vertical: true)
            .allowsHitTesting(false)
    }
}

public struct MarginNoteTooltipModifier: ViewModifier {
    public var text: String
    @Environment(\.tooltipContainerWidth) var containerWidth
    @State private var isHovered: Bool = false
    @State private var buttonGlobalFrame: CGRect = .zero

    public init(text: String) {
        self.text = text
    }

    private var windowBounds: CGRect {
        if let win = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && !$0.isMiniaturized }) {
            return CGRect(origin: .zero, size: win.frame.size)
        }
        return CGRect(x: 0, y: 0, width: 1440, height: 900)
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
        let button = content.onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        if containerWidth != nil {
            button.toolbarTooltipAnchor(visible ? text : nil)
        } else {
            button
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { buttonGlobalFrame = $0 }
                .overlay(alignment: .bottom) {
                    if visible {
                        let shift = Self.computeOffsets(buttonFrame: buttonGlobalFrame, text: text, windowSize: windowBounds.size)
                        TooltipLabel(text: text)
                            .fixedSize()
                            .offset(x: shift.x, y: shift.y)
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
