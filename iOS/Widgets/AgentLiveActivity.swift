import ActivityKit
import SwiftUI
import WidgetKit

@main
struct DynamicNotchWidgets: WidgetBundle {
    var body: some Widget {
        AgentLiveActivity()
    }
}

/// Lock Screen banner + Dynamic Island, one activity for all agents. Claude's
/// mark is orange while working and white when idle or done; a black hand on
/// solid orange means Claude needs you.
struct AgentLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivityAttributes.self) { context in
            LockScreenView(state: context.state, isStale: context.isStale)
                .padding(14)
                .widgetURL(context.state.answerablePrompt(isStale: context.isStale)?.url)
        } dynamicIsland: { context in
            let state = context.state
            let phase = AgentPhase(state, isStale: context.isStale)
            let prompt = state.answerablePrompt(isStale: context.isStale)
            let isWorking = state.isWorking(phase)
            let opacity = phase == .offline ? 0.5 : 1
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 7) {
                        ClaudeMark(size: 18, isWorking: isWorking).opacity(opacity)
                        Text(headline(state, phase: phase))
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                    }
                    .frame(height: 30)
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    MacStatus(status: state.status, isOffline: phase == .offline, buttonSize: 30)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Group {
                        if let prompt {
                            // The Dynamic Island only expands on an unlocked iPhone.
                            RequestSummary(prompt: prompt, more: state.morePrompts, showsCommand: true,
                                           handSize: 30, buttonHeight: 40)
                        } else {
                            AgentList(state: state, limit: 3)
                        }
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                ClaudeMark(size: 20, isWorking: isWorking).opacity(opacity).padding(.leading, 2)
            } compactTrailing: {
                CompactTrailing(phase: phase, busy: state.status.busyCount)
            } minimal: {
                if phase == .waiting {
                    HandBadge(size: 24)
                } else {
                    ClaudeMark(size: 18, isWorking: isWorking).opacity(opacity)
                }
            }
            .keylineTint(phase == .waiting ? PhoneTheme.attention : nil)
            .widgetURL(prompt?.url)
        }
    }

    private func headline(_ state: AgentActivityAttributes.ContentState, phase: AgentPhase) -> String {
        let working = state.status.workingCount
        switch phase {
        case .offline: return "Out of range"
        case .waiting: return working > 0 ? "\(working) working" : "Needs you"
        case .working: return "\(working) working"
        case .idle: return "All done"
        }
    }
}

private struct CompactTrailing: View {
    var phase: AgentPhase
    var busy: Int

    var body: some View {
        switch phase {
        case .waiting:
            HandBadge(isCapsule: true)
        case .working:
            Text("\(busy)")
                .font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
                .accessibilityLabel(busy == 1 ? "1 agent working" : "\(busy) agents working")
        case .idle:
            Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold)).accessibilityLabel("All done")
        case .offline:
            Image(systemName: "wifi.slash").font(.system(size: 14, weight: .semibold))
                .opacity(0.5).accessibilityLabel("Mac out of range")
        }
    }
}

private struct LockScreenView: View {
    var state: AgentActivityAttributes.ContentState
    var isStale: Bool

    var body: some View {
        let phase = AgentPhase(state, isStale: isStale)
        if let prompt = state.answerablePrompt(isStale: isStale) {
            // Anyone can see a Lock Screen, and commands can hold passwords, so
            // it only says what kind of request this is.
            RequestSummary(prompt: prompt, more: state.morePrompts, showsCommand: false,
                           handSize: 36, buttonHeight: 44)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if phase == .waiting {
                        HandBadge(size: 30)
                    } else {
                        ClaudeMark(size: 20, isWorking: state.isWorking(phase)).opacity(phase == .offline ? 0.5 : 1)
                    }
                    Text(title(phase)).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 8)
                    MacStatus(status: state.status, isOffline: phase == .offline, buttonSize: 36)
                }
                if phase == .offline {
                    Text("Last update at \(state.updatedAt, style: .time). Move closer to your Mac.")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                } else {
                    AgentList(state: state, limit: 2)
                }
            }
        }
    }

    private func title(_ phase: AgentPhase) -> String {
        switch phase {
        case .offline: return "Mac out of range"
        case .waiting: return "\(state.waitingProject ?? "Claude") needs you"
        case .working: return state.status.busyCount == 1 ? "1 agent working" : "\(state.status.busyCount) agents working"
        case .idle: return "All done"
        }
    }
}

/// Who needs you and for what. Permissions get Deny / Allow; "Always allow" is
/// only in the app, where there's room to read the request in full first.
/// Questions open the app, which shows the text and the options.
private struct RequestSummary: View {
    var prompt: PermissionPrompt
    var more: Int
    var showsCommand: Bool
    var handSize: CGFloat
    var buttonHeight: CGFloat

