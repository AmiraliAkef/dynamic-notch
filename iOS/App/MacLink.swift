import CoreBluetooth
import CryptoKit
import Foundation

/// Bluetooth LE connection to Dynamic Notch on the Mac.
///
/// With the `bluetooth-central` background mode, iOS keeps the connection
/// while the app is in the background and wakes it for every status the Mac
/// sends, so the Live Activity stays current without push notifications. A
/// pending `connect` never times out, so when the Mac comes back in range iOS
/// reconnects and wakes the app. State restoration relaunches the app for
/// that even if iOS terminated it in the meantime.
@MainActor
final class MacLink: NSObject, ObservableObject {
    static let shared = MacLink()

    enum Connection: Equatable {
        case starting, bluetoothOff, unauthorized, searching, connecting, connected
        /// Connected, but no pairing key yet: scan the QR code on the Mac.
        case notPaired
        /// The Mac's key changed (or another Mac answered): scan the code again.
        case wrongKey
    }

    @Published private(set) var connection: Connection = .starting
    @Published private(set) var status: AgentStatus?
    @Published private(set) var updatedAt: Date?
    @Published private(set) var macName: String? = UserDefaults.standard.string(forKey: "pairedMacName")
    @Published private(set) var lastError: String?
    /// The request Claude Code is waiting on, once it's been read.
    @Published private(set) var prompt: PermissionPrompt?
    /// A request to show as soon as it's been read, after a tap on a
    /// notification or the Live Activity.
    @Published private(set) var requestToOpen: UInt32?
    var isPaired: Bool { key != nil }

    private var key = AgentLinkKey.load()
    private var statusCharacteristic: CBCharacteristic?
    private var commandCharacteristic: CBCharacteristic?
    private var requestCharacteristic: CBCharacteristic?
    /// The request id being read, so a status doesn't trigger a second read.
    private var readingRequest: UInt32?
    /// Tells a read that got no reply apart from a later one.
    private var readCount = 0
    /// The request that couldn't be read, and how often in a row.
    private var failedReads: (request: UInt32, count: Int)?
    private var pendingWrite: CheckedContinuation<Void, Error>?
    private var pendingWriteID = UUID()
    private var pendingAction: AgentCommand.Action?
    #if DEBUG
    private var isDemo = false
    private var demoID: UInt32 = 0
    #endif

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?

    private static let serviceUUID = CBUUID(string: AgentLink.serviceUUID)
    private static let statusUUID = CBUUID(string: AgentLink.statusUUID)
    private static let commandUUID = CBUUID(string: AgentLink.commandUUID)
    private static let requestUUID = CBUUID(string: AgentLink.requestUUID)
    private static let knownMacKey = "knownMac"

