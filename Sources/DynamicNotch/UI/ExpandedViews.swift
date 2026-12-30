import NotchShared
import SwiftUI

struct ExpandedView: View {
    @EnvironmentObject private var model: NotchModel
    @ObservedObject private var media = NowPlayingStore.shared
    @ObservedObject private var timers = TimerStore.shared
    @ObservedObject private var clock = ClockTimerWatcher.shared
    @ObservedObject private var claude = ClaudeStore.shared
    @ObservedObject private var terminal = TerminalStore.shared
    @ObservedObject private var permissions = PermissionStore.shared
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        let notch = model.geometry.notchSize
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(model.tabs) { tab in
                        TabButton(tab: tab, selected: model.selectedTab == tab,
                                  needsYou: tab == .claude && claude.isWaiting,
                                  working: tab == .claude && claude.isWorking && !claude.isWaiting) {
                            model.selectedTab = tab
                        }
                    }
                }
                .padding(.leading, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(width: notch.width)
                StatusCluster()
                    .padding(.trailing, NotchTheme.Space.l)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(height: notch.height)

            Group {
                if model.tabs.isEmpty {
                    EmptyState(symbol: "eye.slash", title: "Every activity is turned off",
                               subtitle: "Turn them on from the menu bar icon")
                } else {
                    switch model.selectedTab {
                    case .media: MediaExpanded()
                    case .timers: TimersExpanded()
                    case .claude: ClaudeExpanded()
                    case .terminal: TerminalExpanded()
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: model.panelContentHeight, alignment: .top)
            .padding(.horizontal, NotchTheme.Space.l)
            .padding(.top, NotchTheme.Space.m)
            .id(model.selectedTab)
            .transition(.notchContent)
            Spacer(minLength: 0)
        }
        .onChange(of: model.selectedTab.contentHeight, initial: true) { model.refreshPanelHeight() }
    }
}

extension NotchTab {
    /// How tall this tab's content wants to be right now.
    @MainActor var contentHeight: CGFloat {
        let empty: CGFloat = 80, emptyWithButton: CGFloat = 112
        switch self {
        case .media:
            let store = NowPlayingStore.shared
            return !store.isAvailable ? empty : store.info.hasContent ? 124 : emptyWithButton
        case .timers:
            let rows = TimersExpanded.count
            return rows > 1 ? max(124, NotchRowLayout.list(rows)) : 124
        case .claude:
            let sessions = ClaudeExpanded.ordered
            let needsUpdate = Installer.claudeHooksNeedUpdate
            guard let first = sessions.first else {
                return Installer.claudeHooksInstalled && !needsUpdate ? empty : emptyWithButton
            }
            let answering = ClaudeExpanded.request(for: first) != nil
            return NotchRowLayout.list(sessions.count + (needsUpdate ? 1 : 0))
                + (answering ? NotchRowLayout.answerHeight - NotchRowLayout.height : 0)
        case .terminal:
            let count = TerminalStore.shared.sessions.count
            guard count > 0 else { return Installer.shellHookInstalled ? empty : emptyWithButton }
            return NotchRowLayout.list(count)
        }
    }
}

