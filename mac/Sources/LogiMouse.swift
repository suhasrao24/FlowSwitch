import Foundation
import IOKit.hid

/// Talks HID++ 2.0 to a Logitech mouse, either connected directly over Bluetooth or
/// through a Logitech USB receiver (Bolt / Unifying).
/// Only read-only questions are sent ("where is feature X", "what type/name are you",
/// "which host am I on") plus "switch to host N".
final class LogiMouse {
    var onChange: () -> Void = {}

    private(set) var name: String?
    private(set) var hostCount = 0
    private(set) var currentHost = 0          // 1-based
    private(set) var viaReceiver = false
    var isConnected: Bool { active != nil }
    var isReady: Bool { active != nil && changeHostIndex != nil }

    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))

    /// A Logitech HID++ endpoint: the mouse itself (Bluetooth) or a USB receiver.
    private final class Endpoint {
        let device: IOHIDDevice
        let isReceiver: Bool
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
        init(_ d: IOHIDDevice, receiver: Bool) { device = d; isReceiver = receiver }
        deinit { buffer.deallocate() }
    }
    private var endpoints: [Endpoint] = []
    private var active: Endpoint?
    private var devIndex: UInt8 = 0xFF
    private var changeHostIndex: UInt8?

    private struct Key: Hashable { let device: ObjectIdentifier; let index, feature, fn: UInt8 }
    private var pending: [Key: (seq: Int, done: ([UInt8]?) -> Void)] = [:]
    private var seq = 0
    private var probing = false
    private var lastProbe = Date.distantPast

    private static let swID: UInt8 = 0x0A          // our software id; replies tagged with it are ours
    private static let directDevice: UInt8 = 0xFF  // device index for a directly connected (BLE) device
    private static let longReport: UInt8 = 0x11    // 20-byte HID++ report

    func start() {
        let direct: [String: Any] = [kIOHIDVendorIDKey: 0x046D, kIOHIDDeviceUsagePageKey: 0xFF43, kIOHIDDeviceUsageKey: 0x0202]
        let receiver: [String: Any] = [kIOHIDVendorIDKey: 0x046D, kIOHIDDeviceUsagePageKey: 0xFF00, kIOHIDDeviceUsageKey: 0x0002]
        IOHIDManagerSetDeviceMatchingMultiple(manager, [direct, receiver] as CFArray)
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
        guard let ep = active, let idx = changeHostIndex, host >= 1, host <= max(hostCount, 3), host != currentHost,
              send(ep, devIndex, feature: idx, fn: 1, params: [UInt8(host - 1)]) else { return false }
        currentHost = host      // a USB receiver stays attached, so remember where the mouse went
        onChange()
        return true
    }

    /// Re-reads the current host; if the mouse no longer answers, looks for it again.
    func refreshHostInfo() {
        guard let ep = active, let idx = changeHostIndex else { reconnectIfNeeded(); return }
        request(ep, devIndex, feature: idx, fn: 0) { [weak self] r in
            guard let self else { return }
            if let r {
                hostCount = Int(r[4]); currentHost = Int(r[5]) + 1
            } else {
                active = nil; changeHostIndex = nil
                probe()
            }
            onChange()
        }
    }

    /// Called on mouse movement while not ready (throttled): the mouse may have just arrived.
    func reconnectIfNeeded() {
        guard !isReady, Date().timeIntervalSince(lastProbe) > 1.5 else { return }
        probe()
    }

    // MARK: - Device lifecycle

    private func attach(_ dev: IOHIDDevice) {
        guard !endpoints.contains(where: { $0.device === dev }) else { return }
        let pairs = (IOHIDDeviceGetProperty(dev, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Int]]) ?? []
        func has(_ page: Int, _ usage: Int) -> Bool {
            pairs.contains { $0[kIOHIDDeviceUsagePageKey] == page && $0[kIOHIDDeviceUsageKey] == usage }
        }
        let isReceiver = has(0xFF00, 0x0002)
        // Direct devices: skip Logitech keyboards etc. that also speak HID++ (require a mouse collection).
        guard isReceiver || (has(0xFF43, 0x0202) && has(0x01, 0x02)) else { return }
        guard IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { return }

        let ep = Endpoint(dev, receiver: isReceiver)
        endpoints.append(ep)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(dev, ep.buffer, 64, { ctx, _, sender, _, _, report, len in
            guard let sender else { return }
            let bytes = Array(UnsafeBufferPointer(start: report, count: len))
            let me = Unmanaged<LogiMouse>.fromOpaque(ctx!).takeUnretainedValue()
            me.handle(bytes, from: Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue())
        }, ctx)
        if !isReady { probe() }
        onChange()
    }

    private func detach(_ dev: IOHIDDevice) {
        guard let i = endpoints.firstIndex(where: { $0.device === dev }) else { return }
        let ep = endpoints.remove(at: i)
        pending = pending.filter { $0.key.device != ObjectIdentifier(ep.device) }
        if active === ep {
            active = nil; changeHostIndex = nil
            probe()
        }
        onChange()
    }

    // MARK: - Finding the mouse

    /// Tries each endpoint (direct Bluetooth first, then receivers slot 1-6) until one is a
    /// mouse with CHANGE_HOST that answers.
    private func probe() {
        guard !probing, !isReady else { return }
        lastProbe = Date()
        var targets: [(Endpoint, UInt8)] = []
        for ep in endpoints where !ep.isReceiver { targets.append((ep, Self.directDevice)) }
        for ep in endpoints where ep.isReceiver { for i: UInt8 in 1...6 { targets.append((ep, i)) } }
        guard !targets.isEmpty else { return }
        probing = true
        tryNext(targets[...])
    }

    private func tryNext(_ rest: ArraySlice<(Endpoint, UInt8)>) {
        guard let (ep, idx) = rest.first else { probing = false; onChange(); return }
        let next = rest.dropFirst()
        guard endpoints.contains(where: { $0 === ep }) else { tryNext(next); return }
        // root.getFeature(CHANGE_HOST = 0x1814)
        request(ep, idx, feature: 0, fn: 0, params: [0x18, 0x14]) { [weak self] r in
            guard let self else { return }
            guard let r, r[4] != 0 else { tryNext(next); return }
            let ch = r[4]
            // root.getFeature(DEVICE_NAME_TYPE = 0x0005)
            request(ep, idx, feature: 0, fn: 0, params: [0x00, 0x05]) { [weak self] r in
                guard let self else { return }
                let nameIdx = r?[4] ?? 0
                guard nameIdx != 0 else { found(ep, idx, ch, name: nil); return }
                request(ep, idx, feature: nameIdx, fn: 2) { [weak self] r in   // getDeviceType
                    guard let self else { return }
                    // 3 mouse, 4 trackpad, 5 trackball: skip keyboards on the same receiver
                    if let t = r?[4], !(3...5).contains(t) { tryNext(next); return }
                    readName(ep, idx, nameIdx) { [weak self] name in self?.found(ep, idx, ch, name: name) }
                }
            }
        }
    }

    private func found(_ ep: Endpoint, _ idx: UInt8, _ ch: UInt8, name devName: String?) {
        probing = false
        active = ep; devIndex = idx; changeHostIndex = ch; viaReceiver = ep.isReceiver
        name = devName ?? (IOHIDDeviceGetProperty(ep.device, kIOHIDProductKey as CFString) as? String)
        refreshHostInfo()
    }

    private func readName(_ ep: Endpoint, _ idx: UInt8, _ f: UInt8, done: @escaping (String?) -> Void) {
        request(ep, idx, feature: f, fn: 0) { [weak self] r in      // getDeviceNameCount
            guard let self, let len = r.map({ Int($0[4]) }), len > 0, len < 64 else { done(nil); return }
            var bytes: [UInt8] = []
            func chunk() {
                request(ep, idx, feature: f, fn: 1, params: [UInt8(bytes.count)]) { r in   // getDeviceName(offset)
                    guard let r else { done(nil); return }
                    bytes += r[4..<min(20, 4 + len - bytes.count)]
                    if bytes.count < len { chunk() } else { done(String(decoding: bytes, as: UTF8.self)) }
                }
            }
            chunk()
        }
    }

    // MARK: - HID++ I/O

    @discardableResult
    private func send(_ ep: Endpoint, _ idx: UInt8, feature: UInt8, fn: UInt8, params: [UInt8] = []) -> Bool {
        var r = [UInt8](repeating: 0, count: 20)
        r[0] = Self.longReport
        r[1] = idx
        r[2] = feature
        r[3] = (fn << 4) | Self.swID
        for (i, p) in params.prefix(16).enumerated() { r[4 + i] = p }
        return IOHIDDeviceSetReport(ep.device, kIOHIDReportTypeOutput, CFIndex(Self.longReport), r, r.count) == kIOReturnSuccess
    }

    /// Sends a request and calls `done` with the reply, or nil on error / no answer.
    private func request(_ ep: Endpoint, _ idx: UInt8, feature: UInt8, fn: UInt8, params: [UInt8] = [],
                         done: @escaping ([UInt8]?) -> Void) {
        let key = Key(device: ObjectIdentifier(ep.device), index: idx, feature: feature, fn: fn)
        pending.removeValue(forKey: key)?.done(nil)
        seq += 1
        let mine = seq
        pending[key] = (mine, done)
        guard send(ep, idx, feature: feature, fn: fn, params: params) else { complete(key, nil); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            if self?.pending[key]?.seq == mine { self?.complete(key, nil) }   // no answer in time
        }
    }

    private func complete(_ key: Key, _ reply: [UInt8]?) {
        guard let p = pending.removeValue(forKey: key) else { return }
        p.done(reply)
    }

    private func handle(_ r: [UInt8], from dev: IOHIDDevice) {
        guard r.count >= 7 else { return }
        let id = ObjectIdentifier(dev)
        if r[0] == 0x10 && r[2] == 0x8F && r[4] & 0x0F == Self.swID {
            // Receiver error (e.g. nothing connected in that slot): 10 idx 8F feature fn|sw err
            complete(Key(device: id, index: r[1], feature: r[3], fn: r[4] >> 4), nil)
        } else if r[0] == 0x10 && r[2] == 0x41 {
            // Receiver: a paired device connected or disconnected. Bit 6 set = link lost.
            if r[4] & 0x40 == 0 {
                if isReady, active?.device === dev, r[1] == devIndex { refreshHostInfo() } else { probe() }
            }
        } else if r[0] == 0x11 && r[2] == 0xFF && r[4] & 0x0F == Self.swID {
            complete(Key(device: id, index: r[1], feature: r[3], fn: r[4] >> 4), nil)   // HID++ 2.0 error
        } else if r[0] == 0x11 && r[3] & 0x0F == Self.swID {
            complete(Key(device: id, index: r[1], feature: r[2], fn: r[3] >> 4), r)     // not ours: ignored
        }
    }
}
