import Foundation
import UIKit
import UserNotifications

/// Tells the user once about everything Claude is waiting for: through the
/// Live Activity when it can alert, otherwise with a local notification.
///
/// iOS ends a Live Activity after about 8 hours and doesn't let the app start
/// one from the background. Local notifications can always be posted, also
/// while the app is only awake for a Bluetooth update.
@MainActor
final class Alerts: NSObject, ObservableObject {
    static let shared = Alerts()

    @Published private(set) var permission: UNAuthorizationStatus?

    /// Something Claude is waiting for. Notifications can show on a locked
    /// iPhone, so it never has more than the project and the kind of request.
    struct Need {
        var key: String
        var project: String
        var title: String
        /// The request that opens in the app, once it's been read.
        var request: UInt32?
        var isPermission = false
    }

    private let center = UNUserNotificationCenter.current()
    /// Alerted already. Kept across launches, because iOS relaunches the app
    /// in the background for Bluetooth. Newest last.
    private var alerted = UserDefaults.standard.stringArray(forKey: "alerts.alerted") ?? []
    /// Notifications that may still be showing.
    private var posted = Set(UserDefaults.standard.stringArray(forKey: "alerts.posted") ?? [])
    /// When something without a readable request was first seen.
    private var unreadSince: [String: Date] = [:]
    /// How long a request gets to arrive before a plain "needs you" alert.
    private static let grace: TimeInterval = 4

    private static let category = "permission"
    private static let allowAction = "allow", denyAction = "deny"

