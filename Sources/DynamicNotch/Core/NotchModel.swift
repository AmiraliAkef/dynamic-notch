import AppKit
import SwiftUI

enum NotchMode: Equatable {
    case idle, compact, split, banner, expanded
}

/// Central state: which activities exist, which banner is up, and whether the
/// notch is expanded. Sources call `upsert`/`remove`/`show(banner:)`.
@MainActor
final class NotchModel: ObservableObject {
    static let shared = NotchModel()

    @Published private(set) var activities: [Activity] = []
    @Published private(set) var banner: Banner?
    @Published private(set) var isExpanded = false
    @Published var isHovering = false
    @Published var selectedTab: NotchTab = .media {
        didSet {
            motion = NotchTheme.Motion.reshape
            refreshPanelHeight()
        }
    }
    @Published var geometry = NotchGeometry.fallback
    /// Bumped to shake the notch sideways: something went wrong.
    @Published var shakeCount = 0
    /// Bumped to nudge it downwards: something is waiting for you.
    @Published var nudgeCount = 0
    /// Whether Claude's glass answer tray is out. It leaves before the notch moves.
    @Published private(set) var trayShown = false
    /// Height of the open tab's content; the panel is as tall as it needs to be.
    @Published private(set) var panelContentHeight = NotchLayout.minContent
    /// Bumped when an accessibility display setting changes.
    @Published private(set) var displayOptionsVersion = 0
    /// How the shape should move for the change being made now.
    private(set) var motion = NotchTheme.Motion.reshape

    private var bannerQueue: [Banner] = []
    private var bannerTask: Task<Void, Never>?
    private var dismissing: UUID?