    func start() {
        guard central == nil else { return }
        #if DEBUG
        if arguments.contains("-demoStatus") { return startDemo() }
        #endif
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: "DynamicNotch.MacLink"])
    }

    /// Forgets the Mac and searches again (e.g. after pairing with a new one).
    func reconnect() {
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        statusCharacteristic = nil
        commandCharacteristic = nil
        requestCharacteristic = nil
        UserDefaults.standard.removeObject(forKey: Self.knownMacKey)
        findMac()
    }

    var isConnected: Bool { connection == .connected }

    enum CommandError: LocalizedError {
        case notConnected, notPaired, rejected(String), busy, alreadyAnswered, tooLong, needsAnswer

        var errorDescription: String? {
            switch self {
            case .notConnected: "Your Mac isn't connected."
            case .alreadyAnswered: "Already answered on your Mac."
            case .notPaired: "Pair with your Mac first."
            case .rejected(let reason): reason
            case .busy: "Another command is still being sent."
            case .tooLong: "That answer is too long to send."
            case .needsAnswer: "Open the app to answer this one."
            }
        }
    }

    /// Turns Caffeinated mode on the Mac on or off. Waits a few seconds for
    /// the link when the app was just launched in the background for this.
    func setCaffeinated(_ on: Bool) async throws {
        try await send(AgentCommand(action: .caffeinate, on: on))
        // Show the change right away; the Mac's next status confirms it.
        if var status {
            status.caffeinated = on
            apply(status)
        }
    }

    /// Answers a Claude Code permission request. The request disappears
    /// right away; the Mac's next status shows the next one, if any.
    func answer(_ id: UInt32, with decision: PermissionDecision) async throws {
        // Questions and notices can't be allowed or denied.
        if let prompt, prompt.id == id, prompt.kind != .permission { throw CommandError.needsAnswer }
        try await answer(id, AgentCommand(answering: id, with: decision))
    }

    /// Answers a question from Claude with options (indexes into the
    /// prompt's `options`) or with the user's own words.
    func answer(_ id: UInt32, choices: [Int], text: String?) async throws {
        try await answer(id, AgentCommand(answering: id, choices: choices, text: text))
    }

    /// The longest value a Bluetooth characteristic can hold.
    private static let maxCommandBytes = 512

    /// Whether a typed answer can be sent. JSON writes some characters, such
    /// as quotes and line breaks, with more bytes than they have.
    static func fits(_ text: String) -> Bool {
        guard text.utf8.count <= AgentCommand.maxTextBytes,
              let data = try? JSONEncoder().encode(AgentCommand(answering: .max, choices: [], text: text)) else { return false }
        return data.count + AgentLink.sealOverhead <= maxCommandBytes
    }

    private func answer(_ id: UInt32, _ command: AgentCommand) async throws {
        do {
            try await send(command)
        } catch CommandError.alreadyAnswered {
            dropRequest(id)
            throw CommandError.alreadyAnswered
        }
        dropRequest(id)
    }

    private func dropRequest(_ id: UInt32) {
        if prompt?.id == id { prompt = nil }
        guard var status, status.pendingRequest == id else { return }
        status.pendingRequest = nil
        status.pendingRequests = (status.pendingRequests ?? 1) > 1 ? status.pendingRequests! - 1 : nil
        apply(status)
    }

    /// Writes a sealed command. Waits a few seconds for the link when the app
    /// was just launched in the background for this (a Live Activity button).
    private func send(_ command: AgentCommand) async throws {
        #if DEBUG
        if isDemo { return try await demoSend(command) }
        #endif
        guard let key else { throw CommandError.notPaired }
        for _ in 0..<40 where commandCharacteristic == nil || peripheral?.state != .connected {
            try await Task.sleep(for: .milliseconds(250))
        }
        guard let peripheral, peripheral.state == .connected, let commandCharacteristic else {
            throw CommandError.notConnected
        }
        guard pendingWrite == nil else { throw CommandError.busy }
        guard let data = command.sealed(key: key) else { throw CommandError.notPaired }
        guard data.count <= Self.maxCommandBytes else { throw CommandError.tooLong }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let id = UUID()
            pendingWrite = continuation
            pendingWriteID = id
            pendingAction = command.action
            // Longer than the link's MTU, iOS sends it in parts; the Mac gets
            // them together, as several requests with offsets.
            peripheral.writeValue(data, for: commandCharacteristic, type: .withResponse)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                if self.pendingWriteID == id { self.finishWrite(CommandError.notConnected) }
            }
        }
    }

    private func finishWrite(_ error: Error?) {
        guard let pendingWrite else { return }
        self.pendingWrite = nil
        if let error { pendingWrite.resume(throwing: error) } else { pendingWrite.resume() }
    }

    /// Handles the `dynamicnotch://pair?...` link from the QR code on the Mac.
    @discardableResult
    func pair(with url: URL) -> Bool {
        guard let (key, name) = AgentLink.parsePairingURL(url) else { return false }
        AgentLinkKey.save(key)
        self.key = key
        if let name {
            macName = name
            UserDefaults.standard.set(name, forKey: "pairedMacName")
        }
        lastError = nil
        // Read straight away instead of waiting for the next heartbeat.
        if let peripheral, let statusCharacteristic, peripheral.state == .connected {
            peripheral.readValue(for: statusCharacteristic)
        } else {
            findMac()
        }
        return true
    }

    // MARK: Opening a request

    func openRequest(_ id: UInt32) {
        requestToOpen = id
        // It may be long gone; don't jump there much later.
        Task {
            try? await Task.sleep(for: .seconds(15))
            if requestToOpen == id { requestToOpen = nil }
        }
    }

    func openedRequest() { requestToOpen = nil }

    // MARK: Connecting

    private func findMac() {
        guard let central, central.state == .poweredOn else { return }
        if let peripheral {
            connect(peripheral)
            return
        }
        // Already connected through another app or a previous launch?
        if let connected = central.retrieveConnectedPeripherals(withServices: [Self.serviceUUID]).first {
            return connect(connected)
        }
        // The Mac we paired with before; a pending connect waits for it indefinitely.
        if let stored = UserDefaults.standard.string(forKey: Self.knownMacKey), let id = UUID(uuidString: stored),
           let known = central.retrievePeripherals(withIdentifiers: [id]).first {
            connect(known)
        }
        // Also scan, in case the Mac's identity changed (new Mac, reset Bluetooth…).
        connection = peripheral == nil ? .searching : .connecting
        central.scanForPeripherals(withServices: [Self.serviceUUID])
    }

    private func connect(_ peripheral: CBPeripheral) {
        self.peripheral = peripheral
        peripheral.delegate = self
        connection = .connecting
        central?.connect(peripheral)
    }

    private func received(_ data: Data) {
        guard let key else {
            connection = .notPaired
            return
        }
        guard let plain = AgentLink.open(data, key: key), let status = AgentStatus.decode(plain) else {
            connection = .wrongKey
            return
        }
        lastError = nil
        apply(status)
    }

    private func apply(_ status: AgentStatus) {
        self.status = status
        updatedAt = .now
        connection = .connected
        if let id = status.pendingRequest {
            if prompt?.id != id {
                prompt = nil
                readRequest(id)
            }
        } else {
            prompt = nil
        }
        updateActivity()
    }

    /// Refreshes the Live Activity and alerts for anything new.
    func updateActivity() {
        guard let status else { return }
        let activity = LiveActivityController.shared
        let alert = isConnected ? Alerts.shared.update(status: status, prompt: prompt,
                                                       activityCanAlert: activity.canAlert) : nil
        activity.update(status: status, prompt: prompt, connected: isConnected, alert: alert)
    }

    // MARK: Reading requests

    /// Reads the pending request's details, unless that's done or under way.
    /// Every status asks for this, so a failed read is always tried again.
    private func readRequest(_ id: UInt32) {
        guard readingRequest != id, let peripheral, let requestCharacteristic, peripheral.state == .connected else { return }
        readingRequest = id
        readCount += 1
        let count = readCount
        peripheral.readValue(for: requestCharacteristic)
        Background.run(after: 5) {
            // No reply at all.
            if self.readingRequest == id, self.readCount == count { self.failedToRead(id) }
        }
    }

    private func readPendingRequest() {
        if let id = status?.pendingRequest, prompt?.id != id { readRequest(id) }
    }

    /// Tries twice more, a little later each time. After that the next status
    /// does, so a request that can't be read never causes a loop.
    private func failedToRead(_ id: UInt32) {
        readingRequest = nil
        let count = failedReads?.request == id ? failedReads!.count + 1 : 1
        failedReads = (id, count)
        guard count <= 2 else { return }
        Background.run(after: Double(count)) { self.readPendingRequest() }
    }

    private func receivedRequest(_ data: Data?) {
        guard let expected = status?.pendingRequest else { return readingRequest = nil }
        // Empty when the Mac just closed it. With another id, a newer request
        // came first and the status that says so is still on its way.
        guard let key, let data, !data.isEmpty, let plain = AgentLink.open(data, key: key),
              let prompt = PermissionPrompt.decode(plain), prompt.id == expected else {
            if let id = readingRequest { failedToRead(id) }
            return
        }
        readingRequest = nil
        failedReads = nil
        self.prompt = prompt
        updateActivity()
    }

    private func lostMac() {
        statusCharacteristic = nil
        commandCharacteristic = nil
        requestCharacteristic = nil
        readingRequest = nil
        finishWrite(CommandError.notConnected)
        connection = .connecting
        updateActivity()
        findMac()
    }
}

