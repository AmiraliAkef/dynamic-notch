import AppKit
import SwiftUI

struct ClaudeSession: Identifiable, Equatable {
    enum State: Equatable { case idle, working, waiting }

    /// Part of the work, handed to a helper agent.
    struct Subagent: Identifiable, Equatable {
        let id: String
        /// The task's description, or the agent's type without one.
        var name: String
        var type: String
        var since: Date = .now
        var lastEvent: Date = .now
        /// Keeps running after Claude's own turn ends.
        var inBackground = false
        /// The tool it's running, and so may be waiting for permission to use.
        var tool: String?
        /// The Agent call that seems to have started it.
        var launch: String?
        /// Only seen in a list of background tasks, whose ids may not be agent ids.
        var onlyListed = false
    }

    /// An Agent call whose subagent hasn't started yet.
    struct Launch: Equatable {
        var id: String
        var description: String?
        var type: String?
    }

    /// A subagent that's gone. Its last events can still arrive for a moment.
    struct Ended: Equatable {
        var agent: Subagent
        var canReturn: Date
    }

    /// Stands for Claude itself where subagent ids are used.
    static let main = ""

    let id: String
    var cwd: String
    var state: State = .idle
    /// What Claude is doing or asking, e.g. "Running Bash" or a permission prompt.
    var detail: String?
    /// When the current state began.
    var since: Date = .now
    var lastEvent: Date = .now
    var lastTurn: TimeInterval?
    var hostBundle: String?

    /// The subagents running now, oldest first.
    var subagents: [Subagent] = []
    var launches: [Launch] = []
    var ended: [String: Ended] = [:]
    /// The tool Claude itself is running.
    var tool: String?
    /// Claude's own turn is over; the session still works while subagents do.
    var turnOver = true
    /// The turn ended while subagents were running, so "finished" is still to come.
    var finishHeld = false
    /// When the last subagent finished after the turn was over.
    var quietSince: Date?
    /// Who is waiting for an answer: subagent ids, or `main`.
    var waitingFor: Set<String> = []
    /// The user chose to answer this one in the terminal, so it isn't shown again.
    var leftToTerminal = false

    var project: String { Self.project(cwd: cwd) }

    static func project(cwd: String) -> String {
        let name = (cwd as NSString).lastPathComponent
        return name.isEmpty ? "Claude Code" : name
    }

    /// "3 subagents", or nil without any.
    var subagentSummary: String? {
        subagents.isEmpty ? nil : "\(subagents.count) subagent\(subagents.count == 1 ? "" : "s")"
    }
}

/// Tracks Claude Code sessions from hook events (see Installer for the hooks).
@MainActor
final class ClaudeStore: ObservableObject {
    static let shared = ClaudeStore()

    @Published private(set) var sessions: [ClaudeSession] = []
    private var sweeper: Timer?

    private var model: NotchModel { .shared }
    private var permissions: PermissionStore { .shared }

    var isWaiting: Bool { sessions.contains { $0.state == .waiting } }
    var isWorking: Bool { sessions.contains { $0.state == .working } }

    /// Banner action that brings a session's terminal forward; the session id follows.
    static let openAction = "claude.open."
    private static func bannerKey(_ session: String) -> String { "claude.needsYou.\(session)" }

    /// Notifications that mean Claude can't go on without the user. Others,
    /// like "idle_prompt" a minute after Claude finishes, aren't questions.
    private static let waitingNotifications: Set = ["permission_prompt", "elicitation_dialog",
                                                    "elicitation_url_dialog", "agent_needs_input"]

    /// Claude usually wakes up when a background subagent is done. Only after
    /// this long without a sign of that has it finished.
    var finishGrace: TimeInterval = 30
    /// Without events for this long, a turn or a subagent has probably been stopped.
    private static let staleAfter: TimeInterval = 10 * 60

    // MARK: Events

