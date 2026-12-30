import AppKit
import AVFoundation
import IOBluetooth
import IOKit
import IOKit.hid
import UniformTypeIdentifiers

/// Battery levels a device reports. AirPods-style devices report left, right
/// and case; headphones, keyboards and mice report a single level.
struct DeviceBatteries: Equatable {
    var single: Int?
    var left: Int?
    var right: Int?
    var `case`: Int?

    var isEmpty: Bool { single == nil && left == nil && right == nil && `case` == nil }

    var gauges: [Banner.Gauge] {
        if left != nil || right != nil {
            return [("Left", left), ("Right", right), ("Case", `case`)].compactMap { label, value in
                value.map { Banner.Gauge(label: label, percent: $0) }
            }
        }
        return single.map { [Banner.Gauge(label: "", percent: $0)] } ?? []
    }

    /// Reported levels are 1…100; 0 or anything else means "unknown".
    static func clean(_ value: Any?) -> Int? {
        guard let number = (value as? NSNumber)?.intValue, (1...100).contains(number) else { return nil }
        return number
    }
}

/// What the notch shows about a connected accessory.
@MainActor
struct DeviceSnapshot {
    enum Kind {
        case earbuds, headphones, speaker, keyboard, mouse, trackpad, gamepad, other
    }

    var name: String
    var vendorID: Int
    var productID: Int
    /// Apple's enclosure colour code (picks the black vs white Magic Mouse…).
    var colorID: Int = 0
    var kind: Kind
    var batteries: DeviceBatteries

    /// The model name macOS knows for this vendor/product id ("AirPods Pro").
    var modelName: String? { DeviceImages.modelName(vendor: vendorID, product: productID) }

    var image: Banner.Icon { DeviceImages.icon(vendor: vendorID, product: productID, color: colorID, kind: kind) }

    /// "Connected · AirPods Pro", unless the device name already says the model.
    func subtitle(_ status: String) -> String {
        guard let model = modelName, !name.localizedCaseInsensitiveContains(model) else { return status }
        return "\(status) · \(model)"
    }

    static func from(_ device: IOBluetoothDevice) -> DeviceSnapshot {
        let name = device.name ?? "Bluetooth device"
        return DeviceSnapshot(name: name,
                              vendorID: Self.int(device, "vendorID"),
                              productID: Self.int(device, "productID"),
                              colorID: Self.int(device, "colorID"),
                              kind: Self.kind(name: name, device: device),
                              batteries: Self.batteries(device))
    }

    /// Battery levels come from private IOBluetoothDevice getters (the same
    /// ones Control Center uses). Guarded so a missing selector reads as nil.
    static func batteries(_ device: IOBluetoothDevice) -> DeviceBatteries {
        func read(_ key: String) -> Int? {
            guard device.responds(to: Selector((key))) else { return nil }
            return DeviceBatteries.clean(device.value(forKey: key))
        }
        var batteries = DeviceBatteries(single: read("batteryPercentSingle"),
                                        left: read("batteryPercentLeft"),
                                        right: read("batteryPercentRight"),
                                        case: read("batteryPercentCase"))
        if batteries.isEmpty {
            batteries.single = read("batteryPercentCombined") ?? read("headsetBattery")
        }
        return batteries
    }

    private static func int(_ device: IOBluetoothDevice, _ key: String) -> Int {
        guard device.responds(to: Selector((key))) else { return 0 }
        return (device.value(forKey: key) as? NSNumber)?.intValue ?? 0
    }

