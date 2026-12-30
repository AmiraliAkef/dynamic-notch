import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var link: MacLink
    @EnvironmentObject private var alerts: Alerts
    @Environment(\.scenePhase) private var scenePhase
    @State private var path: [Page] = []

    private enum Page { case request }

    var body: some View {
        if !link.isPaired || link.connection == .notPaired || link.connection == .wrongKey {
            FirstRunView()
        } else {
            NavigationStack(path: $path) {
                StatusList { path = [.request] }
                    .navigationTitle("Dynamic Notch")
                    .navigationDestination(for: Page.self) { _ in
                        // Answered here, on the Mac or in the terminal: go back.
                        RequestPage { path = [] }
                    }
            }
            .onChange(of: link.prompt?.id, initial: true) { openRequested() }
            .onChange(of: link.requestToOpen) { openRequested() }
            // Ask once the Mac is connected, when it's clear what the alerts are for.
            .task(id: link.isConnected && scenePhase == .active && alerts.permission == .notDetermined) {
                if link.isConnected, scenePhase == .active, alerts.permission == .notDetermined { alerts.askPermission() }
            }
        }
    }

    /// After a tap on a notification or the Live Activity, once it's been read.
    private func openRequested() {
        guard let id = link.requestToOpen, link.prompt?.id == id else { return }
        link.openedRequest()
        path = [.request]
    }
}

private struct StatusList: View {
    var openRequest: () -> Void
    @EnvironmentObject private var link: MacLink
    @EnvironmentObject private var activity: LiveActivityController
    @EnvironmentObject private var alerts: Alerts
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            // A header, so it hugs the title instead of taking a full row.
            Section {} header: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(connection)
                    if let error = link.lastError { Text(error) }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .textCase(nil)
                .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
            }

            if let prompt = link.prompt, link.isConnected {
                Section {
                    RequestCard(prompt: prompt, more: max(0, (link.status?.pendingRequests ?? 0) - 1)) {
                        openRequest()
                    }
                    // A new request starts with fresh buttons.
                    .id(prompt.id)
                    .listRowInsets(EdgeInsets())
                }
            }

            if let status = link.status {
                Group {
                    agents(status)
                    mac(status)
                }
                .disabled(!link.isConnected)
                .opacity(link.isConnected ? 1 : 0.5)
            }

            Section {
                Toggle("Live Activity", isOn: Binding(get: { activity.isWanted }, set: { activity.isWanted = $0 }))
                if activity.areActivitiesEnabled && activity.isWanted && !activity.isRunning {
                    Button("Start again") { activity.startIfNeeded() }.tint(.primary)
                }
            } footer: {
                Text(activity.areActivitiesEnabled
                     ? "Shows your agents in the Dynamic Island and on the Lock Screen. iOS ends it after about 8 hours; opening the app brings it back."
                     : "Live Activities are turned off for Dynamic Notch in Settings.")
            }

            notifications

            Section {
                Button { link.reconnect() } label: { Text("Search for Mac again").frame(maxWidth: .infinity) }
                    .tint(.primary)
            }
        }
        .listSectionSpacing(.compact)
        // The connection line belongs to the title above it.
        .contentMargins(.top, 0, for: .scrollContent)
        .environment(\.defaultMinListHeaderHeight, 0)
        .environment(\.defaultMinListRowHeight, PhoneTheme.rowHeight)
    }

    private var notifications: some View {
        Section {
            switch alerts.permission {
            case .denied:
                LabeledContent("Notifications are off") {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                    }
                    .fontWeight(.semibold)
                    .tint(.primary)
                }
            case .notDetermined:
                Button("Turn on notifications") { alerts.askPermission() }.tint(.primary)
            case nil:
                LabeledContent("Notifications", value: "")
            default:
                LabeledContent("Notifications", value: "On")
            }
        } footer: {
            Text(alerts.permission == .denied
                 ? "Without them, nothing tells you that Claude needs you while the Live Activity isn't running."
                 : "Tell you when Claude needs you while the Live Activity isn't running.")
        }
    }

    @ViewBuilder private func agents(_ status: AgentStatus) -> some View {
        // The card above already shows the one that can be answered here, unless
        // it has subagents to list.
        let carded = link.isConnected ? link.prompt.flatMap { status.waitingAgent(for: $0) } : nil
        let shown = status.agents.enumerated().filter { $0.offset != carded || $0.element.subagentSummary != nil }
            .map(\.element)
        if !shown.isEmpty || status.lastFinished != nil || status.hiddenAgents > 0 {
            Section("Agents") {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, agent in
                    VStack(spacing: 8) {
                        AgentRow(project: agent.project, summary: agent.summary, mark: agent.state == .waiting ? .hand : .working) {
                            // A frozen time is more honest than one still counting without the Mac.
                            if link.isConnected { LiveTimer(since: agent.since) }
                        }
                        SubagentRows(agent: agent, isLive: link.isConnected)
                    }
                }
                if status.hiddenAgents > 0 {
                    Text("\(status.hiddenAgents) more").foregroundStyle(.secondary)
                }
                if let last = status.lastFinished {
                    AgentRow(project: last.project, summary: last.summary, mark: .done) {
                        Text(last.at, style: .time).foregroundStyle(.secondary)
                    }
                }
            }
        } else if link.prompt == nil {
            Section("Agents") {
                Text("Nothing running on your Mac").foregroundStyle(.secondary)
            }
        }
    }

    private func mac(_ status: AgentStatus) -> some View {
        Section("Mac") {
            if let battery = status.battery {
                LabeledContent {
                    HStack(spacing: 4) {
                        if status.charging { Image(systemName: "bolt.fill").font(.caption).foregroundStyle(.green) }
                        Text("\(battery)%").fontDesign(.rounded).fontWeight(.semibold).monospacedDigit()
                            .foregroundStyle(battery <= 20 && !status.charging ? Color.red : Color.primary)
                    }
                } label: {
                    Label("Battery", systemImage: "battery.50percent").foregroundStyle(.primary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Mac battery \(battery) percent\(status.charging ? ", charging" : "")")
            }
            CaffeinatedRow(status: status)
        }
    }

    private var connection: String {
        switch link.connection {
        case .connected: return "Connected to \(link.macName ?? "your Mac")"
        case .bluetoothOff: return "Bluetooth is off. Turn it on to connect to your Mac."
        case .unauthorized: return "Allow Bluetooth for Dynamic Notch in Settings."
        case .starting: return "Starting Bluetooth…"
        case .searching, .connecting, .notPaired, .wrongKey:
            if let updated = link.updatedAt {
                return "Mac out of range. Last update at \(updated.formatted(date: .omitted, time: .shortened))."
            }
            return "Looking for \(link.macName ?? "your Mac")…"
        }
    }
}

private struct AgentRow<Time: View>: View {
    enum Mark { case working, hand, done }
    var project: String
    var summary: String
    var mark: Mark
    @ViewBuilder var time: Time

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if mark == .hand {
                    HandBadge(size: 24)
                } else {
                    ClaudeMark(size: 20, isWorking: mark == .working)
                }
            }
            .frame(width: 24)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(project).fontWeight(.semibold).layoutPriority(1)
                Text(summary).font(.subheadline).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            time.font(.subheadline)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The subagents a session is running, beneath its row.
private struct SubagentRows: View {
    var agent: AgentStatus.Agent
    var isLive: Bool

    var body: some View {
        let subagents = agent.subagents ?? []
        ForEach(Array(subagents.enumerated()), id: \.offset) { _, subagent in
            row {
                Text(subagent.name).accessibilityLabel("Subagent, \(subagent.name)")
                Spacer(minLength: 8)
                if isLive { LiveTimer(since: subagent.since) }
            }
        }
        if agent.unlistedSubagents > 0 {
            row {
                // Without any names there's nothing to be more than.
                Text(subagents.isEmpty ? agent.subagentSummary ?? "" : "\(agent.unlistedSubagents) more")
                    .accessibilityLabel(subagents.isEmpty ? agent.subagentSummary ?? ""
                                        : "\(agent.unlistedSubagents) more subagents")
                Spacer(minLength: 0)
            }
        }
    }

    private func row(@ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 8, content: content)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            // In line with the project's name.
            .padding(.leading, 36)
            .accessibilityElement(children: .combine)
    }
}