/// A tab: its symbol, plus its name when selected.
private struct TabButton: View {
    var tab: NotchTab
    var selected: Bool
    var needsYou: Bool
    /// Claude is working and nothing waits for you: its mark is orange.
    var working: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Group {
                    if tab == .claude {
                        ClaudeMark(working: working, spins: false).frame(width: 14, height: 14)
                    } else {
                        Image(systemName: tab.symbol).font(.system(size: 12, weight: .semibold))
                    }
                }
                .frame(width: 16)
                if selected {
                    Text(tab.title).font(.system(size: 11, weight: .semibold)).fixedSize()
                }
            }
            .foregroundStyle(NotchTheme.textPrimary)
            // Dimmed as a whole: some symbols draw translucent colours as white.
            // Claude's mark less so, to still read as white or orange.
            .opacity(selected || working ? 1 : tab == .claude ? 0.85 : DisplayOptions.increaseContrast ? 0.8 : 0.64)
            .padding(.horizontal, selected ? 8 : 5)
            .frame(height: 24)
            .background(Capsule().fill(selected ? NotchTheme.fillSelected : hovering ? NotchTheme.fillQuiet : .clear))
            .overlay(alignment: .topTrailing) {
                if needsYou && !selected {
                    Circle().fill(NotchTheme.attention).frame(width: 8, height: 8)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(tab.title)
        .accessibilityLabel(needsYou ? "\(tab.title), needs you" : tab.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { hovering = $0 }
    }
}

/// Caffeinated mode toggle, battery and clock in the top-right corner.
private struct StatusCluster: View {
    @ObservedObject private var battery = BatteryMonitor.shared

    /// The menu bar's plain system font, for the percentage and the clock.
    static let font = Font.system(size: 12, weight: .medium).monospacedDigit()

    var body: some View {
        HStack(spacing: 7) {
            CaffeinateButton()
            if let state = battery.state {
                BatteryGlyph(state: state)
            }
            TimelineView(.everyMinute) { context in
                Text(context.date, format: .dateTime.hour().minute())
                    .font(Self.font)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }
}

/// The menu bar's battery: the percentage, then an outline with an inset fill
/// and, while plugged in, a bolt cut out of it.
private struct BatteryGlyph: View {
    var state: BatteryState
    private let shell = CGSize(width: 23, height: 11.5)
    private let inset: CGFloat = 2

    private var fill: Color {
        if state.onAC { return NotchTheme.power }
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return NotchTheme.lowPower }
        return state.percent <= 20 ? NotchTheme.problem : NotchTheme.textPrimary
    }

    var body: some View {
        let level = CGFloat(min(max(state.percent, 0), 100)) / 100
        HStack(spacing: 4) {
            Text("\(state.percent)%").font(StatusCluster.font).fixedSize()
            HStack(spacing: 1) {
                ZStack {
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .strokeBorder(.white.opacity(0.45), lineWidth: 1)
                    RoundedRectangle(cornerRadius: 1.8, style: .continuous)
                        .fill(fill)
                        // Never so narrow that a nearly empty battery looks empty.
                        .frame(width: max(2, (shell.width - 2 * inset) * level))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(inset)
                }
                .frame(width: shell.width, height: shell.height)
                // An overlay, so the bolt can reach past the outline without stretching it.
                .overlay {
                    if state.onAC {
                        ZStack {
                            bolt(size: 14.5).blendMode(.destinationOut)
                            bolt(size: 11)
                        }
                        .fixedSize()
                    }
                }
                .compositingGroup()
                UnevenRoundedRectangle(bottomTrailingRadius: 1.5, topTrailingRadius: 1.5)
                    .fill(.white.opacity(0.45))
                    .frame(width: 1.5, height: 4)
            }
        }
        .help(state.onAC ? "\(state.percent)% · Charging" : "\(state.percent)%")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Battery \(state.percent) percent\(state.onAC ? ", charging" : "")")
    }

    private func bolt(size: CGFloat) -> some View {
        Image(systemName: "bolt.fill").font(.system(size: size, weight: .bold))
    }
}

/// Keeps the Mac awake with the lid closed so agents keep working.
private struct CaffeinateButton: View {
    @ObservedObject private var caffeinate = CaffeinateController.shared
    @State private var hovering = false

    var body: some View {
        Button { caffeinate.toggle() } label: {
            Image(systemName: caffeinate.isOn ? "cup.and.saucer.fill" : "cup.and.saucer")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(caffeinate.isOn ? NotchTheme.textPrimary : NotchTheme.textSecondary)
                .frame(width: 24, height: 24)
                .background(Capsule().fill(caffeinate.isOn ? NotchTheme.fillSelected
                                               : hovering ? NotchTheme.fillQuiet : .clear))
                .contentShape(Capsule())
                .opacity(caffeinate.isBusy ? 0.5 : 1)
        }
        .buttonStyle(.plain)
        .disabled(caffeinate.isBusy)
        .help(caffeinate.isOn ? "Caffeinated: stays awake with the lid closed. Click to turn off."
                              : "Caffeinated mode: keep working with the lid closed")
        .accessibilityLabel("Caffeinated mode")
        .accessibilityValue(caffeinate.isOn ? "On" : "Off")
        .onHover { hovering = $0 }
    }
}

// MARK: - Media

struct MediaExpanded: View {
    @ObservedObject private var store = NowPlayingStore.shared

    var body: some View {
        let info = store.info
        if !store.isAvailable {
            EmptyState(symbol: "lock.fill", title: "Now Playing unavailable",
                       subtitle: "macOS blocked access to media info")
        } else if !info.hasContent {
            EmptyState(symbol: "music.note", title: "Nothing playing",
                       subtitle: "Play something in Music, Spotify or a browser") {
                Button("Open Music") { activateApp(bundleID: "com.apple.Music") }.buttonStyle(NotchPillStyle())
            }
        } else {
            HStack(spacing: NotchTheme.Space.xl) {
                Group {
                    if let art = info.artwork {
                        Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        ZStack {
                            NotchTheme.fillQuiet
                            Image(systemName: "music.note").font(.system(size: 34)).foregroundStyle(NotchTheme.textTertiary)
                        }
                    }
                }
                .frame(width: 124, height: 124)
                .clipShape(RoundedRectangle(cornerRadius: NotchTheme.Radius.row, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    // App icons have a transparent margin: 34 draws about 28.
                    AppIcon(bundleID: info.bundleID, size: 34)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(NotchTheme.notch).frame(width: 32, height: 32))
                        .offset(x: 9, y: 9)
                }
                .onTapGesture { activateApp(bundleID: info.bundleID) }
                .accessibilityElement()
                .accessibilityLabel("Open the app that's playing")
                .accessibilityAddTraits(.isButton)

                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(info.title).font(NotchTheme.Fonts.title)
                            Text(info.artist.isEmpty ? info.album : info.artist)
                                .font(NotchTheme.Fonts.body)
                                .foregroundStyle(NotchTheme.textSecondary)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 8)
                        Waveform(playing: info.isPlaying, color: info.tint, bars: 5)
                            .padding(.top, 9)
                            .accessibilityHidden(true)
                    }
                    Spacer(minLength: 4)
                    if info.duration > 0 {
                        ScrubBar(info: info)
                    }
                    HStack(spacing: 22) {
                        playback("backward.fill", "Previous", 34) { store.previous() }
                        playback(info.isPlaying ? "pause.fill" : "play.fill", info.isPlaying ? "Pause" : "Play", 44) {
                            store.togglePlayPause()
                        }
                        playback("forward.fill", "Next", 34) { store.next() }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                }
                // The buttons' frames are larger than their symbols, so they
                // reach a little into the bottom margin.
                .padding(.bottom, -6)
            }
        }
    }

    private func playback(_ symbol: String, _ label: String, _ size: CGFloat, action: @escaping () -> Void) -> some View {
        NotchRoundButton(symbol: symbol, label: label, size: size, plain: true, symbolScale: size > 40 ? 0.49 : 0.44, action: action)
    }
}

