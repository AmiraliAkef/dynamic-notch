import NotchShared
import SwiftUI

/// Capsule button. `.quiet` for most, `.solid` for Stop and Quit,
/// `.attention` only for answering Claude.
struct NotchPillStyle: ButtonStyle {
    enum Kind { case quiet, solid, attention }
    var kind: Kind = .quiet
    var height: CGFloat = 28
    var minWidth: CGFloat = 0
    var horizontalPadding: CGFloat = 14
    /// Stretches to the width it's given instead of hugging the label.
    var fills = false

    func makeBody(configuration: Configuration) -> some View {
        Pill(configuration: configuration, kind: kind, height: height, minWidth: minWidth,
             horizontalPadding: horizontalPadding, fills: fills)
    }

    private struct Pill: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        let height: CGFloat
        let minWidth: CGFloat
        let horizontalPadding: CGFloat
        let fills: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(NotchTheme.Fonts.headline)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, horizontalPadding)
                .frame(minWidth: minWidth, maxWidth: fills ? .infinity : nil, minHeight: height, maxHeight: height)
                .foregroundStyle(kind == .quiet ? NotchTheme.textPrimary : Color.black)
                .background(fill, in: Capsule())
                .overlay(Capsule().strokeBorder(NotchTheme.outline))
                .contentShape(Capsule())
                .opacity(isEnabled ? 1 : 0.4)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }

        private var fill: Color {
            let pressed = configuration.isPressed
            switch kind {
            case .quiet:
                return pressed ? NotchTheme.fillPressed : hovering ? NotchTheme.fillHover : NotchTheme.fillQuiet
            case .solid:
                return .white.opacity(pressed ? 0.8 : hovering ? 0.9 : 1)
            case .attention:
                return NotchTheme.attention.opacity(pressed ? 0.8 : hovering ? 0.9 : 1)
            }
        }
    }
}

/// Round symbol button, used for pause, cancel and close.
struct NotchRoundButton: View {
    var symbol: String
    var label: String
    var size: CGFloat = 28
    /// Playback buttons have no fill until hovered, and a larger symbol.
    var plain = false
    var symbolScale: CGFloat = 0.42
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * symbolScale, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(NotchTheme.textPrimary)
                .frame(width: size, height: size)
                .background(plain ? (hovering ? NotchTheme.fillQuiet : .clear)
                                  : (hovering ? NotchTheme.fillHover : NotchTheme.fillQuiet), in: Circle())
                .overlay(Circle().strokeBorder(plain ? .clear : NotchTheme.outline))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Progress ring. White unless charging or at 20% or less.
struct NotchRing<Center: View>: View {
    var progress: Double
    var size: CGFloat = 20
    var lineWidth: CGFloat = 2.5
    var tint: Color = NotchTheme.textPrimary
    @ViewBuilder var center: Center

    var body: some View {
        ZStack {
            Circle().inset(by: lineWidth / 2).stroke(NotchTheme.track, lineWidth: lineWidth)
            Circle().inset(by: lineWidth / 2)
                .trim(from: 0, to: min(max(progress, 0), 1))
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            center
        }
        .frame(width: size, height: size)
    }
}

/// The one row used by the Claude, Terminal and timer lists: 48 tall, or
/// taller with a `footer` (Claude's Deny and Allow).
struct NotchRow<Lead: View, Title: View, Trailing: View, Footer: View>: View {
    var isWaiting = false
    var height: CGFloat = NotchRowLayout.height
    @ViewBuilder var lead: Lead
    /// Title and status, stacked.
    @ViewBuilder var title: Title
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var footer: Footer
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: NotchTheme.Radius.row, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                lead.frame(width: 28)
                VStack(alignment: .leading, spacing: 1) { title }.lineLimit(1)
                Spacer(minLength: 8)
                HStack(spacing: 8) { trailing }
            }
            .frame(height: NotchRowLayout.height)
            footer
            if height > NotchRowLayout.height { Spacer(minLength: 0) }
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .frame(height: height)
        .background(isWaiting ? NotchTheme.attentionFill : hovering ? NotchTheme.fillQuiet : .clear, in: shape)
        .overlay(shape.strokeBorder(NotchTheme.outline))
        .contentShape(shape)
        .onHover { hovering = $0 }
    }
}

enum NotchRowLayout {
    static let height: CGFloat = 48
    static let spacing = NotchTheme.Space.xs
    /// A Claude row holding the command, Deny and Allow.
    static let answerHeight: CGFloat = 88

