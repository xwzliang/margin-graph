import CoreGraphics
import Foundation
import SwiftUI

/// Pure frame-interpolation helper used to move mind map cards and Canvas
/// connectors in lockstep during structural transitions (fold/unfold, drag settle).
public enum MindMapFrameInterpolator {
    /// Returns frames interpolated between `from` and `to` at `progress`.
    /// When `progress` reaches 1.0 (or `from` is empty), returns `to` directly
    /// with zero per-card allocation.
    public static func interpolate(
        from: [UUID: CGRect],
        to: [UUID: CGRect],
        progress: CGFloat,
        fallbackOrigin: ((UUID) -> CGPoint?)? = nil
    ) -> [UUID: CGRect] {
        guard progress < 0.9999, !from.isEmpty else { return to }
        // Clamp to [0, 1] so springs never cause cards to overlap neighbors mid-flight.
        let t = max(0, min(1, progress))
        var result: [UUID: CGRect] = Dictionary(minimumCapacity: to.count)
        for (id, target) in to {
            if let start = from[id] {
                if start == target {
                    result[id] = target
                } else {
                    result[id] = CGRect(
                        x: start.origin.x + (target.origin.x - start.origin.x) * t,
                        y: start.origin.y + (target.origin.y - start.origin.y) * t,
                        width: start.size.width + (target.size.width - start.size.width) * t,
                        height: start.size.height + (target.size.height - start.size.height) * t
                    )
                }
            } else if let origin = fallbackOrigin?(id) {
                result[id] = CGRect(
                    x: origin.x + (target.origin.x - origin.x) * t,
                    y: origin.y + (target.origin.y - origin.y) * t,
                    width: target.size.width,
                    height: target.size.height
                )
            } else {
                result[id] = target
            }
        }
        return result
    }

    /// Computes a gentle, clamped inertia offset on mouse-drag pan release.
    /// Trackpad scroll events already carry OS momentum and must not call this.
    public static func clampedPanInertia(
        translation: CGSize,
        predictedEndTranslation: CGSize,
        factor: CGFloat = 0.35,
        minimumThreshold: CGFloat = 14,
        maximumDistance: CGFloat = 320
    ) -> CGSize {
        let rawX = (predictedEndTranslation.width - translation.width) * factor
        let rawY = (predictedEndTranslation.height - translation.height) * factor
        let distance = hypot(rawX, rawY)
        guard distance >= minimumThreshold else { return .zero }
        if distance <= maximumDistance {
            return CGSize(width: rawX, height: rawY)
        }
        let scale = maximumDistance / distance
        return CGSize(width: rawX * scale, height: rawY * scale)
    }
}

/// Drives both Canvas connectors and SwiftUI card offsets from one animatable
/// progress scalar so nodes and connector lines never tear apart.
public struct AnimatableMapContent<Content: View>: View, @preconcurrency Animatable {
    public var progress: CGFloat
    public var content: (CGFloat) -> Content

    public init(progress: CGFloat, @ViewBuilder content: @escaping (CGFloat) -> Content) {
        self.progress = progress
        self.content = content
    }

    public var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    public var body: some View {
        content(progress)
    }
}