private struct ScrubBar: View {
    var info: NowPlaying
    @State private var dragValue: Double?
    @State private var hovering = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let elapsed = dragValue ?? info.elapsed(at: context.date)
            VStack(spacing: 3) {
                GeometryReader { geo in
                    let fraction = info.duration > 0 ? elapsed / info.duration : 0
                    ZStack(alignment: .leading) {
                        Capsule().fill(NotchTheme.track)
                        Capsule().fill(NotchTheme.textPrimary)
                            .frame(width: max(0, min(1, fraction)) * geo.size.width)
                    }
                    .frame(height: hovering || dragValue != nil ? 7 : 4)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            dragValue = max(0, min(1, value.location.x / geo.size.width)) * info.duration
                        }
                        .onEnded { _ in
                            if let target = dragValue { NowPlayingStore.shared.seek(to: target) }
                            dragValue = nil
                        })
                    .onHover { hovering = $0 }
                    .animation(.snappy(duration: 0.15), value: hovering)
                }
                .frame(height: 10)
                HStack {
                    Text(formatElapsed(elapsed))
                    Spacer()
                    Text("-" + formatElapsed(max(0, info.duration - elapsed)))
                }
                .font(NotchTheme.Fonts.caption.monospacedDigit())
                .foregroundStyle(NotchTheme.textSecondary)
            }
        }
    }
}

