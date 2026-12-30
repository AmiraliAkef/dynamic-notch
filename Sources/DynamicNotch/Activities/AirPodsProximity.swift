import AppKit
import CoreBluetooth
import IOBluetooth

/// The iPhone-style "open the AirPods case" pop-up.
///
/// Opening the lid makes the AirPods broadcast Apple's "proximity pairing"
/// BLE advertisement (manufacturer data, company 0x004C, type 0x07) several
/// times a second until the lid closes. It carries the model, left/right/case
/// battery, charging state and a lid byte, so no connection is needed:
///
///     4c 00 07 19 01 | 27 20 | 15     | 88      | ba          | 31  | 00    | …
///     Apple  type len| model | status | buds    | chg | case  | lid | color | encrypted
///
/// Only models that match one of this Mac's paired AirPods/Beats are shown,
/// and only when they are close, so other people's cases nearby stay quiet.
@MainActor
final class AirPodsProximityMonitor: NSObject {
    static let shared = AirPodsProximityMonitor()

    struct Broadcast: Equatable {
        var model: Int
        var color: Int
        var lidOpen: Bool
        var lidCounter: Int
        var left: Int?
        var right: Int?
        var `case`: Int?
        var leftCharging: Bool
        var rightCharging: Bool
        var caseCharging: Bool
    }

    private struct Session {
        var device: IOBluetoothDevice
        var counter: Int
        var lastSeen: Date
        var showing: Bool
        var shownAt: Date?
    }

    private var central: CBCentralManager?
    private var sessions: [Int: Session] = [:]
    private var sweeper: Timer?
    /// When the lid card was last shown per model, so the Bluetooth connect
    /// card that often follows doesn't pop up a second time.
    private var lastShown: [Int: Date] = [:]

    /// Roughly arm's length; the case on the desk measured -32…-47 dBm.
    private let nearRSSI = -62
    /// Broadcasts stop a couple of seconds after the lid closes.
    private let goneAfter: TimeInterval = 4

    func start() {
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { note in
            guard note.object as? String == Settings.Key.bluetooth else { return }
            MainActor.assumeIsolated { AirPodsProximityMonitor.shared.applySetting() }
        }
        applySetting()
    }

