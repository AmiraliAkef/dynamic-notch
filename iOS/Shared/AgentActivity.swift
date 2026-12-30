import ActivityKit
import SwiftUI

/// The Live Activity shared by the app (which starts and updates it) and the
/// widget extension (which draws it).
struct AgentActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var status: AgentStatus
        /// False while the Bluetooth link to the Mac is down.
        var connected: Bool
        /// When the phone last heard from the Mac.
        var updatedAt: Date
        /// The Claude Code request to answer, if any.
        var prompt: PermissionPrompt? = nil

        /// Leaves out what the Live Activity never shows, such as a question's
        /// text and the names of subagents. It also keeps this far below the
        /// 4 KB limit for a Live Activity's state.
        init(status: AgentStatus, connected: Bool, updatedAt: Date, prompt: PermissionPrompt? = nil) {
            self.status = status
            for index in status.agents.indices { self.status.agents[index].subagents = nil }
            self.connected = connected
            self.updatedAt = updatedAt
            self.prompt = prompt
            self.prompt?.note = nil
            self.prompt?.options = nil
            if prompt?.kind != .permission { self.prompt?.detail = "" }
        }
    }
}

/// What the activity says, in one word.
enum AgentPhase {
    case working, waiting, idle, offline

    init(_ state: AgentActivityAttributes.ContentState, isStale: Bool = false) {
        if !state.connected || isStale {
            self = .offline
        } else if state.status.waitingCount > 0 || state.prompt != nil {
            self = .waiting
        } else if state.status.isBusy {
            self = .working
        } else {
            self = .idle
        }
    }
}

extension AgentActivityAttributes.ContentState {
    static let placeholder = Self(status: .idle, connected: false, updatedAt: .now)

    /// The project Claude is blocked in, whether or not it can be answered here.
    var waitingProject: String? {
        prompt?.project ?? status.agents.first { $0.state == .waiting }?.project
    }

    /// Whether Claude's mark is orange: something is running, even if another
    /// agent is waiting.
    func isWorking(_ phase: AgentPhase) -> Bool { phase != .offline && status.workingCount > 0 }

    /// The request to show, if it can still be answered from here.
    func answerablePrompt(isStale: Bool) -> PermissionPrompt? {
        connected && !isStale ? prompt : nil
    }

    /// Requests waiting besides the one shown.
    var morePrompts: Int { max(0, (status.pendingRequests ?? 0) - 1) }
}