// MARK: - Timers

struct TimersExpanded: View {
    @ObservedObject private var store = TimerStore.shared
    @ObservedObject private var clock = ClockTimerWatcher.shared

    private static let presets: [(String, TimeInterval)] = [
        ("1m", 60), ("3m", 180), ("5m", 300), ("10m", 600),
        ("15m", 900), ("25m", 1500), ("45m", 2700), ("1h", 3600),
    ]

    /// Everything running: timers, Clock app timers and the stopwatch.
    static var count: Int {
        TimerStore.shared.timers.count + ClockTimerWatcher.shared.timers.count
            + (TimerStore.shared.stopwatch.isActive ? 1 : 0)
    }

    var body: some View {
        HStack(alignment: .top, spacing: NotchTheme.Space.xl) {
            running.frame(maxWidth: .infinity, maxHeight: .infinity)
            startColumn.frame(width: 186)
        }
    }

    @ViewBuilder private var running: some View {
        let count = Self.count
        if clock.needsAccess && count == 0 {
            EmptyState(symbol: "lock.fill", title: "Show Clock app timers here",
                       subtitle: "Give Dynamic Notch Full Disk Access\nso it can read them") {
                Button("Open Privacy Settings") { ClockTimerWatcher.openFullDiskAccessSettings() }
                    .buttonStyle(NotchPillStyle())
            }
        } else if count == 0 {
            EmptyState(symbol: "timer", title: "No timers", subtitle: "Pick a time, or run: notch timer 25m")
        } else if count == 1 {
            Group {
                if let timer = store.timers.first {
                    TimerHero(timer: timer)
                } else if let timer = clock.timers.first {
                    ClockTimerHero(timer: timer)
                } else {
                    StopwatchHero(stopwatch: store.stopwatch)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.leading, 4)
        } else {
            NotchList(contentHeight: NotchRowLayout.list(count)) {
                ForEach(store.timers.filter(\.isRinging)) { TimerRow(timer: $0) }
                ForEach(store.timers.filter { !$0.isRinging }) { TimerRow(timer: $0) }
                ForEach(clock.timers) { ClockTimerRow(timer: $0) }
                if store.stopwatch.isActive { StopwatchRow(stopwatch: store.stopwatch) }
            }
        }
    }

    private var startColumn: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Start a timer").font(NotchTheme.Fonts.caption).foregroundStyle(NotchTheme.textSecondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 7) {
                ForEach(Self.presets, id: \.0) { preset in
                    Button(preset.0) { store.start(duration: preset.1) }
                        .buttonStyle(NotchPillStyle(horizontalPadding: 2, fills: true))
                        .accessibilityLabel("Start a \(preset.0) timer")
                }
            }
            Button { store.stopwatch.isRunning ? store.stopStopwatch() : store.startStopwatch() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "stopwatch")
                    Text(store.stopwatch.isRunning ? "Stop stopwatch" : "Stopwatch")
                }
            }
            .buttonStyle(NotchPillStyle(fills: true))
        }
    }
}