    func handle(_ message: [String: Any]) {
        guard Settings.shared.bool(Settings.Key.claude) else { return }
        guard let id = message["session"] as? String else { return }
        let event = message["event"] as? String ?? ""
        let agent = message["agent"] as? String

        if event == "SessionEnd" {
            permissions.answeredElsewhere(session: id)
            sessions.removeAll { $0.id == id }
            model.dismissBanners(key: Self.bannerKey(id))
            sync()
            return
        }

        var session = self.session(id, message)
        switch (event, agent) {
        case ("SubagentStart", let agent?):
            start(agent, type: message["agentType"] as? String, in: &session)
        case ("SubagentStop", let agent?), ("Stop", let agent?):
            stop(agent, type: message["agentType"] as? String, in: &session)
        case ("PreToolUse", let agent?), ("PostToolUse", let agent?):
            subagentTool(agent, event: event, message, in: &session)
        case ("PreToolUse", nil), ("PostToolUse", nil):
            mainTool(event: event, message, in: &session)
        case ("UserPromptSubmit", nil):
            promptSubmitted(message, in: &session)
        case ("Stop", nil):
            turnEnded(message, in: &session)
        case ("Notification", _):
            notified(message, in: &session)
        case ("PermissionRequest", _):
            // One that no hook waits for: a plan to review.
            ask(in: &session, text: "Claude's plan is ready to review", tool: message["tool"] as? String ?? "",
                detail: message["detail"] as? String ?? "", source: "tool", agents: [agent ?? ClaudeSession.main])
        default:
            break
        }
        endIfQuiet(&session)
        save(session)
    }

    /// The session a message is about, new or known, with its latest details.
    private func session(_ id: String, _ message: [String: Any]) -> ClaudeSession {
        let cwd = message["cwd"] as? String
        let known = sessions.first { $0.id == id }
        var session = known ?? ClaudeSession(id: id, cwd: cwd ?? "")
        // A subagent can work in a folder (a worktree) of its own.
        if let cwd, message["agent"] == nil { session.cwd = cwd }
        if let host = message["hostBundle"] as? String { session.hostBundle = host }
        session.lastEvent = .now
        return session
    }

    private func promptSubmitted(_ message: [String: Any], in session: inout ClaudeSession) {
        // A finished background task reports back as a prompt; that isn't a new turn.
        let continues = session.state == .working && session.turnOver
            && (message["prompt"] as? String)?.hasPrefix("<task-notification>") == true
        beginTurn(&session)
        // No hook fires when a turn is interrupted, which also stops the
        // subagents it was waiting for. One that does go on is seen again.
        for agent in session.subagents where !agent.inBackground { end(agent.id, canReturn: .now, in: &session) }
        session.launches = []
        session.tool = nil
        releaseFinished(&session)
        session.state = permissions.isWaiting(session: session.id) ? .waiting : .working
        if session.state == .working { session.detail = nil }
        if !continues { session.since = .now }
    }

    /// A tool of Claude itself, not of a subagent.
    private func mainTool(event: String, _ message: [String: Any], in session: inout ClaudeSession) {
        beginTurn(&session)
        let tool = message["tool"] as? String
        session.tool = event == "PreToolUse" ? tool : nil
        trackLaunch(event: event, message, in: &session)
        if event == "PostToolUse", let fingerprint = message["fingerprint"] as? String {
            // Answered in the terminal: release the hook still waiting for the phone.
            permissions.answeredElsewhere(session: session.id, fingerprint: fingerprint)
        }
        permissions.agentMovedOn(ClaudeSession.main, session: session.id)
        session.waitingFor.remove(ClaudeSession.main)
        // Another tool can run while a request is still waiting.
        guard !permissions.isWaiting(session: session.id) else { return }
        if session.state != .working {
            // A tool runs right after a permission prompt is approved.
            if session.state == .idle { session.since = .now }
            session.state = .working
        }
        if let tool { session.detail = event == "PreToolUse" ? "Running \(tool)" : nil }
    }

