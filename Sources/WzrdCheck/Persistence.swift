import Foundation
import os

struct HostConfig: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var address: String
}

enum SleepUnit: String, Codable, CaseIterable, Identifiable, Sendable {
    case seconds
    case minutes
    case hours

    var id: String { rawValue }

    var secondsMultiplier: Int {
        switch self {
        case .seconds: 1
        case .minutes: 60
        case .hours: 3600
        }
    }
}

struct AppSettings: Codable, Equatable, Sendable {
    /// Upper bound for the sleep-interval value; keeps every downstream
    /// Duration computation far away from Int overflow (99,999 hours ≈ 11 y).
    static let maxSleepValue = 99_999

    var sleepValue: Int = 5
    var sleepUnit: SleepUnit = .minutes
    var timeSensitiveAlerts: Bool = false

    var sleepInterval: Duration {
        let clamped = min(max(1, sleepValue), Self.maxSleepValue)
        return .seconds(clamped * sleepUnit.secondsMultiplier)
    }

    init() {}

    // Tolerant decoding: a missing or mistyped key falls back to its default
    // instead of throwing away the whole config file.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawValue = (try? container.decodeIfPresent(Int.self, forKey: .sleepValue)) ?? nil
        sleepValue = min(max(1, rawValue ?? 5), Self.maxSleepValue)
        sleepUnit = ((try? container.decodeIfPresent(SleepUnit.self, forKey: .sleepUnit)) ?? nil) ?? .minutes
        timeSensitiveAlerts = ((try? container.decodeIfPresent(Bool.self, forKey: .timeSensitiveAlerts)) ?? nil) ?? false
    }
}

struct PersistedConfig: Codable, Sendable {
    var hosts: [HostConfig] = []
    var settings: AppSettings = AppSettings()

    init() {}

    init(hosts: [HostConfig], settings: AppSettings) {
        self.hosts = hosts
        self.settings = settings
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hosts = ((try? container.decodeIfPresent([HostConfig].self, forKey: .hosts)) ?? nil) ?? []
        settings = ((try? container.decodeIfPresent(AppSettings.self, forKey: .settings)) ?? nil) ?? AppSettings()
    }
}

/// JSON persistence under Application Support (inside the sandbox container).
/// Hosts always restart at a clean rung-1 state; only configuration persists.
enum ConfigStore {
    private static let logger = Logger(
        subsystem: "com.brndnsvr.WzrdCheck", category: "persistence"
    )

    static var url: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "WzrdCheck/config.json")
    }

    static func load() -> PersistedConfig {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return PersistedConfig() // first launch
        }
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(PersistedConfig.self, from: data)
        } catch {
            // Unreadable config: preserve it for recovery instead of letting
            // the next save silently overwrite the user's host list.
            logger.error("Config unreadable, moving aside: \(error.localizedDescription)")
            let stamp = ISO8601DateFormatter().string(from: Date())
                .replacingOccurrences(of: ":", with: "-")
            let backup = url.deletingLastPathComponent()
                .appending(path: "config.json.corrupt-\(stamp)")
            try? FileManager.default.moveItem(at: url, to: backup)
            return PersistedConfig()
        }
    }

    static func save(_ config: PersistedConfig) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(config).write(to: url, options: .atomic)
        } catch {
            logger.error("Failed to save config: \(error.localizedDescription)")
        }
    }
}
