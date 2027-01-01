import SwiftUI
#if os(macOS)
import AppKit
#endif

/// A shape that combines an upward-pointing anchor arrow with a rounded rectangle body.
public struct PopoverBubbleShape: Shape {
    public var arrowX: CGFloat
    public var arrowWidth: CGFloat
    public var arrowHeight: CGFloat
    public var cornerRadius: CGFloat
    public var pointsDown: Bool

    public init(
        arrowX: CGFloat,
        arrowWidth: CGFloat = 16,
        arrowHeight: CGFloat = 8,
        cornerRadius: CGFloat = 10,
        pointsDown: Bool = false
    ) {
        self.arrowX = arrowX
        self.arrowWidth = arrowWidth
        self.arrowHeight = arrowHeight
        self.cornerRadius = cornerRadius
        self.pointsDown = pointsDown
    }

    public var animatableData: CGFloat {
        get { arrowX }
        set { arrowX = newValue }
    }

    public func path(in rect: CGRect) -> Path {
        var path = Path()
        let bodyRect = CGRect(
            x: rect.minX,
            y: rect.minY + arrowHeight,
            width: rect.width,
            height: max(1, rect.height - arrowHeight)
        )
        let minArrowX = bodyRect.minX + cornerRadius + arrowWidth / 2
        let maxArrowX = bodyRect.maxX - cornerRadius - arrowWidth / 2
        let clampedArrowX = max(minArrowX, min(arrowX, maxArrowX))

        // Start at top-left corner
        path.move(to: CGPoint(x: bodyRect.minX + cornerRadius, y: bodyRect.minY))

        // Line to left base of arrow
        path.addLine(to: CGPoint(x: clampedArrowX - arrowWidth / 2, y: bodyRect.minY))
        // Up to arrow tip
        path.addLine(to: CGPoint(x: clampedArrowX, y: rect.minY))
        // Down to right base of arrow
        path.addLine(to: CGPoint(x: clampedArrowX + arrowWidth / 2, y: bodyRect.minY))

        // Line to top-right corner
        path.addLine(to: CGPoint(x: bodyRect.maxX - cornerRadius, y: bodyRect.minY))

        // Top-right corner
        path.addArc(
            center: CGPoint(x: bodyRect.maxX - cornerRadius, y: bodyRect.minY + cornerRadius),
            radius: cornerRadius,
            startAngle: .degrees(-90),
            endAngle: .degrees(0),
            clockwise: false
        )

        // Right edge
        path.addLine(to: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY - cornerRadius))

        // Bottom-right corner
        path.addArc(
            center: CGPoint(x: bodyRect.maxX - cornerRadius, y: bodyRect.maxY - cornerRadius),
            radius: cornerRadius,
            startAngle: .degrees(0),
            endAngle: .degrees(90),
            clockwise: false
        )

        // Bottom edge
        path.addLine(to: CGPoint(x: bodyRect.minX + cornerRadius, y: bodyRect.maxY))

        // Bottom-left corner
        path.addArc(
            center: CGPoint(x: bodyRect.minX + cornerRadius, y: bodyRect.maxY - cornerRadius),
            radius: cornerRadius,
            startAngle: .degrees(90),
            endAngle: .degrees(180),
            clockwise: false
        )

        // Left edge
        path.addLine(to: CGPoint(x: bodyRect.minX, y: bodyRect.minY + cornerRadius))

        // Top-left corner
        path.addArc(
            center: CGPoint(x: bodyRect.minX + cornerRadius, y: bodyRect.minY + cornerRadius),
            radius: cornerRadius,
            startAngle: .degrees(180),
            endAngle: .degrees(270),
            clockwise: false
        )

        path.closeSubpath()
        return pointsDown ? path.applying(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: rect.minY + rect.maxY)) : path
    }
}

/// A container that hosts popover content completely within the application window boundaries.
public struct InWindowPopoverContainer<Content: View>: View {
    public var anchorFrame: CGRect
    public var containerWidth: CGFloat
    public var containerHeight: CGFloat?
    public var popoverWidth: CGFloat
    public var onDismiss: () -> Void
    private var fitsVertically: Bool
    private var shelfStyle: Bool
    private var backgroundColor: Color?
    public var content: () -> Content

    #if os(macOS)
    @State private var keyMonitor: Any?
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var height: CGFloat = 0

    public init(
        anchorFrame: CGRect,
        containerWidth: CGFloat,
        containerHeight: CGFloat? = nil,
        popoverWidth: CGFloat = 310,
        shelfStyle: Bool = false,
        fitsVertically: Bool = true,
        backgroundColor: Color? = nil,
        onDismiss: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.anchorFrame = anchorFrame
        self.containerWidth = containerWidth
        self.containerHeight = containerHeight
        self.popoverWidth = popoverWidth
        self.onDismiss = onDismiss
        self.shelfStyle = shelfStyle
        self.fitsVertically = fitsVertically
        self.backgroundColor = backgroundColor
        self.content = content
    }

