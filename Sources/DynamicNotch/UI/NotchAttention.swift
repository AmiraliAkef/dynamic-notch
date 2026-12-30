import SwiftUI

/// Change `trigger` to play the motion once.
struct NotchAttention: ViewModifier {
    enum Kind { case nudge, shake }
    var kind: Kind
    var trigger: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            switch kind {
            case .nudge:
                // Needs you, timer done: two short downward nudges.
                content.keyframeAnimator(initialValue: CGFloat.zero, trigger: trigger) { view, y in
                    view.offset(y: y)
                } keyframes: { _ in
                    CubicKeyframe(5, duration: 0.17)
                    CubicKeyframe(0, duration: 0.18)
                    CubicKeyframe(5, duration: 0.17)
                    CubicKeyframe(0, duration: 0.18)
                }
            case .shake:
                // Failure, low battery. On the Mac a shake means "wrong".
                content.keyframeAnimator(initialValue: CGFloat.zero, trigger: trigger) { view, x in
                    view.offset(x: x)
                } keyframes: { _ in
                    CubicKeyframe(-6, duration: 0.09)
                    CubicKeyframe(6, duration: 0.09)
                    CubicKeyframe(-6, duration: 0.09)
                    CubicKeyframe(6, duration: 0.09)
                    CubicKeyframe(0, duration: 0.09)
                }
            }
        }
    }
}