    private init() {
        DisplayOptions.refresh()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                DisplayOptions.refresh()
                let model = NotchModel.shared
                model.trayShown = model.banner?.ask != nil && DisplayOptions.usesGlass
                model.displayOptionsVersion += 1
            }
        }
    }

    var primary: Activity? { activities.first }
    /// The second activity, shown in its own bubble on the right in split mode.
    var secondary: Activity? { activities.count > 1 ? activities[1] : nil }

    var mode: NotchMode {
        if isExpanded { return .expanded }
        if banner != nil { return .banner }
        if secondary != nil, Settings.shared.bool(Settings.Key.splitActivities) { return .split }
        if primary != nil { return .compact }
        return .idle
    }

    // MARK: Activities

    func upsert(_ activity: Activity) {
        if let index = activities.firstIndex(where: { $0.id == activity.id }) {
            guard activities[index] != activity else { return }
            activities[index] = activity
        } else {
            activities.append(activity)
        }
        activities.sort { $0.priority > $1.priority }
    }

    func remove(_ source: Activity.Source) {
        activities.removeAll { $0.source == source }
    }

    func removeAll(where predicate: (Activity.Source) -> Bool) {
        activities.removeAll { predicate($0.source) }
    }

    // MARK: Banners

    func show(_ banner: Banner) {
        guard Settings.shared.bannersEnabled else { return }
        // Drop exact repeats of a banner that is already showing or queued.
        let isDuplicate: (Banner) -> Bool = {
            $0.key == banner.key && $0.title == banner.title && $0.subtitle == banner.subtitle && $0.trailing == banner.trailing
        }
        if let current = self.banner, isDuplicate(current) { return }
        if bannerQueue.contains(where: isDuplicate) { return }
        if self.banner == nil {
            present(banner)
        } else {
            bannerQueue.append(banner)
        }
    }

    func dismissBanner() {
        guard let banner, dismissing != banner.id else { return }
        bannerTask?.cancel()
        guard trayShown, !isExpanded else { return finishDismissing() }
        // The glass goes back behind the notch first.
        trayShown = false
        dismissing = banner.id
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            if self.banner?.id == banner.id { self.finishDismissing() }
        }
    }

    private func finishDismissing() {
        motion = NotchTheme.Motion.reshape
        dismissing = nil
        trayShown = false
        banner = nil
        guard !bannerQueue.isEmpty else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            // It may have been withdrawn, or something else shown, meanwhile.
            guard self.banner == nil, !self.bannerQueue.isEmpty else { return }
            self.present(self.bannerQueue.removeFirst())
        }
    }

    /// Shows `banner`, or refreshes it in place if a banner with the same key
    /// is already up or queued (keeps its identity, so no re-animation).
    func update(_ banner: Banner) {
        guard let key = banner.key else { return show(banner) }
        if let current = self.banner, current.key == key {
            // Banner equality is by id, so compare the visible content.
            guard current.card != banner.card || current.title != banner.title
                    || current.subtitle != banner.subtitle else { return }
            var refreshed = banner
            refreshed.id = current.id
            self.banner = refreshed
            return
        }
        if let index = bannerQueue.firstIndex(where: { $0.key == key }) {
            bannerQueue[index] = banner
            return
        }
        show(banner)
    }

    func hasBanner(key: String) -> Bool {
        banner?.key == key || bannerQueue.contains { $0.key == key }
    }

    /// Removes a banner (shown or queued) by its key.
    func dismissBanners(key: String) {
        bannerQueue.removeAll { $0.key == key }
        if banner?.key == key { dismissBanner() }
    }

    /// Removes a banner (shown or queued) by its action id — e.g. when a
    /// ringing timer is stopped from somewhere else.
    func dismissBanners(actionID: String) {
        bannerQueue.removeAll { $0.action?.id == actionID }
        if banner?.action?.id == actionID { dismissBanner() }
    }

    private func present(_ banner: Banner) {
        motion = NotchTheme.Motion.reshape
        self.banner = banner
        trayShown = banner.ask != nil && DisplayOptions.usesGlass
        switch banner.attention {
        case .shake: shakeCount += 1
        case .nudge: nudgeCount += 1
        case nil: break
        }
        if banner.ask != nil || banner.action?.answersClaude == true {
            Self.announce([banner.title, banner.subtitle].compactMap { $0 }.joined(separator: ". "))
        }
        bannerTask?.cancel()
        bannerTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(banner.duration))
            guard !Task.isCancelled else { return }
            // Hold the banner while the user is looking at it.
            while self.isHovering, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
            }
            guard !Task.isCancelled else { return }
            self.dismissBanner()
        }
    }

    /// Tells VoiceOver right away.
    private static func announce(_ text: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text,
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Expansion

    /// Tabs in their fixed order; one is hidden only when its activity is off.
    var tabs: [NotchTab] { NotchTab.allCases.filter(\.isEnabled) }

    func expand(tab: NotchTab? = nil) {
        if let tab {
            selectedTab = tab
        } else if let primary {
            selectedTab = primary.tab
        } else if let bannerTab = banner?.tab {
            selectedTab = bannerTab
        }
        if !selectedTab.isEnabled, let first = tabs.first { selectedTab = first }
        refreshPanelHeight()
        motion = NotchTheme.Motion.open
        isExpanded = true
    }

    func collapse() {
        motion = NotchTheme.Motion.close
        isExpanded = false
    }

    /// Call when what the open tab shows has changed.
    func refreshPanelHeight() {
        let height = min(max(selectedTab.contentHeight, NotchLayout.minContent), NotchLayout.maxContent)
        if height != panelContentHeight { panelContentHeight = height }
    }

    // MARK: Sizes

    /// Horizontal offset of the main shape from the notch center. In split mode
    /// it grows to the left only.
    func mainOffset(for mode: NotchMode) -> CGFloat {
        mode == .split ? -NotchLayout.splitWing / 2 : 0
    }

    /// Center of the second activity's bubble, relative to the notch center.
    var bubbleOffset: CGFloat {
        let ear = metrics(for: .split).ear
        // The black bubble has ears of its own, so it sits one ear further out.
        return geometry.notchSize.width / 2 + ear + NotchTheme.GlassPiece.bubbleGap
            + NotchLayout.splitWing / 2 + (DisplayOptions.usesGlass ? 0 : ear)
    }

    /// The area the pointer counts as "on the notch": x relative to the notch
    /// center, y down from the top of the screen. Covers the glass pieces and
    /// the gaps between them and the notch.
    func hotArea(for mode: NotchMode) -> CGRect {
        let metrics = metrics(for: mode)
        let half = metrics.size.width / 2 + metrics.ear
        var minX = mainOffset(for: mode) - half, maxX = mainOffset(for: mode) + half
        var height = metrics.size.height
        if mode == .split {
            maxX = bubbleOffset + NotchLayout.splitWing / 2 + (DisplayOptions.usesGlass ? 0 : metrics.ear)
        }
        if mode == .banner, trayShown {
            let tray = NotchTheme.GlassPiece.tray
            minX = min(minX, -tray.width / 2)
            maxX = max(maxX, tray.width / 2)
            height += NotchTheme.GlassPiece.trayGap + tray.height
        }
        return CGRect(x: minX, y: 0, width: maxX - minX, height: height)
    }

    /// Size and corners of the black shape. The wings and gaps are fixed; the
    /// notch itself differs between Macs.
    func metrics(for mode: NotchMode) -> NotchMetrics {
        let notch = geometry.notchSize
        let compactWidth = notch.width + 2 * NotchLayout.compactWing
        switch mode {
        case .idle:
            return NotchMetrics(size: notch, ear: 6, bottom: 10)
        case .compact:
            return NotchMetrics(size: CGSize(width: compactWidth, height: notch.height), ear: 6, bottom: 12)
        case .split:
            // Only the left wing; the right side is the separate bubble.
            return NotchMetrics(size: CGSize(width: notch.width + NotchLayout.splitWing, height: notch.height),
                                ear: 6, bottom: 12)
        case .banner:
            let tall = banner?.card != nil || (banner?.ask != nil && !DisplayOptions.usesGlass)
            let extra = tall ? NotchLayout.cardExtra : NotchLayout.bannerExtra
            return NotchMetrics(size: CGSize(width: max(compactWidth, NotchLayout.bannerWidth),
                                             height: notch.height + extra), ear: 10, bottom: 22)
        case .expanded:
            let chrome = NotchTheme.Space.m + NotchTheme.Space.l
            return NotchMetrics(size: CGSize(width: max(notch.width + 2 * NotchLayout.panelWing, NotchLayout.panelWidth),
                                             height: notch.height + panelContentHeight + chrome), ear: 14, bottom: 30)
        }
    }
}

enum NotchLayout {
    static let compactWing: CGFloat = 52
    /// Width of one activity in split mode (left wing or right bubble).
    static let splitWing: CGFloat = 76
    static let bannerWidth: CGFloat = 400
    static let bannerExtra: CGFloat = 50
    /// Extra height for device cards, and for Claude's question without glass.
    static let cardExtra: CGFloat = 104
    static let panelWidth: CGFloat = 540
    /// Room the tabs and the status icons need beside the camera.
    static let panelWing: CGFloat = 175
    /// Limits of the open tab's content height; taller lists scroll.
    static let minContent: CGFloat = 80
    static let maxContent: CGFloat = 212
    /// The window is a fixed transparent box; the shape animates inside it.
    static let windowSize = CGSize(width: 760, height: 320)
}
