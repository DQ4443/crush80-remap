// Visible, unsaved test: set RGB matrix hue to green for 5 s, then restore the hue read before. No save command.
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
func ask(_ bytes: [UInt8]) -> [UInt8] {
    replies = []
    var out = [UInt8](repeating: 0, count: 32)
    for (i, b) in bytes.enumerated() { out[i] = b }
    _ = IOHIDDeviceSetReport(d, kIOHIDReportTypeOutput, 0, out, 32)
    let end = Date().addingTimeInterval(1.0)
    while replies.isEmpty, Date() < end { CFRunLoopRunInMode(.defaultMode, 0.05, true) }
    return replies.first ?? []
}
func hex(_ r: [UInt8]) -> String { r.prefix(6).map { String(format: "%02x", $0) }.joined(separator: " ") }
let before = ask([0x08, 3, 4])
guard before.count >= 5, before[0] == 0x08 else { print("read failed", hex(before)); exit(1) }
print("before:", hex(before))
print("set green:", hex(ask([0x07, 3, 4, 85, before[4]])))
print("read back:", hex(ask([0x08, 3, 4])))
Thread.sleep(forTimeInterval: 5)
print("restore:", hex(ask([0x07, 3, 4, before[3], before[4]])))
print("after:", hex(ask([0x08, 3, 4])))