    static func kind(name: String, device: IOBluetoothDevice? = nil) -> Kind {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return .headphones }
        if lower.contains("airpods") || lower.contains("buds") { return .earbuds }
        if lower.contains("keyboard") { return .keyboard }
        if lower.contains("trackpad") { return .trackpad }
        if lower.contains("mouse") || lower.contains("mx master") || lower.contains("mx anywhere") { return .mouse }
        if lower.contains("controller") || lower.contains("gamepad") { return .gamepad }
        guard let device else { return .other }
        switch device.deviceClassMajor {
        case UInt32(kBluetoothDeviceClassMajorAudio):
            return device.deviceClassMinor == UInt32(kBluetoothDeviceClassMinorAudioLoudspeaker) ? .speaker : .headphones
        case UInt32(kBluetoothDeviceClassMajorPeripheral):
            // Minor class bits: 0x10 keyboard, 0x20 pointing device.
            let minor = device.deviceClassMinor
            if minor & 0x10 != 0 { return .keyboard }
            if minor & 0x20 != 0 { return .mouse }
            return .gamepad
        default:
            return .other
        }
    }
}

/// Finds the picture for a device model, keyed by Bluetooth vendor and
/// product id (decimal, e.g. "1356-3416" for Sony WH-1000XM4):
///   1. ~/Library/Application Support/DynamicNotch/DeviceImages/<vid>-<pid>.png
///   2. DynamicNotch.app/Contents/Resources/DeviceImages/<vid>-<pid>.png
///   3. a frame of the animation macOS plays in its own AirPods/Beats connect
///      pop-up (sharp, and drawn for a dark background)
///   4. the product renders macOS's Bluetooth settings use (Apple and Beats
///      models, in the device's colour), from CoreBluetoothUI's asset table
///   5. macOS's device-type icon (newer AirPods/Beats declare one)
///   6. an SF Symbol for the kind of device
@MainActor
enum DeviceImages {
    private static var cache: [String: NSImage?] = [:]