/// The only timer: a large ring with the time inside, then its name and buttons.
private struct TimerHeroLayout<Controls: View>: View {
    var progress: Double
    var time: String
    var color: Color = NotchTheme.textPrimary
    var title: String
    var subtitle: String
    @ViewBuilder var controls: Controls

    var body: some View {
        HStack(spacing: 18) {
            NotchRing(progress: progress, size: 112, lineWidth: 5, tint: color) {
                Text(time).font(NotchTheme.Fonts.timeLarge).foregroundStyle(color)
                    .lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 12)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(NotchTheme.Fonts.title)
                Text(subtitle).font(NotchTheme.Fonts.body).foregroundStyle(NotchTheme.textSecondary)
                HStack(spacing: 8) { controls }.padding(.top, 10)
            }
            .lineLimit(1)
        }
    }
}

private struct TimerHero: View {
    var timer: NotchTimer

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            let kind = "\(formatDuration(timer.duration)) timer"
            TimerHeroLayout(progress: timer.isRinging ? 1 : 1 - timer.progress(at: context.date),
                            time: timer.isRinging ? "0:00" : formatClock(timer.remaining(at: context.date)),
                            color: timer.isRinging ? NotchTheme.attention : .white.opacity(timer.isPaused ? 0.55 : 1),
                            title: timer.label ?? kind,
                            subtitle: timer.isRinging ? "Done" : timer.isPaused ? "Paused" : timer.label == nil ? "Running" : kind) {
                TimerControls(timer: timer)
            }
        }
    }
}

private struct ClockTimerHero: View {
    var timer: ClockTimer

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            TimerHeroLayout(progress: 1 - timer.progress(at: context.date),
                            time: formatClock(timer.remaining(at: context.date)),
                            color: .white.opacity(timer.isPaused ? 0.55 : 1),
                            title: timer.title ?? "Timer",
                            subtitle: timer.isPaused ? "In Clock, paused" : "In Clock") {
                OpenClockButton()
            }
        }
    }
}

private struct StopwatchHero: View {
    var stopwatch: Stopwatch

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { context in
            TimerHeroLayout(progress: 0, time: formatTenths(stopwatch.elapsed(at: context.date)),
                            color: .white.opacity(stopwatch.isRunning ? 1 : 0.55),
                            title: "Stopwatch", subtitle: stopwatch.isRunning ? "Running" : "Paused") {
                StopwatchControls(stopwatch: stopwatch)
            }
        }
    }
}

private struct TimerControls: View {
    var timer: NotchTimer

    var body: some View {
        if timer.isRinging {
            Button("Stop") { TimerStore.shared.cancel(timer.id) }.buttonStyle(NotchPillStyle(kind: .solid))
        } else {
            NotchRoundButton(symbol: timer.isPaused ? "play.fill" : "pause.fill",
                             label: timer.isPaused ? "Resume" : "Pause") { TimerStore.shared.togglePause(timer.id) }
            NotchRoundButton(symbol: "xmark", label: "Cancel timer") { TimerStore.shared.cancel(timer.id) }
        }
    }
}

private struct StopwatchControls: View {
    var stopwatch: Stopwatch

    var body: some View {
        NotchRoundButton(symbol: stopwatch.isRunning ? "pause.fill" : "play.fill",
                         label: stopwatch.isRunning ? "Pause" : "Resume") {
            stopwatch.isRunning ? TimerStore.shared.stopStopwatch() : TimerStore.shared.startStopwatch()
        }
        NotchRoundButton(symbol: "xmark", label: "Reset stopwatch") { TimerStore.shared.resetStopwatch() }
    }
}

private struct OpenClockButton: View {
    var body: some View {
        Button("Open Clock") { activateApp(bundleID: "com.apple.clock") }.buttonStyle(NotchPillStyle())
    }
}

/// A timer row's text: the time large, its name below.
private struct TimerRowTitle: View {
    var time: String
    var name: String
    var bright = false