    /// Call before the app finishes launching, or taps that launch it are lost.
    func start() {
        center.delegate = self
        // Both need Face ID or the passcode on a locked iPhone.
        let deny = UNNotificationAction(identifier: Self.denyAction, title: "Deny", options: .authenticationRequired)
        let allow = UNNotificationAction(identifier: Self.allowAction, title: "Allow", options: .authenticationRequired)
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [allow, deny],
                                                                 intentIdentifiers: [])])
        refreshPermission()
    }

    // MARK: Permission

    func refreshPermission() {
        Task { permission = await center.notificationSettings().authorizationStatus }
    }

    /// Shows iOS's question; it only ever appears once.
    func askPermission() {
        Task {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            permission = await center.notificationSettings().authorizationStatus
        }
    }

    // MARK: Alerting

    /// Call for every status from the Mac. Returns the alert the Live Activity
    /// should make, if any; notifications are posted from here.
    func update(status: AgentStatus, prompt: PermissionPrompt?, activityCanAlert: Bool) -> Need? {
        var due: [Need] = []
        var current: Set<String> = []
        var unread: [Need] = []

        var covered: Int?
        if let prompt {
            let key = Self.key(prompt.id)
            current.insert(key)
            covered = status.waitingAgent(for: prompt)
            let need = Need(key: key, project: prompt.project, title: prompt.publicTitle, request: prompt.id,
                            isPermission: prompt.kind == .permission)
            let agentKey = covered.map { Self.key(status.agents[$0]) }
            if !alerted.contains(key) {
                if (prompt.step ?? 1) > 1, UIApplication.shared.applicationState == .active {
                    // The next question of a set that's being answered here.
                } else if let agentKey, alerted.contains(agentKey), !alerted.contains(Self.coveredKey(agentKey)) {
                    // Already alerted without its details: only fill them in.
                    if posted.contains(agentKey) { post(need, quietly: true) }
                } else {
                    due.append(need)
                }
                markAlerted(key)
            }
            // Once answered, the agent may count as waiting a little longer.
            if let agentKey {
                markAlerted(agentKey)
                markAlerted(Self.coveredKey(agentKey))
            }
        }
        for (index, agent) in status.agents.enumerated() where agent.state == .waiting && index != covered {
            let key = Self.key(agent)
            current.insert(key)
            unread.append(Need(key: key, project: agent.project, title: "Claude is waiting for you"))
        }
        if prompt == nil, unread.isEmpty, let id = status.pendingRequest {
            current.insert(Self.key(id))
            unread.append(Need(key: Self.key(id), project: "Claude", title: "Claude is waiting for you"))
        }

        // Without details: wait a moment, they usually follow.
        unread.removeAll { alerted.contains($0.key) }
        let waiting = unread
        unreadSince = unreadSince.filter { entry in waiting.contains { $0.key == entry.key } }
        for need in unread {
            if let since = unreadSince[need.key] {
                guard Date.now.timeIntervalSince(since) >= Self.grace else { continue }
                due.append(need)
                markAlerted(need.key)
                unreadSince[need.key] = nil
            } else {
                unreadSince[need.key] = .now
                Background.run(after: Self.grace + 0.1) { MacLink.shared.updateActivity() }
            }
        }

        remove(posted.subtracting(current))
        guard !activityCanAlert else { return due.first }
        for need in due { post(need) }
        return nil
    }

    private static func key(_ request: UInt32) -> String { "request-\(request)" }
    private static func key(_ agent: AgentStatus.Agent) -> String {
        "agent-\(agent.project)-\(Int(agent.since.timeIntervalSince1970.rounded()))"
    }
    /// Marks that an agent's plain alert was followed by a real request, so
    /// the next one from the same agent alerts again.
    private static func coveredKey(_ agentKey: String) -> String { agentKey + "-covered" }

    private func markAlerted(_ key: String) {
        guard !alerted.contains(key) else { return }
        alerted = Array((alerted + [key]).suffix(100))
        UserDefaults.standard.set(alerted, forKey: "alerts.alerted")
    }

    private func post(_ need: Need, quietly: Bool = false) {
        let content = UNMutableNotificationContent()
        content.title = "\(need.project) needs you"
        content.body = need.title
        if quietly { content.interruptionLevel = .passive } else { content.sound = .default }
        if let request = need.request { content.userInfo = ["request": Int(request)] }
        if need.isPermission { content.categoryIdentifier = Self.category }
        posted.insert(need.key)
        savePosted()
        center.add(UNNotificationRequest(identifier: need.key, content: content, trigger: nil)) { error in
            if let error { print("Couldn't post the notification: \(error)") }
        }
    }

    private func remove(_ keys: Set<String>) {
        guard !keys.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: Array(keys))
        center.removePendingNotificationRequests(withIdentifiers: Array(keys))
        posted.subtract(keys)
        savePosted()
    }

    private func savePosted() {
        UserDefaults.standard.set(Array(posted), forKey: "alerts.posted")
    }

    /// Answers from a notification's button. If that fails, a new notification
    /// says so, because the first one is gone by then.
    private func answer(_ id: UInt32, with decision: PermissionDecision, project: String) async {
        do {
            try await MacLink.shared.answer(id, with: decision)
        } catch MacLink.CommandError.alreadyAnswered {
            // Nothing left to do.
        } catch {
            post(Need(key: Self.key(id), project: project, title: "Your answer didn't reach your Mac. Tap to try again.",
                      request: id, isPermission: true))
        }
    }
}

extension Alerts: UNUserNotificationCenterDelegate {
    /// While the app is open the request is already on screen.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let content = response.notification.request.content
        let request = (content.userInfo["request"] as? Int).map { UInt32($0) }
        let project = content.title.replacingOccurrences(of: " needs you", with: "")
        let action = response.actionIdentifier
        // Finish on the main thread, and only after the answer was sent: iOS
        // may suspend the app right after.
        Task { @MainActor in
            defer { completionHandler() }
            guard let request else { return }
            switch action {
            case Self.allowAction: await self.answer(request, with: .allow, project: project)
            case Self.denyAction: await self.answer(request, with: .deny, project: project)
            case UNNotificationDefaultActionIdentifier: MacLink.shared.openRequest(request)
            default: break
            }
        }
    }
}

/// Keeps the app awake for a few seconds of work after a Bluetooth update.
@MainActor
enum Background {
    static func run(after delay: TimeInterval, _ work: @escaping @MainActor () -> Void) {
        // In a task, because UIApplication doesn't exist yet in the app's init.
        Task { @MainActor in
            var id = UIBackgroundTaskIdentifier.invalid
            let end: @MainActor @Sendable () -> Void = {
                UIApplication.shared.endBackgroundTask(id)
                id = .invalid
            }
            id = UIApplication.shared.beginBackgroundTask(expirationHandler: end)
            try? await Task.sleep(for: .seconds(delay))
            work()
            if id != .invalid { end() }
        }
    }
}
