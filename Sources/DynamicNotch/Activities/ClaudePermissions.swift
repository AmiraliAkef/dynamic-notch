import Foundation
import NotchShared
import os
import SwiftUI

private let log = Logger(subsystem: "com.amirali.dynamicnotch", category: "permissions")

/// The questions of one AskUserQuestion call, answered one after the other.
struct QuestionSet {
    struct Question {
        var text: String
        var header: String?
        var options: [PermissionPrompt.Option]
        var multiSelect: Bool
    }

    let questions: [Question]
    /// Answers so far, by question text, as Claude Code expects them.
    private(set) var answers: [String: String] = [:]

    var current: Question? { answers.count < questions.count ? questions[answers.count] : nil }

    /// Nil when the tool's `questions` aren't in the expected form.
    init?(_ raw: Any?) {
        guard let items = raw as? [[String: Any]], !items.isEmpty else { return nil }
        var questions: [Question] = []
        for item in items {
            guard let text = item["question"] as? String, !text.isEmpty,
                  !questions.contains(where: { $0.text == text }) else { return nil }
            let rawOptions = item["options"] as? [[String: Any]] ?? []
            let options = rawOptions.compactMap { option in
                (option["label"] as? String).map {
                    PermissionPrompt.Option(label: $0, about: option["description"] as? String)
                }
            }
            // A skipped option would shift the indexes the phone sends back.
            guard options.count == rawOptions.count else { return nil }
            questions.append(Question(text: text, header: item["header"] as? String, options: options,
                                      multiSelect: item["multiSelect"] as? Bool ?? false))
        }
        self.questions = questions
    }

    /// Stores the answer to the current question: chosen options or typed
    /// text, not both. False if it doesn't fit the question.
    mutating func answer(choices: [Int]?, text: String?) -> Bool {
        guard let question = current else { return false }
        let choices = choices ?? []
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard choices.isEmpty else { return false }
            answers[question.text] = text
            return true
        }
        guard !choices.isEmpty, choices.count == 1 || question.multiSelect,
              Set(choices).count == choices.count,
              choices.allSatisfy({ question.options.indices.contains($0) }) else { return false }
        // The full labels; the phone may have been sent shortened ones.
        answers[question.text] = choices.sorted().map { question.options[$0].label }.joined(separator: ", ")
        return true
    }

    /// The current question as the phone and the notch show it.
    func prompt(id: UInt32, project: String, since: Date) -> PermissionPrompt? {
        guard let question = current else { return nil }
        let several = questions.count > 1
        return PermissionPrompt(id: id, project: project, tool: "AskUserQuestion", detail: question.text,
                                note: question.header, since: since, kind: .question, options: question.options,
                                multiSelect: question.multiSelect, step: several ? answers.count + 1 : nil,
                                steps: several ? questions.count : nil)
    }
}

/// Claude Code requests waiting for an answer in the notch or on the iPhone:
/// permissions, Claude's questions, and notices the phone can only show.
///
/// The `PermissionRequest` hook (`notch claude-hook`) sends the request and
/// keeps its socket open until it gets a decision. Claude Code shows its own
/// prompt in the terminal at the same time, and whichever is answered first
/// wins. When it's answered in the terminal, the hook isn't told, so later
/// hook events from the same session (the tool finishing, the turn ending)
/// release it here instead.
@MainActor
final class PermissionStore: ObservableObject {
    static let shared = PermissionStore()

    struct Request {
        /// For a set of questions, the current one; each has its own id.
        var prompt: PermissionPrompt
        let session: String
        /// Identifies the tool call, to match its PostToolUse event.
        var fingerprint: String?
        /// The waiting hook; nil for notices and the showcase's made-up request.
        var reply: SocketReply?
        /// Who asked: subagent ids, or `ClaudeSession.main`. A notice can have
        /// several, when it isn't clear which one is waiting.
        var agents: Set<String> = [ClaudeSession.main]
        var questions: QuestionSet?
        /// For notices: the notification's type, or the tool that asked.
        var source: String?

        var isNotice: Bool { prompt.kind == .notice }
    }

    /// Oldest first.
    @Published private(set) var requests: [Request] = []

    /// Hooks give up a little before Claude Code's 600 s hook timeout.
    static let maxWait: TimeInterval = 580
    private var lastID = UInt32.random(in: 1...50_000)
    private var sweeper: Timer?

    enum Source { case notch, phone }
    enum Outcome {
        case accepted
        /// Answered in the terminal already, or the hook gave up.
        case gone
        /// The answer doesn't fit the request; it's still waiting.
        case invalid
    }

    /// Only the phone can answer a question, so without one it's left to the terminal.
    var phoneConnected: () -> Bool = { StatusBeacon.shared.subscribers > 0 }

    private var answersOnPhone: Bool {
        Settings.shared.bool(Settings.Key.claude) && Settings.shared.bool(Settings.Key.phoneBeacon)
            && Settings.shared.bool(Settings.Key.phonePermissions)
    }

    private var answersInNotch: Bool {
        Settings.shared.bool(Settings.Key.claude) && Settings.shared.bool(Settings.Key.notchPermissions)
    }

