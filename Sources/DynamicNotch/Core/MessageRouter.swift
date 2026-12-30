import Foundation
import SwiftUI

/// Routes socket messages to activity stores.
@MainActor
enum MessageRouter {
    static func handle(_ raw: [String: Any]) {
        // Shells send "" for unset variables.
        let message = raw.filter { !($0.value is String) || !($0.value as! String).isEmpty }

        switch message["kind"] as? String {
        case "claude":
            ClaudeStore.shared.handle(message)
        case "terminal":
            TerminalStore.shared.handle(message)
        case "terminal-quit":
            // `notch send '{"kind":"terminal-quit","pid":123}'`
            if let pid = message["pid"] as? Int,
               let session = TerminalStore.shared.sessions.first(where: { $0.pid == Int32(pid) }) {
                TerminalStore.shared.quit(session)
            }
        case "timer":
            guard Settings.shared.bool(Settings.Key.timers) else { return }
            TimerStore.shared.handle(action: message["action"] as? String ?? "", message: message)
        case "stopwatch":
            guard Settings.shared.bool(Settings.Key.timers) else { return }
            TimerStore.shared.handleStopwatch(action: message["action"] as? String ?? "start")
        case "notify":
            NotchModel.shared.show(Banner(icon: .symbol(message["icon"] as? String ?? "terminal"),
                                          title: message["title"] as? String ?? "",
                                          subtitle: message["subtitle"] as? String,
                                          duration: message["seconds"] as? Double ?? 4))
        case "showcase":
            Demo.showcase()
        case "expand":
            let tab = (message["tab"] as? String).flatMap(NotchTab.init(rawValue:))
            NotchModel.shared.expand(tab: tab)
        case "snapshot":
            if let path = message["path"] as? String { AppDelegate.shared?.windowController?.snapshot(to: path) }
        case "install":
            switch message["what"] as? String {
            case "claude": Installer.installClaudeHooks()
            case "shell": Installer.installShellHook()
            case "cli": Installer.installCLI()
            default: break
            }
        case "debug":
            // Debug: dump internal state to a file.
            guard let path = message["path"] as? String else { return }
            let dump: [String: Any] = [
                "activities": NotchModel.shared.activities.map(\.id),
                "clockStatus": ClockTimerWatcher.shared.status ?? "ok",
                "clockTimers": ClockTimerWatcher.shared.timers.map { "\($0.id) \($0.remaining())" },
                "clockEnabled": Settings.shared.bool(Settings.Key.clockTimers),
                "clockProbe": ClockDatabaseReader.probe(),
                "mediaPlaying": NowPlayingStore.shared.info.isPlaying,
                "mediaBundle": NowPlayingStore.shared.info.bundleID ?? "none",
                "audioLevels": AudioVisualizer.shared.levels.current(count: LevelStore.bandCount)?
                    .map { (Double($0) * 100).rounded() / 100 } ?? "not live",
            ]
            try? JSONSerialization.data(withJSONObject: dump, options: .prettyPrinted).write(to: URL(fileURLWithPath: path))
        case "state":
            // Debug: force a mode for snapshots.
            let model = NotchModel.shared
            if let tab = (message["tab"] as? String).flatMap(NotchTab.init(rawValue:)) { model.selectedTab = tab }
            if let expanded = message["expanded"] as? Bool { expanded ? model.expand(tab: model.selectedTab) : model.collapse() }
        default:
            break
        }
    }

    /// Messages whose sender waits for an answer on `reply`.
    static func handle(_ message: [String: Any], reply: SocketReply) {
        switch message["kind"] as? String {
        case "permission":
            PermissionStore.shared.add(message, reply: reply)
        default:
            reply.send([:])
        }
    }

    static func performBannerAction(_ id: String) {
        if id.hasPrefix("timer.stop."), let uuid = UUID(uuidString: String(id.dropFirst("timer.stop.".count))) {
            TimerStore.shared.cancel(uuid)
        } else if id.hasPrefix(ClaudeStore.openAction) {
            let session = String(id.dropFirst(ClaudeStore.openAction.count))
            activateApp(bundleID: ClaudeStore.shared.sessions.first { $0.id == session }?.hostBundle)
        }
        NotchModel.shared.dismissBanners(actionID: id)
    }
}