// The central manager calls back on the main queue (see `start`).
extension MacLink: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            switch central.state {
            case .poweredOn: findMac()
            case .unauthorized: connection = .unauthorized
            case .poweredOff, .resetting, .unsupported: connection = .bluetoothOff
            default: break
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        MainActor.assumeIsolated {
            if let restored = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first {
                peripheral = restored
                restored.delegate = self
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        MainActor.assumeIsolated {
            central.stopScan()
            if let current = self.peripheral, current.identifier != peripheral.identifier {
                central.cancelPeripheralConnection(current)
            }
            connect(peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            central.stopScan()
            UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.knownMacKey)
            peripheral.discoverServices([Self.serviceUUID])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                                    error: Error?) {
        MainActor.assumeIsolated {
            self.peripheral = nil
            lostMac()
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: Error?) {
        MainActor.assumeIsolated { lostMac() }
    }
}

extension MacLink: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else { return }
            peripheral.discoverCharacteristics([Self.statusUUID, Self.commandUUID, Self.requestUUID], for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                                error: Error?) {
        MainActor.assumeIsolated {
            commandCharacteristic = service.characteristics?.first { $0.uuid == Self.commandUUID }
            requestCharacteristic = service.characteristics?.first { $0.uuid == Self.requestUUID }
            readingRequest = nil
            guard let characteristic = service.characteristics?.first(where: { $0.uuid == Self.statusUUID }) else { return }
            statusCharacteristic = characteristic
            if key == nil { connection = .notPaired }
            peripheral.readValue(for: characteristic)
            peripheral.setNotifyValue(true, for: characteristic)
            readPendingRequest()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        MainActor.assumeIsolated {
            if characteristic.uuid == Self.requestUUID {
                return receivedRequest(error == nil ? characteristic.value : nil)
            }
            if let error {
                lastError = error.localizedDescription
                return
            }
            guard let data = characteristic.value else { return }
            received(data)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        MainActor.assumeIsolated {
            guard let error else { return finishWrite(nil) }
            let reason: String
            switch (error as? CBATTError)?.code {
            case .attributeNotFound: return finishWrite(CommandError.alreadyAnswered)
            case .requestNotSupported:
                reason = pendingAction == .caffeinate ? "Set up Caffeinated mode on the Mac first."
                    : "Your Mac can't take this answer. Answer it there."
            case .insufficientAuthentication: reason = "The Mac's pairing key changed. Scan its code again."
            case .insufficientAuthorization: reason = "The Mac rejected the command. Check both clocks are set automatically."
            default: reason = error.localizedDescription
            }
            finishWrite(CommandError.rejected(reason))
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                                error: Error?) {
        MainActor.assumeIsolated {
            if let error { lastError = error.localizedDescription }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        MainActor.assumeIsolated {
            // Dynamic Notch restarted on the Mac: its service was re-added.
            statusCharacteristic = nil
            commandCharacteristic = nil
            requestCharacteristic = nil
            readingRequest = nil
            peripheral.discoverServices([Self.serviceUUID])
        }
    }
}

#if DEBUG
/// Fake agents for the Simulator, which has no Bluetooth: `-demoStatus`, plus
/// one of `-demoWorking`, `-demoIdle`, `-demoQuestion`, `-demoMulti`,
/// `-demoNotice` or `-demoUnread` for the other states. `-demoSubagents` adds
/// subagents, `-demoLongText` makes the texts as long as they get, and
/// `-demoLater` starts with working agents and asks 12 seconds later, to see
/// alerts with the app in the background.
extension MacLink {
    private var arguments: [String] { ProcessInfo.processInfo.arguments }

    private func startDemo() {
        isDemo = true
        macName = "MacBook Pro"
        if key == nil { key = SymmetricKey(size: .bits256) }
        // After the app's init, where UIApplication doesn't exist yet.
        Task {
            guard arguments.contains("-demoLater") else { return showDemo() }
            apply(demoStatus(waiting: false))
            Background.run(after: 12) { self.showDemo() }
        }
    }

    private func showDemo(step: Int = 1) {
        let since = Date.now.addingTimeInterval(-12)
        let isLong = arguments.contains("-demoLongText")
        // New ids in every launch, like the Mac's.
        if step == 1 { demoID = .random(in: 1...50_000) }
        let id = demoID + UInt32(step)
        var shown: PermissionPrompt?
        if arguments.contains("-demoQuestion") || arguments.contains("-demoMulti") {
            let isMulti = arguments.contains("-demoMulti") != (step == 2)
            var options: [PermissionPrompt.Option] = [
                .init(label: "PostgreSQL", about: "Runs on the server you already have"),
                .init(label: "SQLite", about: "One file, nothing to install"),
                .init(label: "Keep the JSON files", about: "No migration, but slow searches"),
            ]
            if isLong {
                options[0].about = "Runs on the server you already have, and the team knows how to back it up and restore it"
                options.append(.init(label: "Something with a much longer name than the others"))
            }
            shown = PermissionPrompt(id: id, project: "api-server", tool: "AskUserQuestion",
                                     detail: isMulti ? "Which of these should the new storage layer support?"
                                         : "Where should the app store its data?" + (isLong
                                             ? " The JSON files are getting slow now that there are more than ten thousand records." : ""),
                                     note: "Storage", since: since, kind: .question, options: options,
                                     multiSelect: isMulti, step: step, steps: 3)
        } else if arguments.contains("-demoNotice") {
            shown = PermissionPrompt(id: id, project: "api-server", tool: "ExitPlanMode",
                                     detail: "", since: since, kind: .notice)
        } else if !arguments.contains("-demoIdle"), !arguments.contains("-demoWorking"), !arguments.contains("-demoUnread") {
            shown = PermissionPrompt(id: id, project: "api-server", tool: "Bash", detail: "npm test",
                                     canAlwaysAllow: true, since: since)
        }
        prompt = shown
        apply(demoStatus(waiting: shown != nil || arguments.contains("-demoUnread"), request: shown?.id))
    }

    private func demoStatus(waiting: Bool, request: UInt32? = nil) -> AgentStatus {
        func ago(_ seconds: TimeInterval) -> Date { .now.addingTimeInterval(-seconds) }
        let hasSubagents = arguments.contains("-demoSubagents")
        var web = AgentStatus.Agent(project: "web-app", state: .working, since: ago(134), detail: "Running Edit",
                                    subagents: hasSubagents ? [.init(name: "Find unused components", since: ago(95)),
                                                               .init(name: "Check accessibility", since: ago(61)),
                                                               .init(name: "Explore", since: ago(8))] : [])
        // More running than their names fit in.
        if hasSubagents { web.subagentCount = 5 }
        let api = AgentStatus.Agent(project: "api-server", state: waiting ? .waiting : .working, since: ago(12),
                                    detail: waiting ? nil : "Running Bash",
                                    subagents: hasSubagents ? [.init(name: "Write tests", since: ago(12))] : [])
        let agents = arguments.contains("-demoIdle") ? [] : [web, api]
        return AgentStatus(agents: agents, caffeinated: false, canCaffeinate: true, battery: 64, charging: true,
                           pendingRequest: request, pendingRequests: request == nil ? nil : 1,
                           lastFinished: .init(project: "docs-site", at: ago(300), turn: 200))
    }

    /// Pretends the Mac took the answer, then asks the next question.
    fileprivate func demoSend(_ command: AgentCommand) async throws {
        try await Task.sleep(for: .milliseconds(600))
        guard let prompt, prompt.hasNextStep, let step = prompt.step else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(900))
            showDemo(step: step + 1)
        }
    }
}
#endif