    var body: some View {
        VStack(alignment: .leading, spacing: -1) {
            Text(time).font(NotchTheme.Fonts.timeLarge)
            Text(name).font(NotchTheme.Fonts.caption)
                .foregroundStyle(bright ? NotchTheme.textPrimary : NotchTheme.textSecondary)
        }
    }
}

private struct TimerRow: View {
    var timer: NotchTimer

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            let name = timer.label ?? "\(formatDuration(timer.duration)) timer"
            NotchRow(isWaiting: timer.isRinging) {
                if timer.isRinging {
                    Image(systemName: "bell.fill").font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(NotchTheme.attention)
                } else {
                    TimerRing(remaining: 1 - timer.progress(at: context.date), paused: timer.isPaused, size: 26)
                }
            } title: {
                TimerRowTitle(time: timer.isRinging ? "0:00" : formatClock(timer.remaining(at: context.date)),
                              name: timer.isPaused ? "\(name), paused" : name, bright: timer.isRinging)
            } trailing: {
                TimerControls(timer: timer)
            } footer: {}
        }
    }
}

private struct ClockTimerRow: View {
    var timer: ClockTimer

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            NotchRow {
                NotchRing(progress: 1 - timer.progress(at: context.date), size: 26, lineWidth: 3) {
                    AppIcon(bundleID: "com.apple.clock", size: 16)
                }
                .opacity(timer.isPaused ? 0.55 : 1)
            } title: {
                TimerRowTitle(time: formatClock(timer.remaining(at: context.date)),
                              name: "\(timer.title ?? "Timer"), in Clock\(timer.isPaused ? ", paused" : "")")
            } trailing: {
                OpenClockButton()
            } footer: {}
        }
    }
}

private struct StopwatchRow: View {
    var stopwatch: Stopwatch

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { context in
            NotchRow {
                Image(systemName: "stopwatch").font(.system(size: 20, weight: .medium))
            } title: {
                TimerRowTitle(time: formatTenths(stopwatch.elapsed(at: context.date)),
                              name: stopwatch.isRunning ? "Stopwatch" : "Stopwatch, paused")
            } trailing: {
                StopwatchControls(stopwatch: stopwatch)
            } footer: {}
        }
    }
}

/// "4:07.3"
private func formatTenths(_ elapsed: TimeInterval) -> String {
    formatElapsed(elapsed) + ".\(Int(elapsed * 10) % 10)"
}

// MARK: - Claude

struct ClaudeExpanded: View {
    /// Redraws after the hooks are updated, which shows a banner.
    @EnvironmentObject private var model: NotchModel
    @ObservedObject private var store = ClaudeStore.shared
    @ObservedObject private var permissions = PermissionStore.shared

    var body: some View {
        let sessions = Self.ordered
        let needsUpdate = Installer.claudeHooksNeedUpdate
        if sessions.isEmpty {
            if needsUpdate {
                EmptyState(symbol: nil, title: "No Claude Code sessions",
                           subtitle: "Update the hooks to answer Claude and see its subagents") {
                    updateButton
                }
            } else if Installer.claudeHooksInstalled {
                EmptyState(symbol: nil, title: "No Claude Code sessions", subtitle: "Start claude in a terminal")
            } else {
                EmptyState(symbol: nil, title: "No Claude Code sessions",
                           subtitle: "Install the hooks to see Claude here") {
                    Button("Install Claude Code hooks") { Installer.installClaudeHooks() }.buttonStyle(NotchPillStyle())
                }
            }
        } else {
            NotchList(contentHeight: NotchTab.claude.contentHeight) {
                // Below a session that's waiting, which comes first.
                let updateFirst = sessions.first?.state != .waiting
                if needsUpdate && updateFirst { updateRow }
                ForEach(sessions) { session in
                    // Only the session waiting longest has buttons.
                    let first = session.id == sessions.first?.id
                    ClaudeRow(session: session, request: first ? Self.request(for: session) : nil,
                              showsOpen: first && session.state == .waiting)
                }
                if needsUpdate && !updateFirst { updateRow }
            }
        }
    }

