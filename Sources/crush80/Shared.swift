import Foundation
import Crush80Core

let notifyPrefix = "com.dq4443.crush80."

struct AgentState: Codable {
    var locked: Bool
    var connected: Bool
    var inputMonitoring: Bool
    var pid: Int32
    var updated: Double
    var typing: Bool? = nil          // macOS lets the agent type (combos, layers, macros)
    var layers: [String]? = nil      // active layers, highest first
    var links: Int? = nil            // HID interfaces present (Bluetooth is one, the dongle is several)
    var transports: [String]? = nil  // how they are attached, such as "USB" or "Bluetooth Low Energy"
}

enum StateFile {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/crush80-remap/state.json")
    /// `crush80 macro play` writes the macro name here, then posts the "play" notification.
    static let playRequest = url.deletingLastPathComponent().appendingPathComponent("play-request")

    static func write(_ s: AgentState) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: url, options: .atomic) }
    }

    /// nil when the agent is not running, so a stale file from a dead agent is never trusted.
    static func readLive() -> AgentState? {
        guard let d = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(AgentState.self, from: d) else { return nil }
        // The agent republishes every 5 s, so an old file means a dead or wedged agent, even if its pid was reused.
        return kill(s.pid, 0) == 0 && Date().timeIntervalSince1970 - s.updated < 20 ? s : nil
    }
}

enum HIDUtil {
    @discardableResult
    static func set(_ device: DeviceID, json: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        p.arguments = ["property", "--matching", device.hidutilMatching, "--set", json]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    static func mappingCount(_ device: DeviceID) -> Int {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        p.arguments = ["property", "--matching", device.hidutilMatching, "--get", "UserKeyMapping"]
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self).components(separatedBy: "HIDKeyboardModifierMappingSrc").count - 1
    }
}
