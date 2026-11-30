// Read-only: the firmware keymap (VIA dynamic_keymap_get_buffer, 0x12) through the dongle or a cable.
// Prints one line per layer: 8 rows x 16 columns of QMK keycodes in hex. Changes nothing on the keyboard.
import Foundation
import IOKit.hid
let pid = CommandLine.arguments.count > 1 ? Int(CommandLine.arguments[1], radix: 16)! : 0x5088
let m = IOHIDManagerCreate(kCFAllocatorDefault, 0)
IOHIDManagerSetDeviceMatching(m, [kIOHIDVendorIDKey: 0x320F, kIOHIDProductIDKey: pid, kIOHIDPrimaryUsagePageKey: 0xFF60] as CFDictionary)
_ = IOHIDManagerOpen(m, 0)
guard let d = (IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice>)?.first else { print("no VIA interface"); exit(1) }
var inbuf = [UInt8](repeating: 0, count: 32)
var replies: [[UInt8]] = []
IOHIDDeviceRegisterInputReportCallback(d, &inbuf, 32, { _, _, _, _, _, report, len in
    replies.append(Array(UnsafeBufferPointer(start: report, count: len)))
}, nil)
IOHIDDeviceScheduleWithRunLoop(d, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
func ask(_ bytes: [UInt8]) -> [UInt8]? {
    for _ in 0..<3 {
        replies = []
        var out = [UInt8](repeating: 0, count: 32)
        for (i, b) in bytes.enumerated() { out[i] = b }
        guard IOHIDDeviceSetReport(d, kIOHIDReportTypeOutput, 0, out, 32) == kIOReturnSuccess else { continue }
        let end = Date().addingTimeInterval(1.0)
        while Date() < end {
            if let r = replies.first(where: { $0.first == bytes.first }) { return r }
            CFRunLoopRunInMode(.defaultMode, 0.02, true)
        }
    }
    return nil
}
guard let lc = ask([0x11]) else { print("no answer (press a key on the keyboard to wake it)"); exit(1) }
let layers = Int(lc[1]), rows = 8, cols = 16
var buf: [UInt8] = []
let total = layers * rows * cols * 2
var off = 0
while off < total {
    let n = min(28, total - off)
    guard let r = ask([0x12, UInt8(off >> 8), UInt8(off & 0xFF), UInt8(n)]), r.count >= 4 + n else { print("no answer at offset \(off)"); exit(1) }
    buf += r[4..<(4 + n)]
    off += n
}
print("layers \(layers)")
for l in 0..<layers {
    var line: [String] = []
    for r in 0..<rows { for c in 0..<cols {
        let i = ((l * rows + r) * cols + c) * 2
        line.append(String(format: "%04x", Int(buf[i]) << 8 | Int(buf[i + 1])))
    } }
    print(line.joined(separator: " "))
}