    static var userFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DynamicNotch/DeviceImages", isDirectory: true)
    }

    static func icon(vendor: Int, product: Int, color: Int = 0, kind: DeviceSnapshot.Kind) -> Banner.Icon {
        if let image = image(vendor: vendor, product: product, color: color) { return .image(image) }
        return .symbol(symbol(for: kind))
    }

    static func image(vendor: Int, product: Int, color: Int = 0) -> NSImage? {
        guard vendor > 0 || product > 0 else { return nil }
        let key = "\(vendor)-\(product)"
        let cacheKey = "\(key)-\(color)"
        if let cached = cache[cacheKey] { return cached }

        var found: NSImage?
        let folders = [userFolder, Bundle.main.resourceURL?.appendingPathComponent("DeviceImages")].compactMap { $0 }
        for folder in folders {
            for ext in ["png", "heic", "jpg", "tiff"] {
                if found == nil { found = NSImage(contentsOf: folder.appendingPathComponent("\(key).\(ext)")) }
            }
        }
        if found == nil, vendor == 76 {
            found = bannerFrame(product: product)
        }
        if found == nil {
            found = bluetoothUIImage(vendor: vendor, product: product, color: color)
        }
        if found == nil, let type = systemType(vendor: vendor, product: product) {
            let icon = NSWorkspace.shared.icon(for: type)
            icon.size = NSSize(width: 256, height: 256)
            found = icon
        }
        cache[cacheKey] = found
        return found
    }

    static func modelName(vendor: Int, product: Int) -> String? {
        assetEntry(vendor: vendor, product: product)?["DisplayName"] as? String
            ?? systemType(vendor: vendor, product: product)?.localizedDescription
    }

    // MARK: macOS's own pop-up animation

    /// BluetoothUIService ships a 6s looping HEVC-with-alpha clip per AirPods/
    /// Beats model; the middle frame is a clean product shot.
    private static func bannerFrame(product: Int) -> NSImage? {
        let url = URL(fileURLWithPath: "/System/Library/CoreServices/BluetoothUIService.app/Contents/Resources")
            .appendingPathComponent("Banner-PID-\(product)-mov/Banner-PID-\(product)-Loop.mov")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        guard let frame = try? generator.copyCGImage(at: CMTime(seconds: 3, preferredTimescale: 600),
                                                     actualTime: nil) else { return nil }
        return NSImage(cgImage: frame, size: NSSize(width: frame.width / 2, height: frame.height / 2))
    }

    // MARK: CoreBluetoothUI assets

    private static let bluetoothUI = URL(fileURLWithPath:
        "/System/Library/PrivateFrameworks/CoreBluetoothUI.framework/Versions/A/Resources")

    /// Every AssetPaths*.plist merged: keys are "0x2027" (Apple product id) or
    /// "0x045E/0x0B13" (vendor/product). Private and may move, so all optional.
    private static let assetTable: [String: [String: Any]] = {
        var table: [String: [String: Any]] = [:]
        let files = (try? FileManager.default.contentsOfDirectory(atPath: bluetoothUI.path)) ?? []
        for file in files where file.hasPrefix("AssetPaths") && file.hasSuffix(".plist") {
            guard let dict = NSDictionary(contentsOf: bluetoothUI.appendingPathComponent(file))
                    as? [String: [String: Any]] else { continue }
            table.merge(dict) { current, _ in current }
        }
        return table
    }()

    private static func assetEntry(vendor: Int, product: Int) -> [String: Any]? {
        let productKey = String(format: "0x%04X", product)
        var entry = vendor == 76 ? assetTable[productKey] : nil
        entry = entry ?? assetTable[String(format: "0x%04X/%@", vendor, productKey)]
        // "Clone" entries borrow another model's pictures.
        for _ in 0..<3 {
            guard let clone = entry?["Clone"] as? String, let target = assetTable[clone] else { break }
            entry = target.merging(entry ?? [:]) { original, _ in original }
            entry?["Clone"] = nil
        }
        return entry
    }

    private static func bluetoothUIImage(vendor: Int, product: Int, color: Int) -> NSImage? {
        guard let entry = assetEntry(vendor: vendor, product: product) else { return nil }
        let colors = entry["Color"] as? [String: String]
        guard let name = colors?[String(format: "0x%02X", color)] ?? entry["ImageName"] as? String else { return nil }
        var folder = bluetoothUI
        if let bundle = entry["Bundle"] as? String {
            folder = URL(fileURLWithPath: bundle).appendingPathComponent("Contents/Resources")
        }
        return NSImage(contentsOf: folder.appendingPathComponent(name))
    }

    /// The UTType macOS declares for this Bluetooth product, if any.
    nonisolated static func systemType(vendor: Int, product: Int) -> UTType? {
        let tagClass = UTTagClass(rawValue: "public.bluetooth-vendor-product-id")
        guard vendor > 0, let type = UTType(tag: "\(vendor):\(product)", tagClass: tagClass, conformingTo: nil),
              !type.isDynamic else { return nil }
        return type
    }

    static func symbol(for kind: DeviceSnapshot.Kind) -> String {
        switch kind {
        case .earbuds: "airpodspro"
        case .headphones: "headphones"
        case .speaker: "hifispeaker.fill"
        case .keyboard: "keyboard"
        case .mouse: "magicmouse"
        case .trackpad: "rectangle.and.hand.point.up.left"
        case .gamepad: "gamecontroller"
        case .other: "dot.radiowaves.left.and.right"
        }
    }

    /// The slim-banner symbol, refined by name for Apple models.
    static func symbol(name: String, kind: DeviceSnapshot.Kind) -> String {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("beats") { return "beats.headphones" }
        return symbol(for: kind)
    }
}

/// Bluetooth Low Energy keyboards and mice (Logitech MX, many others) never
/// show up in IOBluetooth's connect notifications, but they do appear as HID
/// devices. Watches those and shows the same card.
@MainActor
final class HIDDeviceMonitor {
    static let shared = HIDDeviceMonitor()

    private var manager: IOHIDManager?
    private var startedAt = Date.distantFuture
    /// Open HID interfaces per physical device (one device exposes several).
    private var interfaces: [String: Int] = [:]
    private var devices: [String: IOHIDDevice] = [:]
    private var announced: [String: Bool] = [:]
    private var lastAnnouncedAt: [String: Date] = [:]
    private var pending: [String: Task<Void, Never>] = [:]

