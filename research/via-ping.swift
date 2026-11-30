// Read-only VIA queries over the dongle's raw HID (usage page 0xFF60): protocol version and keyboard uptime.
// These commands change nothing on the keyboard.
import Foundation
import IOKit.hid
let m = IOHIDManagerCreate(kCFAllocatorDefault, 0)
IOHIDManagerSetDeviceMatching(m, [kIOHIDVendorIDKey: 0x320F, kIOHIDProductIDKey: 0x5088, kIOHIDPrimaryUsagePageKey: 0xFF60] as CFDictionary)
print("open:", String(format: "0x%x", IOHIDManagerOpen(m, 0)))
guard let d = (IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice>)?.first else { print("no VIA interface"); exit(1) }
var inbuf = [UInt8](repeating: 0, count: 32)
var replies: [[UInt8]] = []
IOHIDDeviceRegisterInputReportCallback(d, &inbuf, 32, { _, _, _, _, _, report, len in
    replies.append(Array(UnsafeBufferPointer(start: report, count: len)))
}, nil)
IOHIDDeviceScheduleWithRunLoop(d, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
func ask(_ name: String, _ bytes: [UInt8]) {
    replies = []
    var out = [UInt8](repeating: 0, count: 32)
    for (i, b) in bytes.enumerated() { out[i] = b }
    let r = IOHIDDeviceSetReport(d, kIOHIDReportTypeOutput, 0, out, 32)
    let end = Date().addingTimeInterval(1.5)
    while replies.isEmpty, Date() < end { CFRunLoopRunInMode(.defaultMode, 0.05, true) }
    print(name, "send:", String(format: "0x%x", r), "reply:", replies.first.map { $0.prefix(8).map { String(format: "%02x", $0) }.joined(separator: " ") } ?? "none")
}
ask("protocol version", [0x01])
ask("uptime", [0x02, 0x01])
ask("uptime again", [0x02, 0x01])
