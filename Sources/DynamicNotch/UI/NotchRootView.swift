import SwiftUI

struct NotchRootView: View {
    @EnvironmentObject private var model: NotchModel

    /// Everything that reshapes the notch or swaps its content.
    private struct Arrangement: Equatable {
        var mode: NotchMode
        var metrics: NotchMetrics
        var primary: String?
        var secondary: String?
        var banner: UUID?
        var tray: Bool
    }

    var body: some View {
        let mode = model.mode
        let metrics = model.metrics(for: mode)
        let hovering = model.isHovering && mode == .compact
        // Hovering stretches the notch a little instead of scaling it.
        let width = metrics.size.width + 2 * metrics.ear + (hovering ? 6 : 0)
        let height = metrics.size.height + (hovering ? 3 : 0)
        let shape = NotchShape(ear: metrics.ear, bottom: metrics.bottom)
        let arrangement = Arrangement(mode: mode, metrics: metrics, primary: model.primary?.id,
                                      secondary: mode == .split ? model.secondary?.id : nil,
                                      banner: model.banner?.id, tray: model.trayShown)

        ZStack(alignment: .top) {
            if mode == .banner, model.trayShown, let prompt = model.banner?.ask {
                AnswerTray(prompt: prompt)
                    .offset(y: metrics.size.height + NotchTheme.GlassPiece.trayGap)
                    .transition(.glassDrop)
                    .zIndex(-1)
            }

            if mode == .split, let secondary = model.secondary {
                SplitBubble(activity: secondary)
                    .offset(x: model.bubbleOffset, y: DisplayOptions.usesGlass ? NotchTheme.GlassPiece.bubbleTop : 0)
                    .transition(bubbleTransition)
                    .zIndex(-1)
            }

            ZStack(alignment: .top) {
                shape.fill(NotchTheme.notch)
                    .shadow(color: .black.opacity(mode == .expanded ? 0.36 : mode == .banner ? 0.30 : 0),
                            radius: mode == .expanded ? 14 : 8, y: mode == .expanded ? 6 : 4)
                content(mode)
                    .frame(width: metrics.size.width, height: metrics.size.height, alignment: .top)
                    .frame(width: width, height: height, alignment: .top)
                    .clipShape(shape)
            }
            .frame(width: width, height: height)
            // Keeps black against the screen's top edge during a downward nudge.
            .overlay(alignment: .top) {
                NotchTheme.notch.frame(height: 8).offset(y: -8)
            }
            .contentShape(shape)
            .onTapGesture { tapped(mode) }
            .modifier(NotchAttention(kind: .shake, trigger: model.shakeCount))
            .modifier(NotchAttention(kind: .nudge, trigger: model.nudgeCount))
            .offset(x: model.mainOffset(for: mode))
        }
        .foregroundStyle(NotchTheme.textPrimary)
        .environment(\.colorScheme, .dark)
        // Colours that follow Increase Contrast are read when a view is built.
        .id(model.displayOptionsVersion)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(DisplayOptions.reduceMotion ? nil : NotchTheme.Motion.hover, value: hovering)
        .animation(DisplayOptions.reduceMotion ? nil : model.motion, value: arrangement)
    }

    /// The bubble emerges from the notch's right edge.
    private var bubbleTransition: AnyTransition {
        if DisplayOptions.reduceMotion { return .opacity.animation(NotchTheme.Motion.reduced) }
        let hidden = AnyTransition.scale(scale: 0.4, anchor: .leading)
            .combined(with: .offset(x: -NotchLayout.splitWing / 2))
            .combined(with: .opacity)
        return .asymmetric(insertion: hidden.animation(NotchTheme.Motion.glassIn),
                           removal: hidden.animation(NotchTheme.Motion.glassOut))
    }

    @ViewBuilder
    private func content(_ mode: NotchMode) -> some View {
        let notch = model.geometry.notchSize
        switch mode {
        case .idle:
            Color.clear
        case .split:
            if let primary = model.primary {
                // Left wing only; the camera sits to its right.
                HStack(spacing: 0) {
                    CompactView(activity: primary, slot: .wing)
                        .frame(width: NotchLayout.splitWing, height: notch.height)
                        .id(primary.id)
                        .transition(.notchContent)
                    Color.clear.frame(width: notch.width)
                }
                .transition(.notchContent)
            }
        case .compact:
            if let primary = model.primary {
                CompactView(activity: primary, slot: .around(notchWidth: notch.width))
                    .frame(height: notch.height)
                    .id(primary.id)
                    .transition(.notchContent)
            }
        case .banner:
            if let banner = model.banner {
                BannerView(banner: banner, notchHeight: notch.height)
                    .id(banner.id)
                    .transition(.notchContent)
            }
        case .expanded:
            ExpandedView()
                .transition(.notchContent)
        }
    }

    private func tapped(_ mode: NotchMode) {
        switch mode {
        case .banner:
            guard let banner = model.banner else { return }
            model.dismissBanner()
            if let bundle = banner.openBundle {
                activateApp(bundleID: bundle)
            } else {
                model.expand(tab: banner.tab)
            }
        case .compact, .split, .idle:
            model.expand()
        case .expanded:
            break
        }
    }
}

/// The second activity in split mode: a glass capsule, or a small notch-shaped
/// tab without glass.
private struct SplitBubble: View {
    @EnvironmentObject private var model: NotchModel
    var activity: Activity

    var body: some View {
        Group {
            if DisplayOptions.usesGlass {
                content
                    .padding(.leading, 3)
                    .padding(.trailing, 10)
                    .frame(width: NotchTheme.GlassPiece.bubble.width, height: NotchTheme.GlassPiece.bubble.height)
                    .notchGlass(in: Capsule())
                    .contentShape(Capsule())
            } else {
                let metrics = model.metrics(for: .split)
                let shape = NotchShape(ear: metrics.ear, bottom: metrics.bottom)
                content
                    .padding(.horizontal, 6)
                    .frame(width: NotchLayout.splitWing, height: metrics.size.height)
                    .padding(.horizontal, metrics.ear)
                    .background(shape.fill(NotchTheme.notch))
                    .contentShape(shape)
            }
        }
        .onTapGesture { model.expand(tab: activity.tab) }
    }

    private var content: some View {
        CompactView(activity: activity, slot: .bubble)
            .id(activity.id)
            .transition(.notchContent)
    }
}
