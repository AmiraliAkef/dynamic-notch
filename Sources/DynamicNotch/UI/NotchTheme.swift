import AppKit
import SwiftUI

/// Every value the redesign uses. Views should never hard-code a colour, size or spring.
enum NotchTheme {

    // MARK: Colour. Each one has a single meaning.

    /// The notch shape, always. Never tinted, never translucent.
    static let notch = Color(red: 0, green: 0, blue: 0)
    /// Titles, live values, active symbols. (Working Claude has its own `claude`.)
    static let textPrimary = Color.white
    /// Subtitles, times, unselected tabs.
    static var textSecondary: Color { .white.opacity(DisplayOptions.increaseContrast ? 0.8 : 0.64) }
    /// Symbols of idle rows. Not for text that must be read.
    static let textTertiary = Color.white.opacity(0.5)
    /// Outline of rows and buttons; only drawn with Increase Contrast.
    static var outline: Color { .white.opacity(DisplayOptions.increaseContrast ? 0.4 : 0) }
    static let fillQuiet = Color.white.opacity(0.12)
    static let fillHover = Color.white.opacity(0.18)
    static let fillPressed = Color.white.opacity(0.26)
    static let fillSelected = Color.white.opacity(0.18)
    static let track = Color.white.opacity(0.24)
    /// Claude's starburst while it works; white when it's idle, waiting or done.
    /// Not for anything else: `attention` is the orange that asks for you.
    static let claude = Color(red: 217 / 255, green: 119 / 255, blue: 87 / 255)
    /// Waiting for you. A solid fill is reserved for Claude being blocked.
    static let attention = Color(red: 1, green: 159 / 255, blue: 10 / 255)
    static let onAttention = Color.black
    static let attentionFill = attention.opacity(0.22)
    /// Something is wrong: failed command, battery at 20% or less.
    static let problem = Color(red: 1, green: 69 / 255, blue: 58 / 255)
    /// Charging. Not success, not Terminal.
    static let power = Color(red: 48 / 255, green: 209 / 255, blue: 88 / 255)
    /// Low Power Mode on the Mac battery only.
    static let lowPower = Color(red: 1, green: 214 / 255, blue: 10 / 255)
    /// Tint for the two glass pieces.
    static let glassTint = Color.black.opacity(0.55)

    // MARK: Type. Four sizes: 22, 15, 13, 11.

    enum Fonts {
        static let timeLarge = Font.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit()
        static let title = Font.system(size: 15, weight: .semibold)
        static let headline = Font.system(size: 13, weight: .semibold)
        static let body = Font.system(size: 13)
        static let value = Font.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit()
        static let caption = Font.system(size: 11)
        static let command = Font.system(size: 11, design: .monospaced)
    }

    // MARK: Spacing and corners

    enum Space {
        static let xs: CGFloat = 4   // between list rows
        static let s: CGFloat = 8    // wing inset, between buttons
        static let m: CGFloat = 12   // icon to text, strip to content
        static let l: CGFloat = 16   // panel inset
        static let xl: CGFloat = 20  // art to details, list to presets
    }

    enum Radius {
        static let artSmall: CGFloat = 6
        static let control: CGFloat = 10
        /// Panel corner (30) minus panel inset (16), so corners nest.
        static let row: CGFloat = 14
    }

    // MARK: Glass pieces, for a 190 x 32 notch

    enum GlassPiece {
        static let bubble = CGSize(width: 76, height: 26)
        /// Gap between the end of the notch's right ear and the bubble.
        static let bubbleGap: CGFloat = 8
        static let bubbleTop: CGFloat = 3
        static let tray = CGSize(width: 400, height: 52)
        static let trayGap: CGFloat = 8
    }

    // MARK: Motion

    enum Motion {
        static let open = Animation.spring(response: 0.42, dampingFraction: 0.80)
        static let close = Animation.spring(response: 0.34, dampingFraction: 0.95)
        static let reshape = Animation.spring(response: 0.38, dampingFraction: 0.84)
        static let hover = Animation.spring(response: 0.30, dampingFraction: 0.90)
        static let glassIn = Animation.spring(response: 0.38, dampingFraction: 0.72).delay(0.12)
        static let glassOut = Animation.spring(response: 0.28, dampingFraction: 1)
        static let reduced = Animation.easeOut(duration: 0.2)
    }
}

/// The user's accessibility display settings, mirrored here so colours and
/// layout sizes can read them outside a view. `NotchModel` keeps it current.
enum DisplayOptions {
    nonisolated(unsafe) static var reduceMotion = false
    nonisolated(unsafe) static var reduceTransparency = false
    nonisolated(unsafe) static var increaseContrast = false

    static func refresh() {
        let workspace = NSWorkspace.shared
        reduceMotion = workspace.accessibilityDisplayShouldReduceMotion
        reduceTransparency = workspace.accessibilityDisplayShouldReduceTransparency
        increaseContrast = workspace.accessibilityDisplayShouldIncreaseContrast
    }

    /// Whether the two floating pieces are glass; otherwise everything is black.
    static var usesGlass: Bool { NotchGlass.isAvailable && !reduceTransparency }
}

/// Size, ears and corners of the black shape in one state. The width excludes the ears.
struct NotchMetrics: Equatable {
    var size: CGSize
    var ear: CGFloat
    var bottom: CGFloat
}
