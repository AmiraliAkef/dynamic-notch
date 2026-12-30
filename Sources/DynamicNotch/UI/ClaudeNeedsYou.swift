import NotchShared
import SwiftUI

/// "Claude needs you", on the black shape. With glass, Deny and Allow float
/// below it in an `AnswerTray`; without, they're on the same black card.
struct ClaudeNeedsYou: View {
    var banner: Banner
    var prompt: PermissionPrompt
    var notchHeight: CGFloat

    var body: some View {
        let onCard = !DisplayOptions.usesGlass
        VStack(spacing: 0) {
            Color.clear.frame(height: notchHeight)
            HStack(spacing: NotchTheme.Space.m) {
                ClaudeHand(style: .disc)
                BannerText(title: banner.title, subtitle: banner.subtitle)
                Spacer(minLength: 0)
            }
            .padding(.top, onCard ? 10 : 8)
            if onCard {
                AnswerControls(prompt: prompt).padding(.top, 12)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 14)
        .padding(.trailing, onCard ? 14 : NotchTheme.Space.l)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Claude needs you, \(prompt.project)")
    }
}

/// Claude's answer tray: the glass capsule that drops from behind the notch.
struct AnswerTray: View {
    var prompt: PermissionPrompt

    var body: some View {
        AnswerControls(prompt: prompt, field: false)
            .padding(.leading, 20)
            .padding(.trailing, 10)
            .frame(width: NotchTheme.GlassPiece.tray.width, height: NotchTheme.GlassPiece.tray.height)
            .notchGlass(in: Capsule())
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Answer \(prompt.project)")
    }
}
