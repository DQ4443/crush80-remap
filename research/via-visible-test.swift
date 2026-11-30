// Visible, unsaved test: on Return, set RGB matrix brightness 160 and hue green for 8 s, then restore both.
// No save command, so a power cycle also restores the old values.
import Foundation
import IOKit.hid
let m = IOHIDManagerCreate(kCFAllocatorDefault, 0)
IOHIDManagerSetDeviceMatching(m, [kIOHIDVendorIDKey: 0x320F, kIOHIDProductIDKey: 0x5088, kIOHIDPrimaryUsagePageKey: 0xFF60] as CFDictionary)
_ = IOHIDManagerOpen(m, 0)
guard let d = (IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice>)?.first else { print("Dongle VIA channel not found. Is the keyboard on 2.4 GHz?"); exit(1) }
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
let b = ask([0x08, 3, 1]), c = ask([0x08, 3, 4])
guard b.count >= 4, c.count >= 5, b[0] == 8, c[0] == 8 else { print("Could not read the lighting. Is the keyboard on 2.4 GHz?"); exit(1) }
print("Now: brightness \(b[3]) of 255, hue \(c[3]), saturation \(c[4]).")
print("Look at the keyboard, then press Return here.")
_ = readLine()
_ = ask([0x07, 3, 1, 160]); _ = ask([0x07, 3, 4, 85, 255])
for s in stride(from: 8, to: 0, by: -1) { print("Bright green... \(s)"); Thread.sleep(forTimeInterval: 1) }
_ = ask([0x07, 3, 4, c[3], c[4]]); _ = ask([0x07, 3, 1, b[3]])
let b2 = ask([0x08, 3, 1]), c2 = ask([0x08, 3, 4])
print("Restored: brightness \(b2.count > 3 ? b2[3] : 0), hue \(c2.count > 3 ? c2[3] : 0), saturation \(c2.count > 4 ? c2[4] : 0). Did it go bright green?")
