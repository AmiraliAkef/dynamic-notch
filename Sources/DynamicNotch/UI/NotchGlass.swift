import SwiftUI

/// Liquid Glass for the two pieces that float free of the notch.
/// Never put this on anything touching the notch, on black, or on other glass.
enum NotchGlass {
    /// True when the system can draw Liquid Glass. `DisplayOptions.usesGlass`
    /// also checks Reduce Transparency. When false, use the all black layout
    /// instead of a blurred imitation.
    static var isAvailable: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26, *) { return true }
        #endif
        return false
    }
}

extension View {
    @ViewBuilder
    func notchGlass(in shape: some Shape) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            self
                .glassEffect(.regular.tint(NotchTheme.glassTint), in: shape)
                .environment(\.colorScheme, .dark)
        } else {
            self.background(NotchTheme.notch, in: shape)
        }
        #else
        self.background(NotchTheme.notch, in: shape)
        #endif
    }
}

extension AnyTransition {
    /// The piece drops from behind the black shape, and leaves before it.
    static var glassDrop: AnyTransition {
        if DisplayOptions.reduceMotion { return .opacity.animation(NotchTheme.Motion.reduced) }
        let hidden = AnyTransition.offset(y: -26)
            .combined(with: .scale(scale: 0.94, anchor: .top))
            .combined(with: .opacity)
        return .asymmetric(insertion: hidden.animation(NotchTheme.Motion.glassIn),
                           removal: hidden.animation(NotchTheme.Motion.glassOut))
    }

    /// Content fades in from a blur; it leaves faster than it arrives.
    static var notchContent: AnyTransition {
        if DisplayOptions.reduceMotion { return .opacity.animation(NotchTheme.Motion.reduced) }
        return .asymmetric(
            insertion: .modifier(active: BlurFade(radius: 8, opacity: 0), identity: BlurFade(radius: 0, opacity: 1))
                .animation(.easeOut(duration: 0.24)),
            removal: .opacity.animation(.easeOut(duration: 0.1)))
    }
}

private struct BlurFade: ViewModifier {
    var radius: CGFloat
    var opacity: Double
    func body(content: Content) -> some View { content.blur(radius: radius).opacity(opacity) }
}
