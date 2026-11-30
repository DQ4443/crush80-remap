// Read-only: GET the vendor feature report 5 and dump the full element list. Sends nothing to the keyboard.
import Foundation
import IOKit.hid
let m = IOHIDManagerCreate(kCFAllocatorDefault, 0)
IOHIDManagerSetDeviceMatching(m, [kIOHIDVendorIDKey: 9306, kIOHIDProductIDKey: 33398] as CFDictionary)
print("open:", String(format: "0x%x", IOHIDManagerOpen(m, 0)))
guard let set = IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice>, let d = set.first else { print("no device"); exit(1) }
for id in [5, 0, 1, 2, 3, 4, 6] {
    var buf = [UInt8](repeating: 0, count: 64); var len = CFIndex(64)
    let r = IOHIDDeviceGetReport(d, kIOHIDReportTypeFeature, CFIndex(id), &buf, &len)
    print("feature \(id):", String(format: "0x%x", r), r == kIOReturnSuccess ? buf[0..<len].map { String(format: "%02x", $0) }.joined(separator: " ") : "")
}
if let els = IOHIDDeviceCopyMatchingElements(d, nil, 0) as? [IOHIDElement] {
    for e in els where IOHIDElementGetUsagePage(e) >= 0xFF00 || IOHIDElementGetType(e) == kIOHIDElementTypeFeature || IOHIDElementGetType(e) == kIOHIDElementTypeOutput {
        print(String(format: "type %d page 0x%04x usage 0x%02x reportID %d size %d count %d min %d max %d",
              IOHIDElementGetType(e).rawValue, IOHIDElementGetUsagePage(e), IOHIDElementGetUsage(e), IOHIDElementGetReportID(e),
              IOHIDElementGetReportSize(e), IOHIDElementGetReportCount(e), IOHIDElementGetLogicalMin(e), IOHIDElementGetLogicalMax(e)))
    }
}
if let rd = IOHIDDeviceGetProperty(d, kIOHIDReportDescriptorKey as CFString) as? Data { print("descriptor bytes:", rd.count); print(rd.map { String(format: "%02x", $0) }.joined(separator: " ")) }
