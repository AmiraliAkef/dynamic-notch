import SwiftUI

@main
struct DynamicNotchApp: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Also runs when iOS relaunches the app in the background for a
        // Bluetooth event (state restoration).
        Alerts.shared.start()
        MacLink.shared.start()
        CaffeinateRemote.handler = { on in try await MacLink.shared.setCaffeinated(on) }
        PermissionRemote.handler = { id, decision in
            do {
                try await MacLink.shared.answer(id, with: decision)
            } catch MacLink.CommandError.alreadyAnswered {
                // Nothing left to do; the request is gone from the Lock Screen.
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(MacLink.shared)
                .environmentObject(LiveActivityController.shared)
                .environmentObject(Alerts.shared)
                .onOpenURL { url in
                    if let request = PermissionPrompt.id(from: url) {
                        MacLink.shared.openRequest(request)
                    } else {
                        MacLink.shared.pair(with: url)
                    }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            LiveActivityController.shared.startIfNeeded()
            // It may have been changed in Settings.
            Alerts.shared.refreshPermission()
        }
    }
}
