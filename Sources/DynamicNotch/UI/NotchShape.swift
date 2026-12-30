import SwiftUI

/// The one black shape. Its frame includes the ears, so give it `width + 2 * ear`.
/// Animating `ear`, `bottom` and the frame together makes it stretch as one piece.
struct NotchShape: Shape {
    var ear: CGFloat
    var bottom: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(ear, bottom) }
        set { ear = newValue.first; bottom = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let e = min(ear, rect.height / 2, rect.width / 4)
        let r = max(0, min(bottom, (rect.height - e) / 1.25, (rect.width - 2 * e) / 2.5))
        // Continuous corner: the curve starts 1.25 r away and matches a circle at its midpoint.
        let p = 1.25 * r
        let c = 0.364 * r
        let left = rect.minX + e
        let right = rect.maxX - e
        let top = rect.minY
        let base = rect.maxY

        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: top))
        path.addQuadCurve(to: CGPoint(x: left, y: top + e), control: CGPoint(x: left, y: top))
        path.addLine(to: CGPoint(x: left, y: base - p))
        path.addCurve(to: CGPoint(x: left + p, y: base),
                      control1: CGPoint(x: left, y: base - c),
                      control2: CGPoint(x: left + c, y: base))
        path.addLine(to: CGPoint(x: right - p, y: base))
        path.addCurve(to: CGPoint(x: right, y: base - p),
                      control1: CGPoint(x: right - c, y: base),
                      control2: CGPoint(x: right, y: base - c))
        path.addLine(to: CGPoint(x: right, y: top + e))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: top), control: CGPoint(x: right, y: top))
        path.closeSubpath()
        return path
    }
}