    func start() {
        guard manager == nil else { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDTransportKey: "Bluetooth Low Energy"] as CFDictionary)
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { _, _, _, device in
            MainActor.assumeIsolated { HIDDeviceMonitor.shared.changed(device, added: true) }
        }, nil)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { _, _, _, device in
            MainActor.assumeIsolated { HIDDeviceMonitor.shared.changed(device, added: false) }
        }, nil)
        startedAt = .now
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = manager
    }

    private func changed(_ device: IOHIDDevice, added: Bool) {
        let key = Self.key(device)
        interfaces[key, default: 0] += added ? 1 : -1
        if added { devices[key] = device }
        // Devices already connected at launch are recorded silently.
        if Date.now.timeIntervalSince(startedAt) <= 3 {
            announced[key] = true
            return
        }
        pending[key]?.cancel()
        pending[key] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            self.pending[key] = nil
            let connected = (self.interfaces[key] ?? 0) > 0
            guard self.announced[key] != connected, let device = self.devices[key] else { return }
            self.announced[key] = connected
            if !connected { self.devices[key] = nil; self.interfaces[key] = nil }
            if let last = self.lastAnnouncedAt[key], Date.now.timeIntervalSince(last) < 10 { return }
            self.lastAnnouncedAt[key] = .now
            self.announce(Self.snapshot(device), connected: connected)
        }
    }

    private func announce(_ snapshot: DeviceSnapshot, connected: Bool) {
        guard Settings.shared.bool(Settings.Key.bluetooth) else { return }
        if connected {
            NotchModel.shared.show(Banner(icon: snapshot.image, title: snapshot.name,
                                          subtitle: snapshot.subtitle("Connected"), duration: 4,
                                          card: Banner.Card(image: snapshot.image,
                                                            gauges: snapshot.batteries.gauges)))
        } else {
            NotchModel.shared.show(Banner(icon: .symbol(DeviceImages.symbol(name: snapshot.name, kind: snapshot.kind)),
                                          tint: NotchTheme.textPrimary.opacity(0.55), title: snapshot.name, subtitle: "Disconnected",
                                          duration: 3))
        }
    }

    private static func key(_ device: IOHIDDevice) -> String {
        let vendor = property(device, kIOHIDVendorIDKey) as? Int ?? 0
        let product = property(device, kIOHIDProductIDKey) as? Int ?? 0
        let name = property(device, kIOHIDProductKey) as? String ?? ""
        return "\(vendor):\(product):\(name)"
    }

    private static func snapshot(_ device: IOHIDDevice) -> DeviceSnapshot {
        let name = property(device, kIOHIDProductKey) as? String ?? "Bluetooth device"
        // BatteryPercent lives on the device's AppleDeviceManagementHIDEventService
        // child, so search the registry below the HID device too.
        var battery = DeviceBatteries.clean(property(device, "BatteryPercent"))
        if battery == nil {
            let service = IOHIDDeviceGetService(device)
            if service != 0 {
                battery = DeviceBatteries.clean(IORegistryEntrySearchCFProperty(
                    service, kIOServicePlane, "BatteryPercent" as CFString, kCFAllocatorDefault,
                    IOOptionBits(kIORegistryIterateRecursively)))
            }
        }
        var kind = DeviceSnapshot.kind(name: name)
        if kind == .other {
            let usage = property(device, kIOHIDPrimaryUsageKey) as? Int
            kind = usage == kHIDUsage_GD_Keyboard ? .keyboard : usage == kHIDUsage_GD_Mouse ? .mouse : .other
        }
        return DeviceSnapshot(name: name,
                              vendorID: property(device, kIOHIDVendorIDKey) as? Int ?? 0,
                              productID: property(device, kIOHIDProductIDKey) as? Int ?? 0,
                              kind: kind,
                              batteries: DeviceBatteries(single: battery))
    }

    private static func property(_ device: IOHIDDevice, _ key: String) -> Any? {
        IOHIDDeviceGetProperty(device, key as CFString)
    }
}