    private func beginTurn(_ session: inout ClaudeSession) {
        session.turnOver = false
        session.finishHeld = false
        session.quietSince = nil
    }

    private func turnEnded(_ message: [String: Any], in session: inout ClaudeSession) {
        let previous = session.state
        reconcile(message["backgroundTasks"] as? [[String: Any]], in: &session)
        session.turnOver = true
        session.tool = nil
        session.quietSince = nil
        releaseFinished(&session)
        if session.subagents.isEmpty {
            finish(&session, at: .now, announce: previous != .idle)
        } else {
            session.finishHeld = session.finishHeld || previous != .idle
            session.state = permissions.isWaiting(session: session.id) ? .waiting : .working
            if session.state == .working { session.detail = nil }
        }
    }

    /// Releases every request except those of subagents that are still running.
    private func releaseFinished(_ session: inout ClaudeSession) {
        let running = Set(session.subagents.map(\.id))
        permissions.answeredElsewhere(session: session.id, keeping: running)
        session.waitingFor.formIntersection(running)
    }

    private func finish(_ session: inout ClaudeSession, at date: Date, announce: Bool) {
        let turn = date.timeIntervalSince(session.since)
        session.state = .idle
        session.detail = nil
        session.lastTurn = turn
        session.since = date
        session.turnOver = true
        session.finishHeld = false
        session.quietSince = nil
        guard announce else { return }
        model.show(Banner(icon: .claude,
                          title: "Claude finished",
                          subtitle: session.project,
                          trailing: formatDuration(turn),
                          duration: 4,
                          tab: .claude,
                          openBundle: session.hostBundle))
    }

    // MARK: Waiting for the user

    private func notified(_ message: [String: Any], in session: inout ClaudeSession) {
        let kind = message["notificationType"] as? String
        if kind == "elicitation_complete" || kind == "elicitation_response" {
            guard permissions.notice(session: session.id)?.source?.hasPrefix("elicitation") == true else { return }
            permissions.removeNotices(session: session.id)
            session.waitingFor = []
            settle(&session)
            return
        }
        // Older versions of Claude Code don't send a type.
        guard kind.map(Self.waitingNotifications.contains) ?? (session.state != .idle) else { return }
        let text = message["message"] as? String ?? "Claude needs your input"
        // "Claude needs your permission to use Bash"
        let tool = kind == "permission_prompt" ? text.components(separatedBy: "permission to use ").dropFirst().first : nil
        ask(in: &session, text: text, tool: tool ?? "", detail: text, source: kind ?? "notification",
            agents: Self.candidates(for: tool, in: session))
    }

    /// Who a permission notification is probably about; it doesn't say.
    private static func candidates(for tool: String?, in session: ClaudeSession) -> Set<String> {
        func matches(_ running: String?) -> Bool {
            guard let running else { return false }
            return tool == nil ? !["Agent", "Task"].contains(running) : running == tool
        }
        let agents = session.subagents.filter { matches($0.tool) }.map(\.id)
        return matches(session.tool) || agents.isEmpty ? [ClaudeSession.main] : Set(agents)
    }

    /// Claude asked something that only the terminal can answer.
    func needsInput(_ message: [String: Any], text: String, tool: String, detail: String) {
        guard let id = message["session"] as? String else { return }
        var session = self.session(id, message)
        ask(in: &session, text: text, tool: tool, detail: detail, source: "tool",
            agents: [message["agent"] as? String ?? ClaudeSession.main])
        save(session)
    }

