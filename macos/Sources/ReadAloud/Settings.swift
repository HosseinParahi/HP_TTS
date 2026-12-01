import Foundation
import ReadAloudCore
import ServiceManagement

/// User settings, stored as JSON in ~/Library/Application Support/ReadAloud/settings.json
/// (the same shape as the Windows app's settings.json where it overlaps).
struct Settings: Codable, Equatable {
    var hotkey: KeyCombo = .default
    var voice: VoiceKind = .kokoro
    var kokoroVoice: String = "af_heart"
    var speed: Float = 1.0

    static var directory: URL {
        if let d = ProcessInfo.processInfo.environment["READALOUD_SETTINGS_DIR"] { return URL(fileURLWithPath: d) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ReadAloud", isDirectory: true)
    }

    static var file: URL { directory.appendingPathComponent("settings.json") }

    static func load() -> Settings {
        guard let data = try? Data(contentsOf: file) else { return Settings() }
        do {
            return try JSONDecoder().decode(Settings.self, from: data)
        } catch {
            Log.write("settings.json unreadable, using defaults: \(error)")
            return Settings()
        }
    }

    func save() {
        do {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(self).write(to: Self.file, options: .atomic)
        } catch {
            Log.write("could not save settings: \(error)")
        }
    }
}

/// Start at login, via the system's Login Items (needs the app to run from a .app bundle).
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}

enum Log {
    static let url: URL = {
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/ReadAloud", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("ReadAloud.log")
    }()

    private static let queue = DispatchQueue(label: "readaloud.log")
    private static let fmt: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func write(_ msg: String) {
        let line = "\(fmt.string(from: Date()))  \(msg)\n"
        queue.async {
            // keep the log small: start over past 1 MB
            if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > 1_000_000 {
                try? FileManager.default.removeItem(at: url)
            }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
            } else {
                try? line.data(using: .utf8)!.write(to: url)
            }
        }
        if ProcessInfo.processInfo.environment["READALOUD_LOG_STDERR"] != nil {
            FileHandle.standardError.write(line.data(using: .utf8)!)
        }
    }
}