    /// What each place may show. The phone is shown the first one, so notices
    /// come after everything it can answer; the notch has its own "Open" for them.
    var phoneRequests: [Request] {
        answersOnPhone ? requests.filter { !$0.isNotice } + requests.filter(\.isNotice) : []
    }
    var notchRequests: [Request] { answersInNotch ? requests.filter { !$0.isNotice } : [] }

    func isWaiting(session: String) -> Bool { requests.contains { $0.session == session } }

    private static func bannerKey(_ id: UInt32) -> String { "claude.request.\(id)" }

    private func makeID() -> UInt32 {
        lastID = lastID == .max ? 1 : lastID + 1
        return lastID
    }

    // MARK: Adding

    func add(_ message: [String: Any], reply: SocketReply) {
        guard answersOnPhone || answersInNotch, let session = message["session"] as? String, let tool = message["tool"] as? String else {
            reply.send([:])
            return
        }
        let project = ClaudeSession.project(cwd: message["cwd"] as? String ?? "")
        var questions: QuestionSet?
        let prompt: PermissionPrompt
        if tool == "AskUserQuestion" {
            questions = QuestionSet(message["questions"])
            guard answersOnPhone, phoneConnected(),
                  let first = questions?.prompt(id: makeID(), project: project, since: .now) else {
                // The hook ends here, so the terminal asks.
                reply.send([:])
                ClaudeStore.shared.needsInput(message, text: "Claude has a question", tool: tool,
                                              detail: questions?.current?.text ?? "")
                return
            }
            prompt = first
        } else {
            prompt = PermissionPrompt(id: makeID(), project: project, tool: tool,
                                      detail: message["detail"] as? String ?? "",
                                      note: message["note"] as? String,
                                      canAlwaysAllow: message["canAlwaysAllow"] as? Bool ?? false)
        }
        removeNotices(session: session)
        requests.append(Request(prompt: prompt, session: session,
                                fingerprint: message["fingerprint"] as? String, reply: reply,
                                agents: [message["agent"] as? String ?? ClaudeSession.main], questions: questions))
        log.notice("Waiting for an answer to request \(prompt.id, privacy: .public) (\(tool, privacy: .public))")
        // The hook was stopped (Claude Code quit, or the hook timed out).
        reply.onClose { [weak reply] in
            MainActor.assumeIsolated { if let reply { PermissionStore.shared.remove(reply: reply) } }
        }
        updateSweeper()
        ClaudeStore.shared.permissionRequested(message, text: Self.summary(of: prompt))
        showBanner(for: prompt, hostBundle: message["hostBundle"] as? String)
    }

    private static func summary(of prompt: PermissionPrompt) -> String {
        prompt.kind == .question ? prompt.title : "Claude needs your permission to use \(prompt.tool)"
    }

    private func showBanner(for prompt: PermissionPrompt, hostBundle: String?) {
        guard answersInNotch else { return }
        NotchModel.shared.show(Banner(key: Self.bannerKey(prompt.id), icon: .hand,
                                      title: "\(prompt.project) needs you",
                                      subtitle: Self.summary(of: prompt),
                                      duration: 10, tab: .claude, openBundle: hostBundle,
                                      attention: .nudge, ask: prompt))
    }

    /// Something only the terminal can answer. No hook waits for it; it goes
    /// away when the session moves on. A session has one at most, and none
    /// while it has a real request.
    func addNotice(session: String, project: String, tool: String, detail: String, source: String,
                   agents: Set<String>) {
        guard !requests.contains(where: { $0.session == session && !$0.isNotice }) else { return }
        if let old = notice(session: session), old.prompt.tool == tool, old.prompt.detail == detail { return }
        removeNotices(session: session)
        let prompt = PermissionPrompt(id: makeID(), project: project, tool: tool, detail: detail, kind: .notice)
        requests.append(Request(prompt: prompt, session: session, agents: agents, source: source))
    }

    func notice(session: String) -> Request? { requests.first { $0.session == session && $0.isNotice } }

    /// Showcase: a request with no hook behind it. It still reaches the
    /// notch and the iPhone, and can be answered in either.
    func addDemo(session: String, project: String, tool: String, detail: String, note: String?) {
        let prompt = PermissionPrompt(id: makeID(), project: project, tool: tool, detail: detail,
                                      note: note, canAlwaysAllow: true)
        requests.append(Request(prompt: prompt, session: session))
        updateSweeper()
        ClaudeStore.shared.permissionRequested(["session": session], text: Self.summary(of: prompt))
        showBanner(for: prompt, hostBundle: nil)
    }

    // MARK: Answering