    private func ask(in session: inout ClaudeSession, text: String, tool: String, detail: String, source: String,
                     agents: Set<String>) {
        // Claude Code's notification comes some seconds after the request itself.
        if source != "tool", session.state == .waiting,
           session.leftToTerminal || permissions.notice(session: session.id)?.source == "tool" { return }
        let asked = permissions.requests.contains { $0.session == session.id && !$0.isNotice }
        if !asked {
            permissions.addNotice(session: session.id, project: session.project, tool: tool, detail: detail,
                                  source: source, agents: agents)
            session.waitingFor = agents
            session.detail = text
        } else if source == "tool" {
            session.waitingFor.formUnion(agents)
        }
        session.state = .waiting
        // A request that can be answered in the notch already has its own banner.
        guard !permissions.notchRequests.contains(where: { $0.session == session.id }) else { return }
        model.show(Banner(key: Self.bannerKey(session.id),
                          icon: .hand,
                          title: "\(session.project) needs you",
                          subtitle: session.detail,
                          duration: 10,
                          action: .init(title: "Open", id: Self.openAction + session.id, answersClaude: true),
                          tab: .claude,
                          openBundle: session.hostBundle,
                          attention: .nudge))
    }

    /// A request came in that can be answered here or on the iPhone.
    func permissionRequested(_ message: [String: Any], text: String) {
        guard let id = message["session"] as? String else { return }
        var session = self.session(id, message)
        if let agent = message["agent"] as? String {
            touch(agent, type: message["agentType"] as? String, in: &session)
        } else {
            beginTurn(&session)
        }
        if session.state == .idle { session.since = .now }
        session.state = .waiting
        session.detail = text
        session.leftToTerminal = false
        session.waitingFor = permissions.requests.filter { $0.session == id }
            .reduce(into: []) { $0.formUnion($1.agents) }
        save(session)
    }

    /// The request was answered here or on the iPhone, so Claude carries on.
    func permissionAnswered(session id: String, agents: Set<String>) {
        guard var session = sessions.first(where: { $0.id == id }) else { return }
        session.waitingFor.subtract(agents)
        session.lastEvent = .now
        settle(&session)
        endIfQuiet(&session)
        save(session)
    }

    /// The user wants to answer in the terminal; the session waits until then.
    func leftToTerminal(session id: String) {
        guard var session = sessions.first(where: { $0.id == id }) else { return }
        session.leftToTerminal = true
        save(session)
    }

    /// Back to work once nobody is waiting for an answer.
    private func settle(_ session: inout ClaudeSession) {
        guard session.state == .waiting, session.waitingFor.isEmpty,
              !permissions.isWaiting(session: session.id) else { return }
        session.state = .working
        session.detail = nil
    }

    // MARK: Subagents

    private func start(_ id: String, type: String?, in session: inout ClaudeSession) {
        if let index = session.subagents.firstIndex(where: { $0.id == id }) {
            session.subagents[index].lastEvent = .now
            return
        }
        var agent: ClaudeSession.Subagent
        if let known = session.ended.removeValue(forKey: id)?.agent {
            agent = known
            agent.lastEvent = .now
        } else {
            // Claude Code's own helpers may have no type, and aren't worth showing.
            guard let type else { return }
            // The hook doesn't say which Agent call this is, so take the first
            // of the same type; its result corrects the name (see `trackLaunch`).
            let index = session.launches.firstIndex { $0.type == type } ?? session.launches.firstIndex { $0.type == nil }
            let launch = index.map { session.launches.remove(at: $0) }
            agent = .init(id: id, name: launch?.description ?? type, type: type, launch: launch?.id)
        }
        session.subagents.append(agent)
        session.quietSince = nil
        if session.state == .idle {
            session.state = .working
            session.since = .now
            session.detail = nil
        }
    }

    /// Notes that a subagent is alive, adding it if its start was missed.
    private func touch(_ id: String, type: String?, in session: inout ClaudeSession) {
        if let ended = session.ended[id], ended.canReturn > .now { return }
        start(id, type: type, in: &session)
    }