    private func applySetting() {
        if Settings.shared.bool(Settings.Key.bluetooth) {
            guard central == nil else { return }
            central = CBCentralManager(delegate: self, queue: .main)
            sweeper = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                MainActor.assumeIsolated { AirPodsProximityMonitor.shared.sweep() }
            }
        } else {
            central?.stopScan()
            central = nil
            sweeper?.invalidate()
            sweeper = nil
            for model in sessions.keys { NotchModel.shared.dismissBanners(key: Self.key(model)) }
            sessions.removeAll()
        }
    }

    func recentlyShown(product: Int, within seconds: TimeInterval = 20) -> Bool {
        guard let shown = lastShown[product] else { return false }
        return Date.now.timeIntervalSince(shown) < seconds
    }

    // MARK: Parsing

    nonisolated static func parse(_ data: Data) -> Broadcast? {
        let d = [UInt8](data)
        guard d.count >= 12, d[0] == 0x4C, d[1] == 0x00, d[2] == 0x07, d[3] == 0x19, d[4] == 0x01 else { return nil }
        let status = d[7], buds = d[8], charging = d[9] >> 4, lid = d[10]
        // Which nibble is the left bud depends on which bud is sending.
        let flipped = status & 0x20 == 0
        func level(_ nibble: UInt8) -> Int? {
            nibble <= 10 ? (nibble == 10 ? 100 : max(5, Int(nibble) * 10)) : nil
        }
        return Broadcast(model: Int(d[5]) | Int(d[6]) << 8,
                         color: Int(d[11]),
                         lidOpen: lid & 0x08 == 0,
                         lidCounter: Int(lid & 0x07),
                         left: level(flipped ? buds >> 4 : buds & 0x0F),
                         right: level(flipped ? buds & 0x0F : buds >> 4),
                         case: level(d[9] & 0x0F),
                         leftCharging: charging & (flipped ? 0b10 : 0b01) != 0,
                         rightCharging: charging & (flipped ? 0b01 : 0b10) != 0,
                         caseCharging: charging & 0b100 != 0)
    }

    // MARK: Sessions

    fileprivate func received(_ broadcast: Broadcast, rssi: Int) {
        // A valid case level means the buds are in the case (worn buds
        // broadcast too, but without the case).
        guard broadcast.case != nil else { return }

        if var session = sessions[broadcast.model] {
            session.lastSeen = .now
            if !broadcast.lidOpen {
                if session.showing { NotchModel.shared.dismissBanners(key: Self.key(broadcast.model)) }
                session.showing = false
            } else if session.showing {
                if NotchModel.shared.hasBanner(key: Self.key(broadcast.model)) {
                    NotchModel.shared.update(card(for: broadcast, device: session.device))
                } else {
                    // Dismissed (clicked away): stay quiet until the lid opens again.
                    session.showing = false
                }
            } else if broadcast.lidCounter != session.counter || session.shownAt == nil, rssi >= nearRSSI {
                show(broadcast, session: &session)
            }
            session.counter = broadcast.lidCounter
            sessions[broadcast.model] = session
            return
        }

        guard broadcast.lidOpen, rssi >= nearRSSI, let device = pairedDevice(model: broadcast.model) else { return }
        var session = Session(device: device, counter: broadcast.lidCounter, lastSeen: .now, showing: false)
        show(broadcast, session: &session)
        sessions[broadcast.model] = session
    }

    private func show(_ broadcast: Broadcast, session: inout Session) {
        guard Settings.shared.bool(Settings.Key.bluetooth) else { return }
        session.showing = true
        session.shownAt = .now
        lastShown[broadcast.model] = .now
        NotchModel.shared.update(card(for: broadcast, device: session.device))
    }

    private func sweep() {
        for (model, session) in sessions where Date.now.timeIntervalSince(session.lastSeen) > goneAfter {
            if session.showing { NotchModel.shared.dismissBanners(key: Self.key(model)) }
            sessions[model] = nil
        }
    }

    private func card(for broadcast: Broadcast, device: IOBluetoothDevice) -> Banner {
        var snapshot = DeviceSnapshot.from(device)
        snapshot.kind = .earbuds
        var gauges: [Banner.Gauge] = []
        // The broadcast is in 10% steps; a connected device reports exact levels.
        let exact = device.isConnected() ? snapshot.batteries : DeviceBatteries()
        if let left = exact.left ?? broadcast.left {
            gauges.append(Banner.Gauge(label: "Left", percent: left, charging: broadcast.leftCharging))
        }
        if let right = exact.right ?? broadcast.right {
            gauges.append(Banner.Gauge(label: "Right", percent: right, charging: broadcast.rightCharging))
        }
        if let level = exact.case ?? broadcast.case {
            gauges.append(Banner.Gauge(label: "Case", percent: level, charging: broadcast.caseCharging))
        }
        let model = snapshot.modelName
        return Banner(key: Self.key(broadcast.model), icon: snapshot.image, title: snapshot.name,
                      subtitle: model.flatMap { snapshot.name.localizedCaseInsensitiveContains($0) ? nil : $0 },
                      duration: 60,
                      card: Banner.Card(image: snapshot.image, gauges: gauges))
    }

    private static func key(_ model: Int) -> String { "airpods.lid.\(model)" }

    private var pairedCache: [Int: (device: IOBluetoothDevice?, at: Date)] = [:]

    /// The paired Apple audio device with this product id, if any. Cached for
    /// a minute, since strangers' cases nearby broadcast many times a second.
    private func pairedDevice(model: Int) -> IOBluetoothDevice? {
        if let cached = pairedCache[model], Date.now.timeIntervalSince(cached.at) < 60 { return cached.device }
        let device = Self.findPairedDevice(model: model)
        pairedCache[model] = (device, .now)
        return device
    }

    private static func findPairedDevice(model: Int) -> IOBluetoothDevice? {
        let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        let matches = paired.filter {
            guard $0.responds(to: Selector(("productID"))) else { return false }
            return ($0.value(forKey: "productID") as? NSNumber)?.intValue == model
        }
        // Prefer one that is ours and was used most recently.
        return matches.max { ($0.recentAccessDate() ?? .distantPast) < ($1.recentAccessDate() ?? .distantPast) }
    }
}

// CoreBluetooth calls back on the main queue (see `applySetting`).
extension AirPodsProximityMonitor: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else { return }
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
              let broadcast = Self.parse(data) else { return }
        let rssi = RSSI.intValue
        MainActor.assumeIsolated { self.received(broadcast, rssi: rssi == 127 ? -100 : rssi) }
    }
}
