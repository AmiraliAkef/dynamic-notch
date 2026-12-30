import SwiftUI

/// Sends an answer to the Mac and tracks how that went.
@MainActor
final class RequestAnswer: ObservableObject {
    @Published private(set) var sending: PermissionDecision?
    @Published private(set) var error: String?

    func send(_ decision: PermissionDecision, to prompt: PermissionPrompt) {
        track(decision) { try await MacLink.shared.answer(prompt.id, with: decision) }
    }

    /// Answers a question with the chosen options or the user's own words.
    func send(choices: [Int], text: String?, to prompt: PermissionPrompt) {
        track(.answer) { try await MacLink.shared.answer(prompt.id, choices: choices, text: text) }
    }

    private func track(_ decision: PermissionDecision, _ work: @escaping @MainActor () async throws -> Void) {
        guard sending == nil else { return }
        sending = decision
        error = nil
        Task {
            do {
                try await work()
            } catch {
                self.error = error.localizedDescription
            }
            sending = nil
        }
    }
}

/// Deny and Allow, with a spinner on the one being sent.
private struct AnswerButtons: View {
    var prompt: PermissionPrompt
    @ObservedObject var answer: RequestAnswer
    var height: CGFloat = 44

    var body: some View {
        HStack(spacing: height > 44 ? 7 : 10) {
            button("Deny", .deny)
            button("Allow", .allow)
        }
        .disabled(answer.sending != nil)
    }

    private func button(_ title: String, _ decision: PermissionDecision) -> some View {
        Button { answer.send(decision, to: prompt) } label: {
            if answer.sending == decision {
                ProgressView().tint(decision == .allow ? PhoneTheme.onAttention : nil)
            } else {
                Text(title)
            }
        }
        .buttonStyle(AnswerButtonStyle(isMain: decision == .allow, height: height))
        .accessibilityLabel(title)
    }
}

/// Sits at the top of the app's first screen while something is waiting.
struct RequestCard: View {
    var prompt: PermissionPrompt
    var more: Int
    var onOpen: () -> Void
    @StateObject private var answer = RequestAnswer()