    public var body: some View {
        #if os(macOS)
        let background = backgroundColor ?? Color(NSColor.windowBackgroundColor)
        let border = Color(NSColor.separatorColor)
        #else
        let background = backgroundColor ?? (shelfStyle ? Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? .secondarySystemBackground : UIColor(white: 0.92, alpha: 1)
        }) : Color(uiColor: .secondarySystemBackground))
        let border = Color(uiColor: .separator)
        #endif
        let margin: CGFloat = 12
        let arrowHeight: CGFloat = 8
        let arrowWidth: CGFloat = 16
        let cornerRadius: CGFloat = 10

        // Clamping width so it never overflows container
        let effectiveWidth = min(popoverWidth, max(0, containerWidth - margin * 2))

        // Center on anchor button, but clamp strictly within [margin, containerWidth - effectiveWidth - margin]
        let idealLeft = anchorFrame.midX - effectiveWidth / 2
        let left = max(margin, min(idealLeft, containerWidth - effectiveWidth - margin))

        // Arrow points to anchorFrame.midX relative to popover card
        let inset = min(effectiveWidth / 2, cornerRadius + arrowWidth / 2)
        let arrowX = min(effectiveWidth - inset, max(inset, anchorFrame.midX - left))
        let below = anchorFrame.maxY + 2
        let above = anchorFrame.minY - 2 - height
        let pointsDown = containerHeight.map { below + height > $0 - margin && above >= margin } ?? false
        let top = containerHeight.map { max(margin, min(pointsDown ? above : below, $0 - height - margin)) } ?? below

        let bubble = PopoverBubbleShape(
            arrowX: arrowX,
            arrowWidth: arrowWidth,
            arrowHeight: arrowHeight,
            cornerRadius: cornerRadius,
            pointsDown: pointsDown
        )
        let anchorPoint = MotionTokens.popoverAnchorUnitPoint(
            arrowX: arrowX,
            width: effectiveWidth,
            pointsDown: pointsDown
        )
        let entranceAnimation = MotionTokens.animation(
            MotionTokens.popover,
            reduceMotion: reduceMotion,
            fallback: MotionTokens.reduceMotionCrossfade
        )

        // The first measurement can flip the bubble above a low anchor.
        // Never display or interpolate its provisional below-anchor offset.
        let measured = height > arrowHeight
        ZStack(alignment: .topLeading) {
            // Dismissal backdrop
            #if os(iOS)
            if shelfStyle {
                // The shelf handles Escape in the window. A full-window button
                // here can swallow a quick tap on a cover after dismissal.
                Color.black.opacity(0.001).ignoresSafeArea()
                    .onTapGesture(perform: onDismiss)
                    .accessibilityLabel("Dismiss")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { onDismiss() }
            } else {
                Button(action: onDismiss) { Color.clear.contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel("Dismiss")
                    .keyboardShortcut(".", modifiers: .command)
            }
            #else
            Color.black.opacity(0.0001)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture {
                    onDismiss()
                }
            #endif

            // Popover Card
            Group {
                if fitsVertically, let containerHeight {
                    ViewThatFits(in: .vertical) {
                        VStack(spacing: 0) { content() }
                        ScrollView { VStack(spacing: 0) { content() } }
                    }
                    .frame(maxHeight: max(0, containerHeight - 2 * margin - arrowHeight))
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 0) { content() }
                        .frame(maxHeight: containerHeight.map { max(0, $0 - 2 * margin - arrowHeight) })
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: effectiveWidth)
            .padding(pointsDown ? .bottom : .top, arrowHeight)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height = $0 }
            .background(background)
            .clipShape(bubble)
            .overlay(bubble.stroke(border, lineWidth: 0.8))
            .shadow(color: Color.black.opacity(0.10), radius: 6, x: 0, y: 3)
            .shadow(color: Color.black.opacity(0.14), radius: 18, x: 0, y: 8)
            .transaction { $0.animation = nil }
            // Animate scale and opacity independently of clamped offset so edges never overshoot.
            .scaleEffect(measured || reduceMotion ? 1.0 : 0.96, anchor: anchorPoint)
            .opacity(measured ? 1.0 : 0.0)
            .animation(entranceAnimation, value: measured)
            .offset(x: left, y: top)
            .transaction { $0.animation = nil }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            #if os(macOS)
            let owner = NSApp.keyWindow
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak owner] event in
                if event.keyCode == 53, let owner, event.window === owner, owner.isKeyWindow,
                   owner.attachedSheet == nil, !event.isARepeat,
                   event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty,
                   (owner.firstResponder as? NSTextInputClient)?.hasMarkedText() != true {
                    onDismiss()
                    return nil
                }
                return event
            }
            #endif
        }
        #if os(macOS)
        .onDisappear {
            if let monitor = keyMonitor {
                NSEvent.removeMonitor(monitor)
                keyMonitor = nil
            }
        }
        #else
        .accessibilityAction(.escape, onDismiss)
        #endif
    }
}
