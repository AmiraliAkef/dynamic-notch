import SwiftUI

/// Where a compact activity is drawn.
enum CompactSlot: Equatable {
    /// Both sides of the camera.
    case around(notchWidth: CGFloat)
    /// Split mode's left wing, attached to the notch.
    case wing
    /// Split mode's second piece, which pads itself.
    case bubble
}

/// Symbol left, value right, in any slot.
struct CompactLayout<Leading: View, Trailing: View>: View {
    var slot: CompactSlot
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        switch slot {
        case .around(let notchWidth):
            HStack(spacing: 0) {
                leading
                    .padding(.leading, NotchTheme.Space.s)
                    .frame(width: NotchLayout.compactWing, alignment: .leading)
                Color.clear.frame(width: notchWidth)
                trailing
                    .padding(.trailing, NotchTheme.Space.s)
                    .frame(width: NotchLayout.compactWing, alignment: .trailing)
            }
        case .wing, .bubble:
            HStack(spacing: 4) {
                leading
                Spacer(minLength: 0)
                trailing
            }
            .padding(.horizontal, slot == .wing ? 6 : 0)
        }
    }
}

struct CompactView: View {
    var activity: Activity
    var slot: CompactSlot

    var body: some View {
        Group {
            switch activity.source {
            case .media: MediaCompact(slot: slot)
            case .timer(let id): TimerCompact(id: id, slot: slot)
            case .stopwatch: StopwatchCompact(slot: slot)
            case .clockTimer(let id): ClockTimerCompact(id: id, slot: slot)
            case .claude(let id): ClaudeCompact(id: id, slot: slot)
            case .terminal(let id): TerminalCompact(id: id, slot: slot)
            }
        }
        .accessibilityAddTraits(.isButton)
    }
}

/// Time in a compact slot; shrinks when it has hours.
private struct CompactTime: View {
    var text: String
    var color: Color = NotchTheme.textPrimary

    var body: some View {
        Text(text).font(NotchTheme.Fonts.value).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.7)
    }
}

/// The time left as a ring, with a clock-hand tick, or a pause symbol.
struct TimerRing: View {
    var remaining: Double
    var paused: Bool
    var size: CGFloat = 20

    var body: some View {
        NotchRing(progress: remaining, size: size, lineWidth: size * 0.125) {
            if paused {
                Image(systemName: "pause.fill").font(.system(size: size * 0.4, weight: .bold))
            } else {
                Capsule().frame(width: size * 0.1, height: size * 0.3).offset(y: -size * 0.1)
            }
        }
        .opacity(paused ? 0.55 : 1)
    }
}

private struct MediaCompact: View {
    var slot: CompactSlot
    @ObservedObject private var store = NowPlayingStore.shared

    var body: some View {
        // In the glass capsule the art follows the capsule's round end.
        let onGlass = slot == .bubble && DisplayOptions.usesGlass
        let size: CGFloat = onGlass ? 20 : 22
        CompactLayout(slot: slot) {
            Group {
                if let art = store.info.artwork {
                    Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "music.note").font(.system(size: 13, weight: .semibold))
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: onGlass ? size / 2 : NotchTheme.Radius.artSmall,
                                        style: .continuous))
        } trailing: {
            Waveform(playing: store.info.isPlaying, color: store.info.tint)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(store.info.isPlaying ? "Playing" : "Paused"), \(store.info.title)")
    }
}

private struct TimerCompact: View {
    var id: UUID
    var slot: CompactSlot
    @ObservedObject private var store = TimerStore.shared

    var body: some View {
        if let timer = store.timers.first(where: { $0.id == id }) {
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                let time = timer.isRinging ? "0:00" : formatClock(timer.remaining(at: context.date))
                let state = timer.isRinging ? "done" : "\(time) left\(timer.isPaused ? ", paused" : "")"
                CompactLayout(slot: slot) {
                    if timer.isRinging {
                        Image(systemName: "bell.fill").font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(NotchTheme.attention)
                    } else {
                        TimerRing(remaining: 1 - timer.progress(at: context.date), paused: timer.isPaused)
                    }
                } trailing: {
                    CompactTime(text: time, color: timer.isRinging ? NotchTheme.attention
                                    : .white.opacity(timer.isPaused ? 0.55 : 1))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(timer.label ?? "Timer"), \(state)")
            }
        }
    }
}

private struct StopwatchCompact: View {
    var slot: CompactSlot
    @ObservedObject private var store = TimerStore.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let time = formatElapsed(store.stopwatch.elapsed(at: context.date))
            CompactLayout(slot: slot) {
                Image(systemName: "stopwatch").font(.system(size: 15, weight: .semibold))
            } trailing: {
                CompactTime(text: time, color: .white.opacity(store.stopwatch.isRunning ? 1 : 0.55))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Stopwatch, \(time)\(store.stopwatch.isRunning ? "" : ", paused")")
        }
    }
}

private struct ClockTimerCompact: View {
    var id: String
    var slot: CompactSlot
    @ObservedObject private var store = ClockTimerWatcher.shared

    var body: some View {
        if let timer = store.timers.first(where: { $0.id == id }) {
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                let time = formatClock(timer.remaining(at: context.date))
                CompactLayout(slot: slot) {
                    NotchRing(progress: 1 - timer.progress(at: context.date)) {
                        AppIcon(bundleID: "com.apple.clock", size: 13)
                    }
                    .opacity(timer.isPaused ? 0.55 : 1)
                } trailing: {
                    CompactTime(text: time, color: .white.opacity(timer.isPaused ? 0.55 : 1))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(timer.title ?? "Clock timer"), \(time) left\(timer.isPaused ? ", paused" : "")")
            }
        }
    }
}

private struct ClaudeCompact: View {
    var id: String
    var slot: CompactSlot
    @ObservedObject private var store = ClaudeStore.shared

    var body: some View {
        if let session = store.sessions.first(where: { $0.id == id }) {
            let waiting = session.state == .waiting
            CompactLayout(slot: slot) {
                ClaudeMark(working: session.state == .working).frame(width: 18, height: 18)
            } trailing: {
                if waiting {
                    ClaudeHand(style: .capsule)
                } else {
                    WorkingDots(color: NotchTheme.textPrimary)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(waiting ? "Claude needs you, \(session.project)"
                                        : "Claude is working, \(session.project)")
        }
    }
}

private struct TerminalCompact: View {
    var id: String
    var slot: CompactSlot
    @ObservedObject private var store = TerminalStore.shared

    var body: some View {
        if let command = store.sessions.first(where: { $0.id == id })?.current {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let time = formatElapsed(context.date.timeIntervalSince(command.start))
                CompactLayout(slot: slot) {
                    Image(systemName: "terminal").font(.system(size: 14, weight: .semibold))
                } trailing: {
                    CompactTime(text: time)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Running \(shortCommand(command.command)), \(time)")
            }
        }
    }
}