    var body: some View {
        VStack(spacing: 12) {
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    HandBadge(size: 40)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("\(prompt.project) needs you").font(.headline)
                        Text(more > 0 ? "\(prompt.publicTitle), \(more) more waiting" : prompt.publicTitle)
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the full request")

            switch prompt.kind {
            case .permission: permission
            case .question:
                if !prompt.detail.isEmpty {
                    Text(prompt.detail)
                        .font(.subheadline)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button("Answer", action: onOpen).buttonStyle(AnswerButtonStyle(isMain: true))
            case .notice: EmptyView()
            }
        }
        .padding(14)
    }

    @ViewBuilder private var permission: some View {
        Group {
            if !prompt.detail.isEmpty {
                Text(prompt.oneLine)
                    .font(.subheadline.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            AnswerButtons(prompt: prompt, answer: answer)
            if let error = answer.error { ErrorLabel(text: error) }
        }
    }
}

struct ErrorLabel: View {
    var text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The page for whatever Claude is waiting on. It stays open between the
/// questions of one set, and closes when the request is answered or gone.
/// It never swaps in an unrelated request, which a tap meant for the last one
/// could then allow.
struct RequestPage: View {
    var close: () -> Void
    @EnvironmentObject private var link: MacLink
    @State private var shown: PermissionPrompt?
    @State private var isWaitingForNext = false

    var body: some View {
        Group {
            if isWaitingForNext {
                ProgressView("Getting the next question…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground))
                    .task {
                        try? await Task.sleep(for: .seconds(5))
                        if !Task.isCancelled { close() }
                    }
            } else if let shown {
                Group {
                    switch shown.kind {
                    case .permission: RequestDetailView(prompt: shown)
                    case .question: QuestionView(prompt: shown)
                    case .notice: NoticeView(prompt: shown)
                    }
                }
                // A new question starts with nothing chosen.
                .id(shown.id)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: link.prompt, initial: true) { _, prompt in follow(prompt) }
    }

    private func follow(_ prompt: PermissionPrompt?) {
        guard let last = shown else { return shown = prompt }
        if let prompt, prompt.id == last.id || prompt.continues(last) {
            shown = prompt
            isWaitingForNext = false
        } else if prompt == nil, last.hasNextStep {
            isWaitingForNext = true
        } else {
            close()
        }
    }
}

/// The hand, who needs you and why, at the top of a request's page.
private struct RequestHeader: View {
    var project: String
    var detail: String

    var body: some View {
        Section {
            VStack(spacing: 2) {
                HandBadge(size: 56).padding(.bottom, 12)
                Text("\(project) needs you").font(.title2.bold())
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
        }
    }
}

/// Something that can only be answered on the Mac.
private struct NoticeView: View {
    var prompt: PermissionPrompt

    var body: some View {
        List {
            RequestHeader(project: prompt.project, detail: prompt.publicTitle)
            if !prompt.detail.isEmpty {
                Section { Text(prompt.detail).font(.subheadline).textSelection(.enabled) }
            }
            Section {
                LabeledContent("Waiting") { LiveTimer(since: prompt.since) }
            } footer: {
                Text("Claude needs an answer that can't be given from your iPhone.")
            }
        }
    }
}

/// A question from Claude: pick from its options, or type an answer.
private struct QuestionView: View {
    var prompt: PermissionPrompt
    @StateObject private var answer = RequestAnswer()
    @State private var chosen: Set<Int> = []
    @State private var text = ""
    /// Whether the typed answer is the one to send, instead of `chosen`.
    @State private var usesText = false
    @FocusState private var isTyping: Bool

    private var options: [PermissionPrompt.Option] { prompt.options ?? [] }
    private var isMulti: Bool { prompt.multiSelect == true }
    private var typed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isTooLong: Bool { !MacLink.fits(typed) }
    private var canSend: Bool {
        answer.sending == nil && (usesText ? !typed.isEmpty && !isTooLong : !chosen.isEmpty)
    }

    var body: some View {
        List {
            RequestHeader(project: prompt.project, detail: subtitle)
            Section {
                Text(prompt.detail).font(.headline).textSelection(.enabled)
            } header: {
                if let note = prompt.note, !note.isEmpty { Text(note) }
            }
            if !options.isEmpty {
                Section {
                    ForEach(options.indices, id: \.self) { row($0) }
                } footer: {
                    if isMulti { Text("Choose one or more.") }
                }
            }
            Section {
                HStack(alignment: .top, spacing: 12) {
                    if !options.isEmpty { mark(isOn: usesText, isRound: true) }
                    TextField(options.isEmpty ? "Your answer" : "Or type your own answer", text: $text, axis: .vertical)
                        .lineLimit(1...5)
                        .focused($isTyping)
                }
            }
            if let error = answer.error {
                Section { ErrorLabel(text: error) }
            }
            Section {
                LabeledContent("Waiting") { LiveTimer(since: prompt.since) }
            }
        }
        .disabled(answer.sending != nil)
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: isTyping) { _, isTyping in
            // Leaving the field empty goes back to the options.
            usesText = isTyping || !typed.isEmpty && usesText
        }
        .safeAreaInset(edge: .bottom) {
            Button(action: send) {
                if answer.sending != nil {
                    ProgressView().tint(PhoneTheme.onAttention)
                } else {
                    // Here, because the keyboard covers what's below the field.
                    Text(usesText && isTooLong ? "Too long to send" : "Send")
                }
            }
            .buttonStyle(AnswerButtonStyle(isMain: canSend || answer.sending != nil, height: 50))
            .accessibilityLabel(usesText && isTooLong ? "Too long to send" : "Send answer")
            .disabled(!canSend)
            .padding(7)
            .modifier(AnswerTray())
            .padding(.horizontal, 16)
        }
    }

    private var subtitle: String {
        guard let step = prompt.step, let steps = prompt.steps, steps > 1 else { return prompt.publicTitle }
        return "\(prompt.publicTitle), \(step) of \(steps)"
    }

    private func row(_ index: Int) -> some View {
        let isOn = !usesText && chosen.contains(index)
        return Button { choose(index) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                mark(isOn: isOn, isRound: !isMulti)
                VStack(alignment: .leading, spacing: 2) {
                    Text(options[index].label)
                    if let about = options[index].about, !about.isEmpty {
                        Text(about).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func mark(isOn: Bool, isRound: Bool) -> some View {
        Image(systemName: isRound ? (isOn ? "largecircle.fill.circle" : "circle")
              : (isOn ? "checkmark.square.fill" : "square"))
            .foregroundStyle(isOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .accessibilityHidden(true)
    }

    private func choose(_ index: Int) {
        // The typed text stays, in case they come back to it.
        usesText = false
        isTyping = false
        if !isMulti {
            chosen = [index]
        } else if chosen.contains(index) {
            chosen.remove(index)
        } else {
            chosen.insert(index)
        }
    }

    private func send() {
        isTyping = false
        if usesText {
            answer.send(choices: [], text: typed, to: prompt)
        } else {
            answer.send(choices: chosen.sorted(), text: nil, to: prompt)
        }
    }
}

/// A full permission request, with the answers floating at the bottom.
private struct RequestDetailView: View {
    var prompt: PermissionPrompt
    @StateObject private var answer = RequestAnswer()

    var body: some View {
        List {
            RequestHeader(project: prompt.project,
                          detail: prompt.note ?? "Claude needs your permission to use \(prompt.tool)")
            if !prompt.detail.isEmpty {
                Section(prompt.tool == "Bash" ? "Command" : prompt.title) {
                    Text(prompt.detail).font(.subheadline.monospaced()).textSelection(.enabled)
                }
            }
            Section {
                LabeledContent("Waiting") { LiveTimer(since: prompt.since) }
            }
            if let error = answer.error {
                Section { ErrorLabel(text: error) }
            }
            if prompt.canAlwaysAllow {
                Section {
                    Button { answer.send(.always, to: prompt) } label: {
                        Group {
                            if answer.sending == .always { ProgressView() } else { Text("Always allow") }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .tint(.primary)
                    .disabled(answer.sending != nil)
                } footer: {
                    Text("Allows this, and saves the rule Claude Code suggested so it stops asking for requests like it.")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            AnswerButtons(prompt: prompt, answer: answer, height: 50)
                .padding(7)
                .modifier(AnswerTray())
                .padding(.horizontal, 16)
        }
    }
}

private struct AnswerTray: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content.background(.bar, in: Capsule())
        }
        #else
        content.background(.bar, in: Capsule())
        #endif
    }
}