    private func stop(_ id: String, type: String?, in session: inout ClaudeSession) {
        if session.subagents.contains(where: { $0.id == id }) {
            end(id, in: &session)
        } else if let listed = session.subagents.first(where: { $0.onlyListed && $0.type == type }) {
            end(listed.id, in: &session)
        }
        permissions.agentMovedOn(id, session: session.id, ended: true)
        session.waitingFor.remove(id)
        settle(&session)
    }

    private func end(_ id: String, canReturn: Date = .now.addingTimeInterval(5), in session: inout ClaudeSession) {
        guard let index = session.subagents.firstIndex(where: { $0.id == id }) else { return }
        var agent = session.subagents.remove(at: index)
        agent.tool = nil
        session.ended = session.ended.filter { Date.now.timeIntervalSince($0.value.canReturn) < Self.staleAfter }
        session.ended[id] = .init(agent: agent, canReturn: canReturn)
    }

    /// A tool inside a subagent says nothing about Claude's own turn.
    private func subagentTool(_ id: String, event: String, _ message: [String: Any], in session: inout ClaudeSession) {
        if event == "PreToolUse" { touch(id, type: message["agentType"] as? String, in: &session) }
        if let index = session.subagents.firstIndex(where: { $0.id == id }) {
            session.subagents[index].lastEvent = .now
            session.subagents[index].tool = event == "PreToolUse" ? message["tool"] as? String : nil
        }
        trackLaunch(event: event, message, in: &session)
        if event == "PostToolUse", let fingerprint = message["fingerprint"] as? String {
            permissions.answeredElsewhere(session: session.id, fingerprint: fingerprint)
        }
        permissions.agentMovedOn(id, session: session.id)
        session.waitingFor.remove(id)
        settle(&session)
    }

    /// Follows the Agent tool: its call has the description, its result the agent's id.
    private func trackLaunch(event: String, _ message: [String: Any], in session: inout ClaudeSession) {
        guard ["Agent", "Task"].contains(message["tool"] as? String), let launch = message["toolUse"] as? String else { return }
        let description = message["description"] as? String
        if event == "PreToolUse" {
            session.launches.append(.init(id: launch, description: description, type: message["subagentType"] as? String))
            return
        }
        guard let id = message["launched"] as? String else {
            session.launches.removeAll { $0.id == launch }
            return
        }
        let inBackground = message["launchStatus"] as? String == "async_launched"
        if inBackground, session.ended[id] == nil, !session.subagents.contains(where: { $0.id == id }) {
            // Its start was missed.
            session.subagents.append(.init(id: id, name: message["subagentType"] as? String ?? "Subagent",
                                           type: message["subagentType"] as? String ?? ""))
        }
        session.launches.removeAll { $0.id == launch }
        // Parallel subagents may have been given each other's names: swap them.
        if let other = session.subagents.firstIndex(where: { $0.launch == launch && $0.id != id }),
           let this = session.subagents.first(where: { $0.id == id }) ?? session.ended[id]?.agent {
            session.subagents[other].launch = this.launch
            session.subagents[other].name = this.name
        }
        if let index = session.subagents.firstIndex(where: { $0.id == id }) {
            session.subagents[index].launch = launch
            if let description { session.subagents[index].name = description }
            session.subagents[index].inBackground = inBackground
        }
        if message["launchStatus"] as? String == "completed" { end(id, in: &session) }
    }