/// Toggles Caffeinated mode on the Mac over the Bluetooth link.
struct CaffeinatedRow: View {
    var status: AgentStatus
    @EnvironmentObject private var link: MacLink
    @State private var sending = false
    @State private var error: String?

    var body: some View {
        if status.canCaffeinate == false {
            LabeledContent("Caffeinated") {
                Text("Set it up on the Mac first").foregroundStyle(.secondary)
            }
        } else {
            Toggle(isOn: Binding(get: { status.caffeinated }, set: { set($0) })) {
                Label {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Caffeinated")
                        Text(error ?? "Stays awake with the lid closed")
                            .font(.footnote)
                            .foregroundStyle(error == nil ? Color.secondary : Color.red)
                    }
                } icon: {
                    Image(systemName: status.caffeinated ? "cup.and.saucer.fill" : "cup.and.saucer")
                        .foregroundStyle(.primary)
                }
            }
            .disabled(sending)
        }
    }

    private func set(_ on: Bool) {
        sending = true
        error = nil
        Task {
            do {
                try await link.setCaffeinated(on)
            } catch {
                self.error = error.localizedDescription
            }
            sending = false
        }
    }
}

/// Three steps to connect, until this iPhone is paired.
private struct FirstRunView: View {
    @EnvironmentObject private var link: MacLink

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ClaudeMark(size: 44).padding(.top, 72).padding(.bottom, 24)
                Text("Your agents, on your iPhone").font(.largeTitle.bold())
                Text("See what Claude is doing on your Mac and answer when it needs you.")
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
                VStack(alignment: .leading, spacing: 22) {
                    step(1, "Open the menu", "On your Mac, click the notch icon in the menu bar and choose Pair iPhone…")
                    step(2, "Scan the code", "Point the Camera app at the QR code on your Mac, then tap the link.")
                    step(3, "Stay nearby", "It works over Bluetooth, up to about 10 metres away.")
                }
                .padding(.top, 32)
                if let notice {
                    ErrorLabel(text: notice).padding(.top, 28)
                }
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            Button { link.reconnect() } label: {
                Text("Search for Mac")
                    .font(.headline)
                    .foregroundStyle(Color(.systemBackground))
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Color.primary, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .background(Color(.systemGroupedBackground))
    }

    private var notice: String? {
        switch link.connection {
        case .bluetoothOff: "Bluetooth is off. Turn it on to connect to your Mac."
        case .unauthorized: "Allow Bluetooth for Dynamic Notch in Settings."
        case .notPaired: "Found \(link.macName ?? "your Mac"). Scan its code to finish."
        case .wrongKey: "Your Mac's code changed. Scan it again."
        default: nil
        }
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Text("\(number)")
                .font(.subheadline.weight(.semibold))
                .frame(width: 28, height: 28)
                .background(.fill.secondary, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
