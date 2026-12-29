import SwiftUI

/// Shared motion presets and Reduce-Motion-aware helpers for macOS and iOS.
///
/// Curves are bounded and kept short (120–280 ms)
/// so frequent study interactions remain immediate and interruptible.
public enum MotionTokens {
    /// Hover states, subtle badges, search bars, and lightweight fades (120 ms).
    public static let micro: Animation = .easeOut(duration: 0.12)

    /// In-window popovers, floating toolbars, and inline menus. Ease out keeps the clamped frame inside its pane.
    public static let popover: Animation = .easeOut(duration: 0.16)

    /// Quick exit curve for dismissing popovers and transient chrome (160 ms).
    public static let popoverExit: Animation = .easeOut(duration: 0.16)

    /// Mind map camera pans, zooms, branch focus, and layer transitions.
    public static let camera: Animation = .spring(response: 0.28, dampingFraction: 1.0)

    /// Structural updates such as fold/unfold, card settle, and list reorder.
    public static let structure: Animation = .spring(response: 0.26, dampingFraction: 1.0)

    /// Lightweight overlay, sidebar, and chrome transitions (never heavy PDFView reflow).
    public static let pane: Animation = .easeInOut(duration: 0.20)

    /// Minimal fade fallback when Reduce Motion is enabled on overlay chrome.
    public static let reduceMotionCrossfade: Animation = .easeOut(duration: 0.10)

    /// Maximum visible card count for animating per-node structural relayouts.
    /// Above this budget, instant frame updates beat choppy transitions.
    public static let mindMapStructuralAnimationLimit: Int = 180

    /// Returns whether structural mind map animations should run for the current frame.
    public static func shouldAnimateStructure(visibleCardCount: Int, reduceMotion: Bool) -> Bool {
        !reduceMotion && visibleCardCount <= mindMapStructuralAnimationLimit
    }

    /// Resolves an animation curve honoring the user's Reduce Motion preference.
    public static func animation(
        _ token: Animation,
        reduceMotion: Bool,
        fallback: Animation? = nil
    ) -> Animation? {
        reduceMotion ? fallback : token
    }

    /// Runs state mutations with the given motion token unless Reduce Motion is active.
    public static func withMotion<Result>(
        _ token: Animation,
        reduceMotion: Bool,
        fallback: Animation? = nil,
        _ body: () throws -> Result
    ) rethrows -> Result {
        if let active = animation(token, reduceMotion: reduceMotion, fallback: fallback) {
            return try withAnimation(active, body)
        }
        // A surrounding menu transaction must not animate a reduced-motion
        // action, a restored viewport, or a committed PDF pane resize.
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        return try withTransaction(transaction, body)
    }

    /// Computes a clamped anchor point inside a popover card corresponding to its arrow tip.
    public static func popoverAnchorUnitPoint(
        arrowX: CGFloat,
        width: CGFloat,
        pointsDown: Bool
    ) -> UnitPoint {
        let safeWidth = max(1, width)
        let normalizedX = max(0.0, min(1.0, arrowX / safeWidth))
        return UnitPoint(x: normalizedX, y: pointsDown ? 1.0 : 0.0)
    }

    /// Non-overshooting entrance/exit transition for clamped in-window popovers.
    public static func popoverTransition(
        anchor: UnitPoint,
        reduceMotion: Bool
    ) -> AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: anchor)),
            removal: .opacity.combined(with: .scale(scale: 0.98, anchor: anchor))
        )
    }
}

public extension View {
    /// Applies a value-driven animation that automatically respects `accessibilityReduceMotion`.
    func motionAnimation<V: Equatable>(
        _ token: Animation,
        value: V,
        reduceMotionFallback: Animation? = nil
    ) -> some View {
        modifier(MotionAnimationModifier(token: token, value: value, fallback: reduceMotionFallback))
    }
}

private struct MotionAnimationModifier<V: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let token: Animation
    let value: V
    let fallback: Animation?

    func body(content: Content) -> some View {
        content.animation(
            MotionTokens.animation(token, reduceMotion: reduceMotion, fallback: fallback),
            value: value
        )
    }
}

/// Shared thresholds, duration curve, and non-overshooting easing for nearby PDF jumps.
public enum PDFNearbyScroll {
    public static let maxAnimatedViewportMultiplier: CGFloat = 2.0
    public static let minAnimatedDistance: CGFloat = 8.0
    public static let minViewportHeight: CGFloat = 10.0
    public static let settleEpsilon: CGFloat = 0.5
    public static let minDuration: TimeInterval = 0.14
    public static let maxDuration: TimeInterval = 0.24
    public static let durationSlope: TimeInterval = 0.08

    public static func shouldAnimate(
        distance: CGFloat,
        viewportHeight: CGFloat,
        requestedAnimated: Bool,
        reduceMotion: Bool,
        isWindowReady: Bool,
        isRestoring: Bool = false
    ) -> Bool {
        guard requestedAnimated, !reduceMotion, isWindowReady, !isRestoring,
              viewportHeight > minViewportHeight,
              distance.isFinite, viewportHeight.isFinite else {
            return false
        }
        return distance > minAnimatedDistance && distance <= viewportHeight * maxAnimatedViewportMultiplier
    }

    public static func duration(distance: CGFloat, viewportHeight: CGFloat) -> TimeInterval {
        guard viewportHeight > 0, distance.isFinite, viewportHeight.isFinite else {
            return minDuration
        }
        let ratio = max(0, distance / viewportHeight)
        return min(maxDuration, max(minDuration, minDuration + durationSlope * TimeInterval(ratio)))
    }

    /// Strictly monotonic cubic ease-out (0 -> 1) with zero overshoot.
    public static func progress(elapsed: TimeInterval, duration: TimeInterval) -> CGFloat {
        guard duration > 0, elapsed.isFinite, duration.isFinite else { return 1 }
        let t = max(0, min(1, elapsed / duration))
        let inv = 1 - t
        return CGFloat(1 - inv * inv * inv)
    }

    public static func interpolate(from start: CGPoint, to target: CGPoint, progress: CGFloat) -> CGPoint {
        let clamped = max(0, min(1, progress))
        return CGPoint(
            x: start.x + (target.x - start.x) * clamped,
            y: start.y + (target.y - start.y) * clamped
        )
    }
}