    var body: some View {
        VStack(spacing: 11) {
            HStack(spacing: 10) {
                HandBadge(size: handSize)
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(prompt.project) needs you")
                        .font(.system(size: handSize > 30 ? 17 : 15, weight: .semibold))
                    Group {
                        if showsCommand && prompt.kind == .permission && !prompt.detail.isEmpty {
                            Text(prompt.oneLine).fontDesign(.monospaced).truncationMode(.middle)
                        } else {
                            Text(more > 0 ? "\(prompt.publicTitle), \(more) more waiting" : prompt.publicTitle)
                        }
                    }
                    .font(.system(size: handSize > 30 ? 15 : 13))
                    .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                LiveTimer(since: prompt.since).font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
            }
            switch prompt.kind {
            case .permission:
                HStack(spacing: 10) {
                    Button("Deny", intent: AnswerPermissionIntent(request: prompt.id, allow: false))
                        .buttonStyle(AnswerButtonStyle(isMain: false, height: buttonHeight))
                        .accessibilityLabel("Deny: \(prompt.title)")
                    Button("Allow", intent: AnswerPermissionIntent(request: prompt.id, allow: true))
                        .buttonStyle(AnswerButtonStyle(isMain: true, height: buttonHeight))
                        .accessibilityLabel("Allow: \(prompt.title)")
                }
            case .question:
                Link("Answer", destination: prompt.url)
                    .buttonStyle(AnswerButtonStyle(isMain: true, height: buttonHeight))
                    .accessibilityLabel("Answer the question in the app")
            case .notice:
                EmptyView()
            }
        }
    }
}

/// Busy agents with ticking timers, then the one that finished last.
private struct AgentList: View {
    var state: AgentActivityAttributes.ContentState
    var limit: Int

    var body: some View {
        let status = state.status
        let shown = status.agents.prefix(limit)
        VStack(spacing: 11) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, agent in
                row(agent.project, summary(agent), isWorking: agent.state == .working) { LiveTimer(since: agent.since) }
            }
            if status.busyCount > shown.count {
                Text("\(status.busyCount - shown.count) more")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if shown.count < limit, let last = status.lastFinished {
                row(last.project, last.summary, isWorking: false) {
                    Text(last.at, style: .time).foregroundStyle(.secondary)
                }
            } else if shown.isEmpty {
                Text("Nothing running on your Mac")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: 15))
    }

    /// Subagents are only counted here, in place of the tool's name, so rows
    /// stay one line high. Their names are in the app.
    private func summary(_ agent: AgentStatus.Agent) -> String {
        guard let subagents = agent.subagentSummary else { return agent.summary }
        return agent.state == .waiting ? "\(agent.summary), \(subagents)" : subagents
    }

    private func row(_ project: String, _ detail: String, isWorking: Bool,
                     @ViewBuilder time: () -> some View) -> some View {
        HStack(spacing: 8) {
            ClaudeMark(size: 16, isWorking: isWorking)
            Text(project).fontWeight(.semibold).layoutPriority(1)
            // The part after the comma goes first when the row is too narrow.
            ViewThatFits(in: .horizontal) {
                Text(detail)
                Text(detail.prefix { $0 != "," })
            }
            .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            time()
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

/// Mac battery and the Caffeinated cup (a button that toggles it on the Mac).
private struct MacStatus: View {
    var status: AgentStatus
    /// Commands can't reach the Mac, so there's no button.
    var isOffline: Bool
    var buttonSize: CGFloat

    var body: some View {
        HStack(spacing: 8) {
            if let battery = status.battery {
                HStack(spacing: 3) {
                    if status.charging {
                        Image(systemName: "bolt.fill").font(.system(size: 11)).foregroundStyle(.green)
                    }
                    Text("\(battery)%")
                        .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(battery <= 20 && !status.charging ? Color.red : Color.primary)
                }
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Mac battery \(battery) percent\(status.charging ? ", charging" : "")")
            }
            if !isOffline, status.canCaffeinate != false {
                Button(intent: SetCaffeinatedIntent(on: !status.caffeinated)) {
                    Image(systemName: status.caffeinated ? "cup.and.saucer.fill" : "cup.and.saucer")
                        .font(.system(size: buttonSize * 0.42, weight: .medium))
                        .frame(width: buttonSize, height: buttonSize)
                        .background(.fill.secondary, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(status.caffeinated ? "Turn off Caffeinated mode" : "Turn on Caffeinated mode")
            }
        }
    }
}

#Preview("Lock Screen", as: .content, using: AgentActivityAttributes()) {
    AgentLiveActivity()
} contentStates: {
    AgentActivityAttributes.ContentState(
        status: AgentStatus(agents: [.init(project: "api-server", state: .working, since: .now.addingTimeInterval(-3),
                                           detail: "Running Bash"),
                                     .init(project: "web-app", state: .working, since: .now.addingTimeInterval(-134),
                                           subagents: [.init(name: "Find usages", since: .now), .init(name: "Run tests", since: .now)])],
                            caffeinated: true, battery: 64, charging: true),
        connected: true, updatedAt: .now)
    AgentActivityAttributes.ContentState(
        status: AgentStatus(agents: [.init(project: "api-server", state: .waiting, since: .now.addingTimeInterval(-12))],
                            caffeinated: false, battery: 64, charging: true, pendingRequest: 3, pendingRequests: 1),
        connected: true, updatedAt: .now,
        prompt: PermissionPrompt(id: 3, project: "api-server", tool: "Bash", detail: "npm test"))
    AgentActivityAttributes.ContentState(
        status: AgentStatus(agents: [.init(project: "api-server", state: .waiting, since: .now.addingTimeInterval(-12))],
                            caffeinated: false, battery: 64, charging: true, pendingRequest: 4, pendingRequests: 1),
        connected: true, updatedAt: .now,
        prompt: PermissionPrompt(id: 4, project: "api-server", tool: "AskUserQuestion", detail: "", kind: .question))
    AgentActivityAttributes.ContentState(
        status: AgentStatus(agents: [], caffeinated: false, battery: 64, charging: false,
                            lastFinished: .init(project: "docs-site", at: .now.addingTimeInterval(-300), turn: 200)),
        connected: true, updatedAt: .now)
    AgentActivityAttributes.ContentState.placeholder
}
