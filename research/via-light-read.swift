// Read-only: VIA id_custom_get_value (0x08) on lighting channels 0..5, value ids 1..5. Changes nothing.
import Foundation
import IOKit.hid
let m = IOHIDManagerCreate(kCFAllocatorDefault, 0)
IOHIDManagerSetDeviceMatching(m, [kIOHIDVendorIDKey: 0x320F, kIOHIDProductIDKey: 0x5088, kIOHIDPrimaryUsagePageKey: 0xFF60] as CFDictionary)
_ = IOHIDManagerOpen(m, 0)
guard let d = (IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice>)?.first else { print("no VIA interface"); exit(1) }
var inbuf = [UInt8](repeating: 0, count: 32)
var replies: [[UInt8]] = []
IOHIDDeviceRegisterInputReportCallback(d, &inbuf, 32, { _, _, _, _, _, report, len in
    replies.append(Array(UnsafeBufferPointer(start: report, count: len)))
}, nil)
IOHIDDeviceScheduleWithRunLoop(d, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
func ask(_ bytes: [UInt8]) -> String {
    replies = []
    var out = [UInt8](repeating: 0, count: 32)
    for (i, b) in bytes.enumerated() { out[i] = b }
    _ = IOHIDDeviceSetReport(d, kIOHIDReportTypeOutput, 0, out, 32)
    let end = Date().addingTimeInterval(1.0)
    while replies.isEmpty, Date() < end { CFRunLoopRunInMode(.defaultMode, 0.05, true) }
    return replies.first.map { $0.prefix(8).map { String(format: "%02x", $0) }.joined(separator: " ") } ?? "none"
}
print("layer count (0x11):", ask([0x11]))
for ch: UInt8 in 0...5 { for v: UInt8 in 1...5 { print("channel \(ch) value \(v):", ask([0x08, ch, v])) } }