    private var updateButton: some View {
        Button("Update hooks") { Installer.installClaudeHooks() }.buttonStyle(NotchPillStyle(kind: .solid))
    }

    private var updateRow: some View {
        NotchRow {
            Image(systemName: "arrow.down.circle").font(.system(size: 17, weight: .medium)).accessibilityHidden(true)
        } title: {
            Text("Claude Code hooks are out of date").font(NotchTheme.Fonts.headline)
            Text("Update them to answer Claude and see its subagents")
                .font(NotchTheme.Fonts.caption).foregroundStyle(NotchTheme.textSecondary)
        } trailing: {
            updateButton
        } footer: {}
    }

    /// Waiting (longest first), then working, then idle (newest first).
    static var ordered: [ClaudeSession] {
        let asked = PermissionStore.shared.requests.map(\.session)
        func rank(_ s: ClaudeSession) -> Int {
            switch s.state {
            case .waiting: asked.firstIndex(of: s.id) ?? 1000
            case .working: 2000
            case .idle: 3000
            }
        }
        return ClaudeStore.shared.sessions.sorted { a, b in
            if rank(a) != rank(b) { return rank(a) < rank(b) }
            return a.state == .waiting ? a.lastEvent < b.lastEvent : a.lastEvent > b.lastEvent
        }
    }

    /// The request to answer in this session's row, if it can be answered here.
    static func request(for session: ClaudeSession) -> PermissionPrompt? {
        guard session.state == .waiting else { return nil }
        return PermissionStore.shared.notchRequests.first { $0.session == session.id }?.prompt
    }
}

/// "web-app" and the icon of the app it runs in, with a status below.
private struct SessionTitle: View {
    var name: String
    var hostBundle: String?
    var status: Text
    var bright = false

    var body: some View {
        HStack(spacing: 6) {
            Text(name).font(NotchTheme.Fonts.headline)
            AppIcon(bundleID: hostBundle, size: 16).accessibilityHidden(true)
        }
        .frame(height: 16)
        status.font(NotchTheme.Fonts.caption)
            .foregroundStyle(bright ? NotchTheme.textPrimary : NotchTheme.textSecondary)
    }
}

private struct ClaudeRow: View {
    var session: ClaudeSession
    var request: PermissionPrompt?
    var showsOpen: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            NotchRow(isWaiting: session.state == .waiting,
                     height: request == nil ? NotchRowLayout.height : NotchRowLayout.answerHeight) {
                if session.state == .waiting {
                    ClaudeHand(style: .disc, size: 28)
                } else {
                    ClaudeMark(working: session.state == .working)
                        .frame(width: 20, height: 20)
                }
            } title: {
                SessionTitle(name: session.project, hostBundle: session.hostBundle,
                             status: Text(status(at: context.date)), bright: session.state == .waiting)
            } trailing: {
                switch session.state {
                case .working:
                    WorkingDots(color: NotchTheme.textPrimary).accessibilityHidden(true)
                case .waiting:
                    if showsOpen && request == nil {
                        Button("Open") { ClaudeStore.shared.open(session) }
                            .buttonStyle(NotchPillStyle(kind: .attention))
                    }
                case .idle:
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(NotchTheme.textTertiary).accessibilityHidden(true)
                }
            } footer: {
                if let request {
                    AnswerControls(prompt: request, height: 28)
                }
            }
            .onTapGesture { ClaudeStore.shared.open(session) }
            .contextMenu {
                Button("Forget session") { ClaudeStore.shared.forget(session) }
            }
        }
    }

    private func status(at date: Date) -> String {
        let since = date.timeIntervalSince(session.since)
        switch session.state {
        case .working:
            return [session.detail ?? "Working", session.subagentSummary, formatElapsed(since)]
                .compactMap { $0 }.joined(separator: " · ")
        case .waiting:
            return session.detail ?? "Needs your input"
        case .idle:
            let ago = since < 60 ? "just now" : "\(formatDuration(since - since.truncatingRemainder(dividingBy: 60))) ago"
            if let turn = session.lastTurn { return "Done in \(formatDuration(turn)) · \(ago)" }
            return "Idle"
        }
    }
}

