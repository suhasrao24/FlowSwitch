import Foundation
import IOKit.hid

/// Talks HID++ 2.0 to a Logitech mouse connected directly over Bluetooth.
/// Only two things are ever sent: "which feature index is CHANGE_HOST?" / "which host am I on?"
/// (both read-only) and "switch to host N".
final class LogiMouse {
    var onChange: () -> Void = {}

    private(set) var name: String?
    private(set) var hostCount = 0
    private(set) var currentHost = 0          // 1-based
    var isConnected: Bool { device != nil }
    var isReady: Bool { device != nil && changeHostIndex != nil }

    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private var device: IOHIDDevice?
    private var changeHostIndex: UInt8?
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)

    private static let vendorLogitech = 0x046D
    private static let swID: UInt8 = 0x0A          // our software id; replies tagged with it are ours
    private static let directDevice: UInt8 = 0xFF  // device index for a directly connected (BLE) device
    private static let longReport: UInt8 = 0x11    // 20-byte HID++ report
    private static let featureChangeHost: (UInt8, UInt8) = (0x18, 0x14)

    func start() {
        // Match only Logitech devices exposing the HID++ long-report collection.
        let match: [String: Any] = [
            kIOHIDVendorIDKey: Self.vendorLogitech,
            kIOHIDDeviceUsagePageKey: 0xFF43,
            kIOHIDDeviceUsageKey: 0x0202,
        ]
        IOHIDManagerSetDeviceMatching(manager, match as CFDictionary)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, dev in
            Unmanaged<LogiMouse>.fromOpaque(ctx!).takeUnretainedValue().attach(dev)
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, dev in
            Unmanaged<LogiMouse>.fromOpaque(ctx!).takeUnretainedValue().detach(dev)
        }, ctx)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    /// Send the mouse to another Easy-Switch channel. Returns false if not possible right now.
    @discardableResult
    func switchTo(host: Int) -> Bool {
        guard let idx = changeHostIndex, host >= 1, host <= max(hostCount, 3), host != currentHost else { return false }
        return send(feature: idx, fn: 1, params: [UInt8(host - 1)])
    }

    func refreshHostInfo() {
        if let idx = changeHostIndex { send(feature: idx, fn: 0) }
    }

    // MARK: - Device lifecycle

    private func attach(_ dev: IOHIDDevice) {
        guard device == nil else { return }
        // Skip Logitech keyboards etc. that also speak HID++: require a mouse collection.
        let pairs = (IOHIDDeviceGetProperty(dev, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Int]]) ?? []
        guard pairs.contains(where: { $0[kIOHIDDeviceUsagePageKey] == 0x01 && $0[kIOHIDDeviceUsageKey] == 0x02 }) else { return }
        guard IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { return }

        device = dev
        name = IOHIDDeviceGetProperty(dev, kIOHIDProductKey as CFString) as? String
        changeHostIndex = nil
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(dev, buffer, 64, { ctx, _, _, _, _, report, len in
            let bytes = Array(UnsafeBufferPointer(start: report, count: len))
            Unmanaged<LogiMouse>.fromOpaque(ctx!).takeUnretainedValue().handle(bytes)
        }, ctx)
        // Root feature (index 0), fn 0 = getFeature(CHANGE_HOST)
        send(feature: 0x00, fn: 0, params: [Self.featureChangeHost.0, Self.featureChangeHost.1])
        onChange()
    }

    private func detach(_ dev: IOHIDDevice) {
        guard let d = device, d === dev else { return }
        device = nil
        changeHostIndex = nil
        onChange()
    }

    // MARK: - HID++ I/O

    @discardableResult
    private func send(feature: UInt8, fn: UInt8, params: [UInt8] = []) -> Bool {
        guard let dev = device else { return false }
        var r = [UInt8](repeating: 0, count: 20)
        r[0] = Self.longReport
        r[1] = Self.directDevice
        r[2] = feature
        r[3] = (fn << 4) | Self.swID
        for (i, p) in params.prefix(16).enumerated() { r[4 + i] = p }
        return IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, CFIndex(Self.longReport), r, r.count) == kIOReturnSuccess
    }

    private func handle(_ r: [UInt8]) {
        guard r.count >= 7, r[0] == 0x10 || r[0] == 0x11, r[1] == Self.directDevice,
              r[3] & 0x0F == Self.swID else { return }       // not a reply to us (e.g. Options+'s traffic)
        let fn = r[3] >> 4
        if r[2] == 0x00 && fn == 0 {                          // getFeature reply
            if r[4] != 0 {
                changeHostIndex = r[4]
                send(feature: r[4], fn: 0)                    // getHostInfo
            }
            onChange()
        } else if let idx = changeHostIndex, r[2] == idx, fn == 0 {   // getHostInfo reply
            hostCount = Int(r[4])
            currentHost = Int(r[5]) + 1
            onChange()
        }
    }
}
