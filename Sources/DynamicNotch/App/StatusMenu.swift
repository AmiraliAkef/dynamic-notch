import AppKit
import Combine
import SwiftUI

/// Menu bar icon with settings, setup and demo actions.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var actions: [ObjectIdentifier: () -> Void] = [:]
    private var subscriptions: Set<AnyCancellable> = []

    func install() {
        // The notch, with a dot while Claude is waiting, or a cup while
        // Caffeinated mode keeps the Mac awake. Waiting wins.
        CaffeinateController.shared.$isOn
            .combineLatest(ClaudeStore.shared.$sessions.map { $0.contains { $0.state == .waiting } })
            .removeDuplicates { $0 == $1 }
            .sink { [weak self] on, waiting in self?.setIcon(caffeinated: on, waiting: waiting) }
            .store(in: &subscriptions)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
    }

    private func setIcon(caffeinated: Bool, waiting: Bool) {
        guard let button = item.button else { return }
        let image = caffeinated && !waiting
            ? NSImage(systemSymbolName: "cup.and.saucer.fill", accessibilityDescription: nil)
            : Self.notchImage(waiting: waiting)
        image?.accessibilityDescription = waiting ? "Dynamic Notch, Claude needs you"
            : caffeinated ? "Dynamic Notch, Caffeinated" : "Dynamic Notch"
        image?.isTemplate = true
        button.image = image
    }

    /// The app icon's notch, with its dot below while Claude is waiting.
    private static func notchImage(waiting: Bool) -> NSImage {
        NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            // Without the dot, the notch is a little taller and centered.
            let top: CGFloat = waiting ? 1.5 : 3, drop: CGFloat = waiting ? 4.9 : 5.6
            let bend = top + drop, base = bend + 3.4
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 2.2, y: top))
            path.curve(to: NSPoint(x: 3.6, y: top + 1.4), controlPoint1: NSPoint(x: 3.2, y: top),
                       controlPoint2: NSPoint(x: 3.6, y: top + 0.5))
            path.line(to: NSPoint(x: 3.6, y: bend))
            path.curve(to: NSPoint(x: 6.9, y: base), controlPoint1: NSPoint(x: 3.6, y: bend + 2.2),
                       controlPoint2: NSPoint(x: 4.9, y: base))
            path.line(to: NSPoint(x: 11.1, y: base))
            path.curve(to: NSPoint(x: 14.4, y: bend), controlPoint1: NSPoint(x: 13.1, y: base),
                       controlPoint2: NSPoint(x: 14.4, y: bend + 2.2))
            path.line(to: NSPoint(x: 14.4, y: top + 1.4))
            path.curve(to: NSPoint(x: 15.8, y: top), controlPoint1: NSPoint(x: 14.4, y: top + 0.5),
                       controlPoint2: NSPoint(x: 14.8, y: top))
            path.close()
            if waiting { path.appendOval(in: NSRect(x: 6.4, y: 11.6, width: 5.2, height: 5.2)) }
            NSColor.black.setFill()
            path.fill()
            return true
        }
    }

    // Rebuilt on open so checkmarks reflect current state.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        actions.removeAll()
        let settings = Settings.shared

        let activities = NSMenu()
        for (title, key) in [("Now Playing", Settings.Key.media),
                             ("Timers", Settings.Key.timers),
                             ("Clock app timers", Settings.Key.clockTimers),
                             ("Claude Code", Settings.Key.claude),
                             ("Terminal commands", Settings.Key.terminal),
                             ("Charging & battery", Settings.Key.battery),
                             ("Bluetooth devices", Settings.Key.bluetooth)] {
            activities.addItem(toggle(title, settings.bool(key)) { settings.set(key, !settings.bool(key)) })
        }
        let activitiesItem = NSMenuItem(title: "Activities", action: nil, keyEquivalent: "")
        activitiesItem.submenu = activities
        menu.addItem(activitiesItem)

        menu.addItem(toggle("Show two activities side by side", settings.bool(Settings.Key.splitActivities)) {
            settings.set(Settings.Key.splitActivities, !settings.bool(Settings.Key.splitActivities))
        })
        menu.addItem(toggle("Sync equalizer to audio", settings.bool(Settings.Key.liveVisualizer)) {
            settings.set(Settings.Key.liveVisualizer, !settings.bool(Settings.Key.liveVisualizer))
        })
        menu.addItem(toggle("Pop-up banners", settings.bannersEnabled) {
            settings.set(Settings.Key.banners, !settings.bannersEnabled)
        })
        menu.addItem(toggle("Expand on hover", settings.hoverToExpand) {
            settings.set(Settings.Key.hoverToExpand, !settings.hoverToExpand)
        })
        menu.addItem(toggle("Answer Claude Code requests in the notch", settings.bool(Settings.Key.notchPermissions)) {
            settings.set(Settings.Key.notchPermissions, !settings.bool(Settings.Key.notchPermissions))
        })
        let delays = NSMenu()
        for (title, value) in [("Instant", 0.0), ("Short", 0.15), ("Long", 0.5)] {
            delays.addItem(toggle(title, abs(settings.hoverDelay - value) < 0.01) {
                settings.set(Settings.Key.hoverDelay, value)
            })
        }
        let delayItem = NSMenuItem(title: "Hover delay", action: nil, keyEquivalent: "")
        delayItem.submenu = delays
        menu.addItem(delayItem)

        let thresholds = NSMenu()
        for seconds in [5.0, 10, 30, 60] {
            thresholds.addItem(toggle("\(Int(seconds)) seconds", settings.terminalThreshold == seconds) {
                settings.set(Settings.Key.terminalThreshold, seconds)
            })
        }
        let thresholdItem = NSMenuItem(title: "Show commands longer than", action: nil, keyEquivalent: "")
        thresholdItem.submenu = thresholds
        menu.addItem(thresholdItem)

        menu.addItem(.separator())
        addCaffeinateItems(to: menu)
        addPhoneItems(to: menu)

        menu.addItem(.separator())
        menu.addItem(action(Installer.claudeHooksNeedUpdate ? "Update Claude Code hooks"
                                : Installer.claudeHooksInstalled ? "Reinstall Claude Code hooks" : "Install Claude Code hooks…") {
            Installer.installClaudeHooks()
        })
        menu.addItem(action(Installer.shellHookInstalled ? "Update shell integration" : "Install shell integration (zsh)") {
            Installer.installShellHook()
        })
        menu.addItem(action("Install `notch` command…") { Installer.installCLI() })
        menu.addItem(toggle("Launch at login", Installer.launchesAtLogin) {
            Installer.setLaunchAtLogin(!Installer.launchesAtLogin)
        })

        if settings.bool(Settings.Key.clockTimers) {
            if ClockTimerWatcher.shared.needsAccess {
                menu.addItem(action("Allow Full Disk Access for Clock timers…") {
                    ClockTimerWatcher.openFullDiskAccessSettings()
                })
            } else if let status = ClockTimerWatcher.shared.status {
                let info = NSMenuItem(title: "Clock timers: \(status)", action: nil, keyEquivalent: "")
                info.isEnabled = false
                menu.addItem(info)
            }
        }

        menu.addItem(.separator())
        let demo = NSMenu()
        let showcase = action(Demo.isShowcasing ? "Showcase running…" : "Showcase everything") { Demo.showcase() }
        showcase.isEnabled = !Demo.isShowcasing
        demo.addItem(showcase)
        demo.addItem(.separator())
        demo.addItem(action("1-minute timer") { TimerStore.shared.start(duration: 60, label: "Demo timer") })
        demo.addItem(action("10-second timer") { TimerStore.shared.start(duration: 10) })
        demo.addItem(action("Claude Code session") { Demo.claude() })
        demo.addItem(action("Finished command") { Demo.terminal() })
        demo.addItem(action("Banner") {
            NotchModel.shared.show(Banner(icon: .symbol("sparkles"), title: "Hello from the notch",
                                          subtitle: "This is a banner", duration: 3))
        })
        demo.addItem(action("Device connected") { NotchModel.shared.show(Demo.deviceCard()) })
        demo.addItem(action("Charger connected") {
            var battery = BatteryMonitor.shared.state ?? BatteryState(percent: 64, onAC: true, isCharging: true)
            battery.onAC = true
            battery.isCharging = battery.percent < 100
            NotchModel.shared.show(battery.banner)
        })
        let demoItem = NSMenuItem(title: "Try it", action: nil, keyEquivalent: "")
        demoItem.submenu = demo
        menu.addItem(demoItem)

        menu.addItem(.separator())
        menu.addItem(action("Quit Dynamic Notch") { NSApp.terminate(nil) })
    }

    private func addCaffeinateItems(to menu: NSMenu) {
        let caffeinate = CaffeinateController.shared
        let settings = Settings.shared
        guard caffeinate.isSetUp else {
            menu.addItem(action("Set up Caffeinated mode…") { caffeinate.setUp() })
            return
        }
        var title = "Caffeinated mode (lid closed)"
        if caffeinate.isOn, let until = caffeinate.until {
            title += " · until \(until.formatted(date: .omitted, time: .shortened))"
        }
        menu.addItem(toggle(title, caffeinate.isOn) { caffeinate.toggle() })

        let durations = NSMenu()
        for (title, value) in [("Never (turn off myself)", CaffeinateController.indefinitely),
                               ("When agents finish", CaffeinateController.untilAgentsFinish),
                               ("After 1 hour", 3600.0), ("After 2 hours", 7200.0), ("After 4 hours", 14400.0)] {
            durations.addItem(toggle(title, settings.caffeinateDuration == value) {
                settings.set(Settings.Key.caffeinateDuration, value)
            })
        }
        durations.addItem(.separator())
        for percent in [10, 20, 30] {
            durations.addItem(toggle("When battery is below \(percent)%", settings.caffeinateMinBattery == percent) {
                settings.set(Settings.Key.caffeinateMinBattery, percent)
            })
        }
        durations.addItem(.separator())
        durations.addItem(action("Remove Caffeinated mode setup…") { caffeinate.removeSetup() })
        let durationItem = NSMenuItem(title: "Turn off Caffeinated mode", action: nil, keyEquivalent: "")
        durationItem.submenu = durations
        menu.addItem(durationItem)
    }

    private func addPhoneItems(to menu: NSMenu) {
        let beacon = StatusBeacon.shared
        let settings = Settings.shared
        menu.addItem(toggle("iPhone indicator", settings.bool(Settings.Key.phoneBeacon)) {
            settings.set(Settings.Key.phoneBeacon, !settings.bool(Settings.Key.phoneBeacon))
        })
        if settings.bool(Settings.Key.phoneBeacon) {
            let info = NSMenuItem(title: "    \(beacon.statusDescription)", action: nil, keyEquivalent: "")
            info.isEnabled = false
            menu.addItem(info)
            menu.addItem(toggle("    Answer permission requests on iPhone", settings.bool(Settings.Key.phonePermissions)) {
                settings.set(Settings.Key.phonePermissions, !settings.bool(Settings.Key.phonePermissions))
            })
            menu.addItem(action("    Pair iPhone…") { beacon.showPairing() })
        }
    }

    private func action(_ title: String, _ handler: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(run(_:)), keyEquivalent: "")
        item.target = self
        actions[ObjectIdentifier(item)] = handler
        return item
    }

    private func toggle(_ title: String, _ on: Bool, _ handler: @escaping () -> Void) -> NSMenuItem {
        let item = action(title, handler)
        item.state = on ? .on : .off
        return item
    }

    @objc private func run(_ sender: NSMenuItem) {
        actions[ObjectIdentifier(sender)]?()
    }
}