    static func list(_ count: Int) -> CGFloat {
        count == 0 ? 0 : CGFloat(count) * (height + spacing) - spacing
    }
}

/// A list of rows that scrolls once it's taller than the panel allows, with a
/// scroll thumb that stays visible and a fade where rows continue below.
struct NotchList<Content: View>: View {
    var contentHeight: CGFloat
    @ViewBuilder var content: Content
    @State private var offset: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let visible = geo.size.height
            let overflow = contentHeight - visible
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: NotchRowLayout.spacing) { content }
                    .padding(.trailing, overflow > 1 ? 10 : 0)
                    .background(GeometryReader { inner in
                        Color.clear.preference(key: ScrollOffsetKey.self,
                                               value: -inner.frame(in: .named("notchList")).minY)
                    })
            }
            .scrollDisabled(overflow <= 1)
            .coordinateSpace(name: "notchList")
            .onPreferenceChange(ScrollOffsetKey.self) { value in
                MainActor.assumeIsolated { offset = value }
            }
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(overflow - offset > 1 ? 0 : 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 28)
                }
            }
            .overlay(alignment: .topTrailing) {
                if overflow > 1 {
                    let thumb = max(28, visible * visible / contentHeight)
                    Capsule().fill(NotchTheme.textTertiary)
                        .frame(width: 4, height: thumb)
                        .offset(x: 2, y: min(max(offset / overflow, 0), 1) * (visible - thumb))
                        .accessibilityHidden(true)
                }
            }
        }
    }
}

private struct ScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// Ignores clicks for half a second after appearing, so a click already on
/// its way somewhere else can't approve a command.
struct ArmsAfterDelay: ViewModifier {
    @State private var armed = false
    func body(content: Content) -> some View {
        content.allowsHitTesting(armed).task {
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { armed = true }
        }
    }
}

/// The command with Deny and Allow, on glass, on the black card or in a row.
/// Claude's questions have Open instead: they're answered in the terminal or
/// on the iPhone.
struct AnswerControls: View {
    var prompt: PermissionPrompt
    /// The command sits in its own field, except on glass.
    var field = true
    var height: CGFloat = 32

    private var isQuestion: Bool { prompt.kind == .question }

    /// One line, but showing that there are more.
    private var command: String {
        let text = prompt.detail.isEmpty ? prompt.title : prompt.detail
        return text.split(whereSeparator: \.isNewline).joined(separator: " \u{21B5} ")
    }

    var body: some View {
        HStack(spacing: NotchTheme.Space.s) {
            Text(command)
                .font(isQuestion ? NotchTheme.Fonts.caption : NotchTheme.Fonts.command)
                .lineLimit(1)
                .truncationMode(isQuestion ? .tail : .middle)
                .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
                .padding(.horizontal, field ? 10 : 0)
                .background(field ? NotchTheme.fillQuiet : .clear,
                            in: RoundedRectangle(cornerRadius: NotchTheme.Radius.control, style: .continuous))
                .contentShape(Rectangle())
                .help(prompt.detail)
            Group {
                if isQuestion {
                    Button("Open") { PermissionStore.shared.open(id: prompt.id) }
                        .buttonStyle(NotchPillStyle(kind: .attention, height: height, minWidth: 68))
                } else {
                    Button("Deny") { answer(.deny) }
                        .buttonStyle(NotchPillStyle(kind: .quiet, height: height, minWidth: 68))
                    Button("Allow") { answer(.allow) }
                        .buttonStyle(NotchPillStyle(kind: .attention, height: height, minWidth: 68))
                }
            }
            .modifier(ArmsAfterDelay())
        }
        .foregroundStyle(NotchTheme.textPrimary)
        // A new request in the same place starts unarmed again.
        .id(prompt.id)
    }

    private func answer(_ decision: PermissionDecision) {
        _ = PermissionStore.shared.answer(id: prompt.id, with: decision, from: .notch)
    }
}

/// Black hand on solid `attention` orange, which only Allow and Open share.
struct ClaudeHand: View {
    enum Style { case capsule, disc }
    var style: Style = .capsule
    /// The disc's diameter.
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: "hand.raised.fill")
            .font(.system(size: style == .capsule ? 13 : size * 0.5, weight: .semibold))
            .foregroundStyle(NotchTheme.onAttention)
            .frame(width: style == .capsule ? 34 : size, height: style == .capsule ? 22 : size)
            .background(NotchTheme.attention, in: Capsule())
            .accessibilityHidden(true)
    }
}