    /// When Claude's turn ends, only background subagents can still be running.
    /// Claude Code lists them; older versions don't, so trust what was seen.
    private func reconcile(_ tasks: [[String: Any]]?, in session: inout ClaudeSession) {
        session.launches = []
        var running: Set<String> = []
        for task in tasks ?? [] {
            let done = ["completed", "failed", "killed", "stopped", "cancelled", "canceled", "error"]
            guard task["type"] as? String == "subagent", let id = task["id"] as? String,
                  !done.contains(task["status"] as? String ?? "") else { continue }
            let type = task["agent_type"] as? String ?? ""
            let description = task["description"] as? String
            let index = session.subagents.firstIndex { $0.id == id }
                ?? session.subagents.firstIndex { $0.name == description && !running.contains($0.id) }
            if let index {
                if let description { session.subagents[index].name = description }
                session.subagents[index].inBackground = true
                running.insert(session.subagents[index].id)
            } else {
                session.subagents.append(.init(id: id, name: description ?? (type.isEmpty ? "Subagent" : type),
                                               type: type, inBackground: true, onlyListed: true))
                running.insert(id)
            }
        }
        for agent in session.subagents where tasks == nil ? !agent.inBackground : !running.contains(agent.id) {
            end(agent.id, in: &session)
        }
    }

    /// Starts the wait for Claude to wake up after its last subagent.
    private func endIfQuiet(_ session: inout ClaudeSession) {
        guard session.turnOver, session.state == .working, session.subagents.isEmpty, session.quietSince == nil else { return }
        let quiet = Date.now, id = session.id
        session.quietSince = quiet
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(self.finishGrace))
            guard var session = self.sessions.first(where: { $0.id == id }), session.quietSince == quiet,
                  session.state == .working else { return }
            self.finish(&session, at: quiet, announce: session.finishHeld)
            self.save(session)
        }
    }

    // MARK: Sessions

    private func save(_ session: ClaudeSession) {
        var session = session
        if session.state != .waiting {
            session.waitingFor = []
            session.leftToTerminal = false
            model.dismissBanners(key: Self.bannerKey(session.id))
        }
        if let index = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[index] = session
        } else {
            sessions.append(session)
        }
        sync()
    }

    func open(_ session: ClaudeSession) {
        activateApp(bundleID: session.hostBundle)
    }

    func forget(_ session: ClaudeSession) {
        permissions.answeredElsewhere(session: session.id)
        sessions.removeAll { $0.id == session.id }
        sync()
    }

    private func sync() {
        model.removeAll { source in
            guard case .claude(let id) = source else { return false }
            return !self.sessions.contains { $0.id == id && $0.state != .idle }
        }
        for session in sessions where session.state != .idle {
            model.upsert(Activity(source: .claude(session.id),
                                  priority: session.state == .waiting ? Priority.claudeWaiting : Priority.claudeWorking))
        }

        let active = sessions.contains { $0.state != .idle }
        if active, sweeper == nil {
            sweeper = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
                MainActor.assumeIsolated { ClaudeStore.shared.sweep() }
            }
        } else if !active {
            sweeper?.invalidate()
            sweeper = nil
        }
    }

    /// No hook fires when a turn is interrupted with Esc or a subagent is
    /// killed, so what has been silent for a long time is assumed to be over.
    func sweep(now: Date = .now) {
        func isStale(_ date: Date) -> Bool { now.timeIntervalSince(date) > Self.staleAfter }
        var swept = sessions
        for index in swept.indices where swept[index].state == .working {
            for agent in swept[index].subagents where isStale(agent.lastEvent) { end(agent.id, in: &swept[index]) }
            if isStale(swept[index].lastEvent) {
                swept[index].state = .idle
                swept[index].detail = nil
                swept[index].subagents = []
                swept[index].turnOver = true
                swept[index].finishHeld = false
                swept[index].quietSince = nil
            }
            endIfQuiet(&swept[index])
        }
        // Drop sessions untouched for a day.
        for session in swept where now.timeIntervalSince(session.lastEvent) > 24 * 3600 {
            permissions.answeredElsewhere(session: session.id)
        }
        swept.removeAll { now.timeIntervalSince($0.lastEvent) > 24 * 3600 }
        guard swept != sessions else { return }
        sessions = swept
        sync()
    }
}

/// Brings an app (terminal, editor) to the front.
@MainActor
func activateApp(bundleID: String?) {
    guard let bundleID else { return }
    if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
        app.activate()
    } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }
}
