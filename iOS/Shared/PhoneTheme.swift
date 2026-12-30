import SwiftUI

/// iPhone values. Colours mean the same as in `NotchTheme` on the Mac: Claude's
/// own orange is working, white (or the text colour) is idle or done, and the
/// brighter solid orange is Claude needing you.
enum PhoneTheme {
    /// Claude's orange, only for the starburst.
    static let claude = Color(red: 217 / 255, green: 119 / 255, blue: 87 / 255)
    static let attention = Color(red: 1, green: 159 / 255, blue: 10 / 255)
    static let onAttention = Color.black
    static let cardRadius: CGFloat = 26
    static let rowHeight: CGFloat = 52
}

/// Black hand on solid orange. The only solid orange besides the main answer.
struct HandBadge: View {
    var size: CGFloat = 30
    var isCapsule = false

    var body: some View {
        Image(systemName: "hand.raised.fill")
            .font(.system(size: isCapsule ? 13 : size * 0.52, weight: .semibold))
            .foregroundStyle(PhoneTheme.onAttention)
            .frame(width: isCapsule ? 34 : size, height: isCapsule ? 22 : size)
            .background(PhoneTheme.attention, in: Capsule())
            .accessibilityElement()
            .accessibilityLabel("Claude needs you")
    }
}

/// Claude's starburst, the same drawing as on the Mac. Orange while working;
/// otherwise the text colour, which is white in dark mode.
struct ClaudeMark: View {
    var size: CGFloat = 20
    var isWorking = false

    var body: some View {
        StarburstShape()
            .fill(isWorking ? PhoneTheme.claude : Color.primary)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private struct StarburstShape: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height) / 2
        let lengths: [CGFloat] = [1, 0.82, 0.95, 0.78, 1, 0.86, 0.92, 0.8, 0.98, 0.84, 0.9, 0.79]
        var path = Path()
        for (i, length) in lengths.enumerated() {
            let ray = CGRect(x: -radius * 0.09, y: radius * 0.12,
                             width: radius * 0.18, height: radius * length - radius * 0.12)
            path.addPath(Path(roundedRect: ray, cornerRadius: radius * 0.09),
                         transform: CGAffineTransform(translationX: rect.midX, y: rect.midY)
                             .rotated(by: CGFloat(i) / CGFloat(lengths.count) * 2 * .pi))
        }
        return path
    }
}

/// Equal width answer buttons. Orange is only for the main one: Allow, or
/// answering a question.
struct AnswerButtonStyle: ButtonStyle {
    var isMain: Bool
    var height: CGFloat = 44

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: height >= 44 ? 17 : 15, weight: .semibold))
            .frame(maxWidth: .infinity, minHeight: height)
            .foregroundStyle(isMain ? AnyShapeStyle(PhoneTheme.onAttention) : AnyShapeStyle(.primary))
            .background(isMain ? AnyShapeStyle(PhoneTheme.attention) : AnyShapeStyle(.fill.secondary), in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// Counts up without updates from the app.
struct LiveTimer: View {
    var since: Date

    var body: some View {
        Text(timerInterval: since...since.addingTimeInterval(24 * 3600), countsDown: false)
            .fontDesign(.rounded)
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
            .lineLimit(1)
            .frame(maxWidth: 72, alignment: .trailing)
    }
}

extension AgentStatus.Finished {
    /// "Done in 3m 20s"
    var summary: String {
        guard let turn, turn > 0 else { return "Done" }
        let (h, m, s) = (turn / 3600, turn / 60 % 60, turn % 60)
        let parts = [h > 0 ? "\(h)h" : nil, m > 0 ? "\(m)m" : nil, s > 0 && h == 0 ? "\(s)s" : nil]
        return "Done in " + parts.compactMap { $0 }.joined(separator: " ")
    }
}

extension AgentStatus.Agent {
    /// "Running Edit", or what it's waiting for.
    var summary: String { state == .waiting ? "Needs you" : detail ?? "Working" }

    /// "3 subagents", or nil without any.
    var subagentSummary: String? {
        guard let count = subagentCount, count > 0 else { return nil }
        return count == 1 ? "1 subagent" : "\(count) subagents"
    }

    /// Subagents running beyond the ones listed in `subagents`.
    var unlistedSubagents: Int { max(0, (subagentCount ?? 0) - (subagents?.count ?? 0)) }
}

extension AgentStatus {
    /// Which waiting agent a request belongs to. Two sessions can share a
    /// project, so it's the one that started waiting closest to the request.
    func waitingAgent(for prompt: PermissionPrompt) -> Int? {
        agents.indices
            .filter { agents[$0].state == .waiting && agents[$0].project == prompt.project }
            .min { abs(agents[$0].since.timeIntervalSince(prompt.since)) < abs(agents[$1].since.timeIntervalSince(prompt.since)) }
    }
}

extension PermissionPrompt {
    /// The command on one line, still showing that there are more.
    var oneLine: String {
        detail.split(whereSeparator: \.isNewline).joined(separator: " \u{21B5} ")
    }

    /// What kind of request this is, safe for a locked iPhone: never the
    /// command, the question or its options.
    var publicTitle: String {
        switch kind {
        case .permission: return title
        case .question: return "Claude has a question"
        case .notice: return tool == "ExitPlanMode" ? title : "Answer this one on your Mac"
        }
    }

    /// The app's page for this request.
    var url: URL { URL(string: "\(AgentLink.pairingScheme)://\(Self.urlHost)/\(id)")! }
    static let urlHost = "request"

    /// The request id in a link made by `url`.
    static func id(from url: URL) -> UInt32? {
        guard url.scheme == AgentLink.pairingScheme, url.host == urlHost else { return nil }
        return UInt32(url.lastPathComponent)
    }

    /// Whether more questions of the same set come after this one.
    var hasNextStep: Bool { kind == .question && (step ?? 1) < (steps ?? 1) }

    /// Whether this is a later question of the set `other` belongs to.
    func continues(_ other: PermissionPrompt) -> Bool {
        kind == .question && other.hasNextStep && project == other.project
            && steps == other.steps && (step ?? 1) > (other.step ?? 1)
    }
}