    /// Answers a request; the first answer wins.
    func answer(id: UInt32, with decision: PermissionDecision, choices: [Int]? = nil, text: String? = nil,
                from source: Source) -> Outcome {
        guard let index = requests.firstIndex(where: { $0.prompt.id == id }) else { return .gone }
        let request = requests[index]
        guard request.reply?.isOpen ?? true else {
            remove(id: id)
            return .gone
        }
        switch (request.prompt.kind, decision) {
        case (.permission, .allow), (.permission, .always), (.permission, .deny):
            request.reply?.send(["decision": decision.rawValue])
            remove(id: id)
            ClaudeStore.shared.permissionAnswered(session: request.session, agents: request.agents)
        case (.question, .answer):
            guard var questions = request.questions, questions.answer(choices: choices, text: text) else {
                return .invalid
            }
            if let next = questions.prompt(id: makeID(), project: request.prompt.project, since: request.prompt.since) {
                // The hook waits until the whole set is answered.
                requests[index].questions = questions
                requests[index].prompt = next
                NotchModel.shared.dismissBanners(key: Self.bannerKey(id))
                log.notice("Question \(id, privacy: .public) answered; next is \(next.id, privacy: .public)")
                return .accepted
            }
            request.reply?.send(["decision": decision.rawValue, "answers": questions.answers])
            remove(id: id)
            ClaudeStore.shared.permissionAnswered(session: request.session, agents: request.agents)
        case (.question, .deny):
            // Dismissed, not refused: the hook ends without a decision.
            leaveToTerminal(id: id)
        default:
            // Allowing a question would skip it, and a notice has nothing to answer.
            return .invalid
        }
        log.notice("Request \(id, privacy: .public) answered from the \(source == .phone ? "iPhone" : "notch", privacy: .public): \(decision.rawValue, privacy: .public)")
        if source == .phone { showAnswered(request.prompt, decision) }
        return .accepted
    }

    private func showAnswered(_ prompt: PermissionPrompt, _ decision: PermissionDecision) {
        let title = switch (prompt.kind, decision) {
        case (.question, .deny): "Question left for the terminal"
        case (.question, _): "Answered from iPhone"
        case (_, .deny): "Denied from iPhone"
        default: "Allowed from iPhone"
        }
        let done = decision != .deny
        NotchModel.shared.show(Banner(icon: .symbol(done ? "checkmark.circle.fill" : "xmark.circle.fill"),
                                      tint: NotchTheme.textPrimary.opacity(done ? 1 : 0.55),
                                      title: title,
                                      subtitle: "\(prompt.project) · \(prompt.title)",
                                      duration: 3))
    }

    /// Lets the hook go without a decision, so Claude Code's own prompt decides.
    private func leaveToTerminal(id: UInt32) {
        guard let request = requests.first(where: { $0.prompt.id == id }) else { return }
        remove(id: id)
        ClaudeStore.shared.leftToTerminal(session: request.session)
    }

    /// "Open" on a question: answer it in the terminal instead.
    func open(id: UInt32) {
        guard let request = requests.first(where: { $0.prompt.id == id }) else { return }
        leaveToTerminal(id: id)
        activateApp(bundleID: ClaudeStore.shared.sessions.first { $0.id == request.session }?.hostBundle)
    }

    // MARK: Releasing

    /// Claude Code moved on, so the prompt was answered in the terminal. With
    /// a fingerprint, only that tool call; without, everything in the session
    /// except what the subagents in `keeping` asked.
    func answeredElsewhere(session: String, fingerprint: String? = nil, keeping: Set<String> = []) {
        release {
            guard $0.session == session else { return false }
            if let fingerprint { return $0.fingerprint == fingerprint }
            return $0.agents.isDisjoint(with: keeping)
        }
    }

    /// `agent` did something, so it isn't the one a notice is about. Once it
    /// has `ended`, its requests go too.
    func agentMovedOn(_ agent: String, session: String, ended: Bool = false) {
        func concerns(_ request: Request) -> Bool {
            request.session == session && request.agents.contains(agent) && (request.isNotice || ended)
        }
        release { concerns($0) && $0.agents.count == 1 }
        for index in requests.indices where concerns(requests[index]) { requests[index].agents.remove(agent) }
    }

    func removeNotices(session: String) {
        release { $0.session == session && $0.isNotice }
    }

    private func remove(id: UInt32) { release { $0.prompt.id == id } }

    /// By its hook: a set of questions changes id with every answer.
    private func remove(reply: SocketReply) { release { $0.reply === reply } }

    private func release(where matches: (Request) -> Bool) {
        let done = requests.filter(matches)
        guard !done.isEmpty else { return }
        let ids = Set(done.map(\.prompt.id))
        requests.removeAll { ids.contains($0.prompt.id) }
        for request in done {
            request.reply?.close()
            NotchModel.shared.dismissBanners(key: Self.bannerKey(request.prompt.id))
        }
        updateSweeper()
    }

    /// Drops requests whose hook has certainly given up.
    func sweep(now: Date = .now) {
        release {
            !$0.isNotice && (now.timeIntervalSince($0.prompt.since) > Self.maxWait + 5 || $0.reply?.isOpen == false)
        }
    }

    private func updateSweeper() {
        if requests.allSatisfy(\.isNotice) {
            sweeper?.invalidate()
            sweeper = nil
        } else if sweeper == nil {
            sweeper = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
                MainActor.assumeIsolated { PermissionStore.shared.sweep() }
            }
        }
    }
}