// MARK: - Terminal

struct TerminalExpanded: View {
    @ObservedObject private var store = TerminalStore.shared

    var body: some View {
        if store.sessions.isEmpty {
            if Installer.shellHookInstalled {
                EmptyState(symbol: "terminal", title: "No terminal sessions", subtitle: "Open zsh sessions show up here")
            } else {
                EmptyState(symbol: "terminal", title: "No terminal sessions",
                           subtitle: "Add the zsh integration to see commands here") {
                    Button("Install zsh integration") { Installer.installShellHook() }.buttonStyle(NotchPillStyle())
                }
            }
        } else {
            NotchList(contentHeight: NotchRowLayout.list(store.sessions.count)) {
                ForEach(store.orderedSessions) { TerminalRow(session: $0) }
            }
        }
    }
}

private struct TerminalRow: View {
    var session: TerminalSession
    @State private var confirmingQuit = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            NotchRow {
                if session.current != nil {
                    Spinner().frame(width: 16, height: 16)
                } else {
                    Image(systemName: "terminal").font(.system(size: 15, weight: .medium))
                        .foregroundStyle(NotchTheme.textTertiary)
                }
            } title: {
                SessionTitle(name: session.title, hostBundle: session.hostBundle, status: status(at: context.date))
            } trailing: {
                Text(formatElapsed(context.date.timeIntervalSince(session.start)))
                    .font(NotchTheme.Fonts.value.weight(.medium))
                    .foregroundStyle(NotchTheme.textSecondary)
                    .accessibilityLabel("Open for \(formatElapsed(context.date.timeIntervalSince(session.start)))")
                if confirmingQuit {
                    Button("Quit") { TerminalStore.shared.quit(session) }.buttonStyle(NotchPillStyle(kind: .solid))
                } else {
                    NotchRoundButton(symbol: "xmark", label: "Quit this session", size: 24) { confirmingQuit = true }
                }
            } footer: {}
            .onTapGesture { TerminalStore.shared.open(session) }
            .onHover { if !$0 { confirmingQuit = false } }
            .contextMenu {
                Button("Quit session") { TerminalStore.shared.quit(session) }
            }
        }
    }

    private func status(at date: Date) -> Text {
        if let current = session.current {
            return Text(shortCommand(current.command)).font(NotchTheme.Fonts.command)
                + Text(" · \(formatElapsed(date.timeIntervalSince(current.start)))")
        }
        let count = session.commandCount
        return Text(count == 0 ? "Idle" : "Idle · \(count) command\(count == 1 ? "" : "s")")
    }
}

// MARK: - Empty state

struct EmptyState<Accessory: View>: View {
    var symbol: String?
    var title: String
    var subtitle: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        VStack(spacing: 2) {
            Group {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 20))
                } else {
                    ClaudeMark().frame(width: 22, height: 22)
                }
            }
            .opacity(symbol == nil ? 1 : 0.5)
            .frame(height: 24)
            .padding(.bottom, 4)
            Text(title).font(NotchTheme.Fonts.headline)
            Text(subtitle).font(NotchTheme.Fonts.caption).foregroundStyle(NotchTheme.textSecondary)
                .multilineTextAlignment(.center)
            accessory.padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension EmptyState where Accessory == EmptyView {
    init(symbol: String?, title: String, subtitle: String) {
        self.init(symbol: symbol, title: title, subtitle: subtitle) { EmptyView() }
    }
}
