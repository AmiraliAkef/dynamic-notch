import SwiftUI

struct BannerView: View {
    var banner: Banner
    var notchHeight: CGFloat

    var body: some View {
        if let prompt = banner.ask {
            ClaudeNeedsYou(banner: banner, prompt: prompt, notchHeight: notchHeight)
        } else if let card = banner.card {
            DeviceCardView(banner: banner, card: card, notchHeight: notchHeight)
        } else {
            row
        }
    }

    private var row: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: notchHeight)
            HStack(spacing: NotchTheme.Space.m) {
                BannerIconView(icon: banner.icon, tint: banner.tint, size: 30)
                    .accessibilityHidden(true)
                BannerText(title: banner.title, subtitle: banner.subtitle)
                Spacer(minLength: 8)
                if let action = banner.action {
                    Button(action.title) { MessageRouter.performBannerAction(action.id) }
                        .buttonStyle(NotchPillStyle(kind: action.answersClaude ? .attention : .solid))
                } else if let trailing = banner.trailing {
                    Text(trailing).font(NotchTheme.Fonts.value.weight(.medium)).foregroundStyle(NotchTheme.textSecondary)
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, NotchTheme.Space.l)
            // Sits slightly above the middle of the space below the camera.
            .padding(.bottom, 4)
            .frame(maxHeight: .infinity)
        }
        .accessibilityElement(children: banner.action == nil ? .combine : .contain)
    }
}

struct BannerText: View {
    var title: String
    var subtitle: String?
    var titleFont = NotchTheme.Fonts.headline

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(titleFont)
            if let subtitle {
                Text(subtitle).font(NotchTheme.Fonts.caption).foregroundStyle(NotchTheme.textSecondary)
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

/// The tall banner for a device that just connected (or the Mac's charger):
/// a large product image next to the name and one battery ring per part.
struct DeviceCardView: View {
    var banner: Banner
    var card: Banner.Card
    var notchHeight: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: notchHeight)
            HStack(spacing: 18) {
                DeviceImageView(icon: card.image, size: 84)
                    .offset(y: -card.imageLift)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    BannerText(title: banner.title, subtitle: banner.subtitle, titleFont: NotchTheme.Fonts.title)
                    if !card.gauges.isEmpty {
                        HStack(spacing: 18) {
                            ForEach(Array(card.gauges.enumerated()), id: \.offset) { _, gauge in
                                BatteryGauge(gauge: gauge)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, NotchTheme.Space.l)
            .padding(.bottom, 6)
            .frame(maxHeight: .infinity)
        }
        .accessibilityElement(children: .combine)
    }
}
