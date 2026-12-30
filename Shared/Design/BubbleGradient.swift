// Adapted from Signal-iOS (AGPL-3.0-only), see NOTICE
import CoreGraphics
import Foundation

/// Two-stop linear gradient fill for outgoing chat bubbles.
/// `angleRadians` is 0 when `from` sits at the top (north) and pi/2 when `from` sits at the right (east).
struct BubbleGradient: Hashable, Sendable {
    let from: UInt32
    let to: UInt32
    let angleRadians: Double

    nonisolated static func radians(specDegrees: Double) -> Double {
        (specDegrees - 180) / 180 * .pi
    }

    /// Unit-square start and end points with an upper-left origin, matching `CAGradientLayer`.
    nonisolated func unitPoints(circle: Bool = false) -> (start: CGPoint, end: CGPoint) {
        let vx = sin(angleRadians)
        let vy = -cos(angleRadians)
        let scale: Double = circle ? 0.5 : 0.5 / max(abs(vx), abs(vy))
        let start = CGPoint(x: 0.5 + vx * scale, y: 0.5 + vy * scale)
        let end = CGPoint(x: 0.5 - vx * scale, y: 0.5 - vy * scale)
        return (start, end)
    }

    /// Maps unit points defined over `reference` (in the view's coordinate space) into `bounds`'s unit space.
    nonisolated static func localPoints(
        _ unit: (start: CGPoint, end: CGPoint),
        reference: CGRect,
        bounds: CGRect
    ) -> (start: CGPoint, end: CGPoint) {
        guard bounds.width > 0, bounds.height > 0, reference.width > 0, reference.height > 0 else {
            return unit
        }
        func map(_ p: CGPoint) -> CGPoint {
            let localX = reference.minX + p.x * reference.width
            let localY = reference.minY + p.y * reference.height
            return CGPoint(
                x: (localX - bounds.minX) / bounds.width,
                y: (localY - bounds.minY) / bounds.height
            )
        }
        return (map(unit.start), map(unit.end))
    }
}