/// Fake events for trying the notch without setting anything up.
@MainActor
enum Demo {
    /// An AirPods Pro card with made-up battery levels, using macOS's own
    /// product image for that model (vendor 76 = Apple, product 8231).
    static func deviceCard() -> Banner {
        let image = DeviceImages.icon(vendor: 76, product: 8231, kind: .earbuds)
        return Banner(icon: image, title: "AirPods Pro", subtitle: "Connected", duration: 4,
                      card: Banner.Card(image: image, gauges: [Banner.Gauge(label: "Left", percent: 82),
                                                               Banner.Gauge(label: "Right", percent: 80),
                                                               Banner.Gauge(label: "Case", percent: 45,
                                                                            charging: true)]))
    }

    static func claude() {
        let session = "demo-\(Int.random(in: 1000...9999))"
        let base: [String: Any] = ["kind": "claude", "session": session, "cwd": NSHomeDirectory() + "/demo-project"]
        let steps: [(Double, [String: Any])] = [
            (0, ["event": "UserPromptSubmit"]),
            (2, ["event": "PreToolUse", "tool": "Bash"]),
            (5, ["event": "Notification", "notificationType": "permission_prompt",
                 "message": "Claude needs your permission to use Bash"]),
            (10, ["event": "PostToolUse", "tool": "Bash"]),
            (14, ["event": "Stop"]),
        ]
        for (delay, step) in steps {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                MessageRouter.handle(base.merging(step) { $1 })
            }
        }
    }

    private static var showcaseTask: Task<Void, Never>?
    static var isShowcasing: Bool { showcaseTask != nil }

    /// Everything at once, for showing the app off: music, two Claude sessions
    /// (one asking for permission, which also reaches the iPhone), a timer, a
    /// long build, system banners and the expanded notch. About a minute long.
    /// Nothing real changes: Caffeinated mode, the battery and Bluetooth
    /// only appear as banners.
    static func showcase() {
        guard showcaseTask == nil else { return }
        showcaseTask = Task { @MainActor in
            defer { showcaseTask = nil }
            let model = NotchModel.shared
            let web = "showcase-web-\(Int.random(in: 1000...9999))"
            let api = "showcase-api-\(Int.random(in: 1000...9999))"
            @MainActor func claude(_ session: String, _ project: String, _ step: [String: Any]) {
                let base: [String: Any] = ["kind": "claude", "session": session, "hostBundle": "com.apple.Terminal",
                                           "cwd": NSHomeDirectory() + "/" + project]
                MessageRouter.handle(base.merging(step) { $1 })
            }
            func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

            model.show(Banner(icon: .symbol("sparkles"), title: "Dynamic Notch",
                              subtitle: "Here's everything it does", duration: 3))
            await wait(2)

            // Music, then a Claude session beside it (split mode).
            let playedMusic = NowPlayingStore.shared.startDemo()
            await wait(3)
            claude(web, "web-app", ["event": "UserPromptSubmit"])
            claude(web, "web-app", ["event": "PreToolUse", "tool": "Edit"])
            await wait(3)

            // A timer and a long-running build.
            TimerStore.shared.start(duration: 60, label: "Showcase")
            await wait(2)
            let pid = Int32.max - Int32.random(in: 0..<1000)
            TerminalStore.shared.startDemo(pid: pid, command: "npm run build", ranFor: 14)
            await wait(3)

            // System banners.
            if let battery = BatteryMonitor.shared.state {
                model.show(battery.banner)
                await wait(3.5)
            }
            model.show(deviceCard())
            await wait(4.5)

            // A second session asks for permission; answer it on the iPhone.
            claude(api, "api-server", ["event": "UserPromptSubmit"])
            claude(api, "api-server", ["event": "PreToolUse", "tool": "Bash"])
            PermissionStore.shared.addDemo(session: api, project: "api-server", tool: "Bash",
                                           detail: "npm run migrate -- --env staging",
                                           note: "Run the database migrations")
            claude(api, "api-server", ["event": "Notification", "notificationType": "permission_prompt",
                                       "message": "Claude needs your permission to use Bash"])
            await wait(5.5)
            model.show(Banner(icon: .symbol("cup.and.saucer.fill"), title: "Caffeinated mode",
                              subtitle: "Keeps working with the lid closed", duration: 3))
            await wait(3.5)

            // Open the notch on the Claude sessions.
            model.expand(tab: .claude)
            await wait(6)
            model.collapse()
            await wait(2)

            // Wrap up: the build passes, both sessions finish.
            TerminalStore.shared.finishDemo(pid: pid)
            await wait(6)
            PermissionStore.shared.answeredElsewhere(session: api)
            claude(api, "api-server", ["event": "PostToolUse", "tool": "Bash"])
            await wait(2)
            claude(api, "api-server", ["event": "Stop"])
            await wait(4.5)
            claude(web, "web-app", ["event": "Stop"])
            await wait(4.5)
            if playedMusic { NowPlayingStore.shared.endDemo() }
            for session in ClaudeStore.shared.sessions where session.id == web || session.id == api {
                ClaudeStore.shared.forget(session)
            }
            // The timer keeps running and rings as the finale.
        }
    }

    static func terminal() {
        // A pid no real shell will have, so the liveness check can't touch one.
        let pid = Int32.max - Int32.random(in: 0..<1000)
        TerminalStore.shared.handle(["kind": "terminal", "event": "start", "pid": Int(pid), "command": "npm run build",
                                     "hostBundle": "com.apple.Terminal"])
        Task { @MainActor in
            // Pretend it started long ago so it counts as long-running.
            try? await Task.sleep(for: .seconds(0.5))
            TerminalStore.shared.finishDemo(pid: pid)
        }
    }
}
