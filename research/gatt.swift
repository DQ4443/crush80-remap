// Read-only: list the GATT services and characteristics of the connected Crush80 and read readable values.
// Writes nothing, subscribes to nothing.
import Foundation
import CoreBluetooth
final class P: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var c: CBCentralManager!; var p: CBPeripheral?; var pending = 0
    override init() { super.init(); c = CBCentralManager(delegate: self, queue: nil) }
    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        print("state:", c.state.rawValue, "auth:", CBManager.authorization.rawValue)
        guard c.state == .poweredOn else { return }
        let ids = ["1812", "180A", "180F", "1800", "1801"].map { CBUUID(string: $0) }
        let found = c.retrieveConnectedPeripherals(withServices: ids)
        for x in found { print("connected peripheral:", x.name ?? "?", x.identifier) }
        guard let t = found.first(where: { ($0.name ?? "").lowercased().contains("crush") }) else { print("crush not found"); exit(2) }
        p = t; t.delegate = self; c.connect(t)
    }
    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) { print("connected"); p.discoverServices(nil) }
    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) { print("connect failed", error as Any); exit(3) }
    func peripheral(_ p: CBPeripheral, didDiscoverServices e: Error?) {
        print("services error:", e as Any)
        for s in p.services ?? [] { print("service", s.uuid, s.uuid.uuidString); pending += 1; p.discoverCharacteristics(nil, for: s) }
        if pending == 0 { exit(0) }
    }
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error e: Error?) {
        for ch in s.characteristics ?? [] {
            print("  char", s.uuid.uuidString, ch.uuid.uuidString, "props 0x" + String(ch.properties.rawValue, radix: 16))
            if ch.properties.contains(.read) { pending += 1; p.readValue(for: ch) }
        }
        pending -= 1; if pending == 0 { done() }
    }
    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error e: Error?) {
        let v = ch.value ?? Data()
        let text = String(data: v, encoding: .utf8).map { $0.allSatisfy { $0.isASCII && !$0.isNewline } ? " \"\($0)\"" : "" } ?? ""
        print("  value", ch.service?.uuid.uuidString ?? "", ch.uuid.uuidString, v.map { String(format: "%02x", $0) }.joined(separator: " "), text, e.map { "err \($0)" } ?? "")
        pending -= 1; if pending == 0 { done() }
    }
    func done() { print("done"); exit(0) }
}
let probe = P()
DispatchQueue.main.asyncAfter(deadline: .now() + 25) { print("timeout"); exit(4) }
RunLoop.main.run()
