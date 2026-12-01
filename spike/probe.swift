// HID++ probe for Logitech Lift over Bluetooth on macOS.
// Usage:
//   swift probe.swift            -> read-only: list devices, find CHANGE_HOST feature, print current host
//   swift probe.swift switch N   -> switch mouse to host channel N (1-based, as printed on the mouse)
import Foundation
import IOKit.hid

let LOGI_VID = 0x046D
let SW_ID: UInt8 = 0x0A          // our software id (low nibble), distinguishes us from Options+
let DEV_IDX: UInt8 = 0xFF        // 0xFF = device connected directly (Bluetooth)
let LONG_REPORT: UInt8 = 0x11    // 20-byte HID++ report

let args = CommandLine.arguments
let switchTo: Int? = (args.count >= 3 && args[1] == "switch") ? Int(args[2]) : nil

let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: LOGI_VID] as CFDictionary)
IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
let openRes = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
print("IOHIDManagerOpen: \(openRes == kIOReturnSuccess ? "ok" : String(format: "0x%08x", openRes))")

func prop(_ d: IOHIDDevice, _ k: String) -> Any? { IOHIDDeviceGetProperty(d, k as CFString) }

guard let devs = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>, !devs.isEmpty else {
    print("No Logitech HID devices found"); exit(1)
}

var hidpp: IOHIDDevice?
for d in devs {
    let name = prop(d, kIOHIDProductKey) as? String ?? "?"
    let pid = prop(d, kIOHIDProductIDKey) as? Int ?? 0
    let page = prop(d, kIOHIDPrimaryUsagePageKey) as? Int ?? 0
    let usage = prop(d, kIOHIDPrimaryUsageKey) as? Int ?? 0
    let transport = prop(d, kIOHIDTransportKey) as? String ?? "?"
    print(String(format: "  %@  pid=0x%04X  page=0x%04X usage=0x%04X  %@", name, pid, page, usage, transport))
    let pairs = (prop(d, kIOHIDDeviceUsagePairsKey) as? [[String: Int]]) ?? []
    let pairStr = pairs.map { String(format: "%04X/%04X", $0[kIOHIDDeviceUsagePageKey] ?? 0, $0[kIOHIDDeviceUsageKey] ?? 0) }
    print("      usage pairs: \(pairStr.joined(separator: ", "))")
    let hasHidpp = (page == 0xFF43 && usage == 0x0202) ||
        pairs.contains { $0[kIOHIDDeviceUsagePageKey] == 0xFF43 && $0[kIOHIDDeviceUsageKey] == 0x0202 }
    if hasHidpp { hidpp = d }   // HID++ long-report collection over BLE
}
guard let dev = hidpp else { print("No HID++ (0xFF43/0x0202) collection found"); exit(2) }
print("Using HID++ collection on: \(prop(dev, kIOHIDProductKey) as? String ?? "?")")

let devOpen = IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone))
print("IOHIDDeviceOpen: \(devOpen == kIOReturnSuccess ? "ok" : String(format: "0x%08x", devOpen))")
if devOpen != kIOReturnSuccess { exit(3) }

// Input report plumbing
var lastReply: [UInt8]? = nil
let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
IOHIDDeviceRegisterInputReportCallback(dev, buf, 64, { _, _, _, _, _, report, len in
    let bytes = Array(UnsafeBufferPointer(start: report, count: len))
    if len >= 4 && (bytes[3] & 0x0F) == 0x0A { lastReply = bytes }   // only replies addressed to our SW_ID
}, nil)

func request(feature: UInt8, fn: UInt8, params: [UInt8] = [], expectReply: Bool = true) -> [UInt8]? {
    var r = [UInt8](repeating: 0, count: 20)
    r[0] = LONG_REPORT; r[1] = DEV_IDX; r[2] = feature; r[3] = (fn << 4) | SW_ID
    for (i, p) in params.enumerated() { r[4 + i] = p }
    lastReply = nil
    let res = IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, CFIndex(LONG_REPORT), r, r.count)
    if res != kIOReturnSuccess { print(String(format: "SetReport failed 0x%08x", res)); return nil }
    guard expectReply else { return [] }
    let deadline = Date().addingTimeInterval(2)
    while lastReply == nil && Date() < deadline {
        CFRunLoopRunInMode(.defaultMode, 0.05, true)
    }
    if let rep = lastReply, rep[2] == 0xFF { print("HID++ error reply: \(rep.prefix(8).map{String(format:"%02X",$0)})"); return nil }
    return lastReply
}

// Root feature (index 0), fn 0 = getFeature(featureId)
guard let feat = request(feature: 0x00, fn: 0, params: [0x18, 0x14]) else { print("No reply from device"); exit(4) }
let chIdx = feat[4]
if chIdx == 0 { print("CHANGE_HOST (0x1814) not supported"); exit(5) }
print("CHANGE_HOST feature index: \(chIdx)")

// CHANGE_HOST fn 0 = getHostInfo -> [nbHost, currentHost(0-based)]
if let info = request(feature: chIdx, fn: 0) {
    print("Hosts: \(info[4]), current host channel: \(Int(info[5]) + 1)")
}

if let target = switchTo {
    print("Switching to host channel \(target)...")
    _ = request(feature: chIdx, fn: 1, params: [UInt8(target - 1)], expectReply: false)
    print("Command sent.")
}
IOHIDDeviceClose(dev, IOOptionBits(kIOHIDOptionsTypeNone))
