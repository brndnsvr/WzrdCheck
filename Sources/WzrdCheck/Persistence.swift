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
    var sleepValue: Int = 5
    var sleepUnit: SleepUnit = .minutes
    var timeSensitiveAlerts: Bool = false

    var sleepInterval: Duration {
        .seconds(max(1, sleepValue) * sleepUnit.secondsMultiplier)
    }
}

struct PersistedConfig: Codable, Sendable {
    var hosts: [HostConfig] = []
    var settings: AppSettings = AppSettings()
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
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(PersistedConfig.self, from: data)
        } catch {
            // First launch (no file yet) or unreadable config: start clean.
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
