import Foundation
import Observation
import ServiceManagement
import WzrdCheckCore

@MainActor
@Observable
final class AppModel {

    static let maxHosts = 8

    private(set) var hosts: [MonitoredHost] = []

    var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            notifier.timeSensitiveEnabled = settings.timeSensitiveAlerts
            persist()
        }
    }

    private(set) var launchAtLogin = false
    private(set) var launchAtLoginError: String?

    let notifier = Notifier()

    init() {
        let persisted = ConfigStore.load()
        settings = persisted.settings
        notifier.timeSensitiveEnabled = persisted.settings.timeSensitiveAlerts
        notifier.bootstrap()
        launchAtLogin = SMAppService.mainApp.status == .enabled
        // Every host restarts at a clean rung-1 state.
        for config in persisted.hosts.prefix(Self.maxHosts) {
            let host = MonitoredHost(config: config)
            configure(host)
            hosts.append(host)
            host.start()
        }
    }

    // MARK: - Host management

    func addHost(_ input: String) async throws {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        try validate(candidate: trimmed, replacing: nil)
        _ = try await Resolver.resolve(trimmed) // must parse or resolve, else inline error
        try validate(candidate: trimmed, replacing: nil) // re-check after suspension

        let host = MonitoredHost(config: HostConfig(id: UUID(), address: trimmed))
        configure(host)
        hosts.append(host)
        host.start()
        persist()
    }

    func updateHost(id: UUID, address: String) async throws {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = hosts.firstIndex(where: { $0.id == id }) else { return }
        if hosts[index].config.address == trimmed { return }
        try validate(candidate: trimmed, replacing: id)
        _ = try await Resolver.resolve(trimmed)
        guard let currentIndex = hosts.firstIndex(where: { $0.id == id }) else { return }
        try validate(candidate: trimmed, replacing: id)

        hosts[currentIndex].stop()
        notifier.clear(hostID: id)
        // Fresh runtime, same identity: back to a clean rung-1 state.
        let replacement = MonitoredHost(config: HostConfig(id: id, address: trimmed))
        configure(replacement)
        hosts[currentIndex] = replacement
        replacement.start()
        persist()
    }

    func removeHost(id: UUID) {
        guard let index = hosts.firstIndex(where: { $0.id == id }) else { return }
        hosts[index].stop()
        notifier.clear(hostID: id)
        hosts.remove(at: index)
        persist()
    }

    private func configure(_ host: MonitoredHost) {
        host.notifier = notifier
        host.sleepIntervalProvider = { [weak self] in
            self?.settings.sleepInterval ?? .seconds(300)
        }
    }

    private func validate(candidate: String, replacing id: UUID?) throws {
        guard !candidate.isEmpty else { throw HostValidationError.empty }
        if id == nil, hosts.count >= Self.maxHosts {
            throw HostValidationError.tooManyHosts(max: Self.maxHosts)
        }
        let isDuplicate = hosts.contains {
            $0.id != id && $0.config.address.caseInsensitiveCompare(candidate) == .orderedSame
        }
        if isDuplicate {
            throw HostValidationError.duplicate(candidate)
        }
    }

    // MARK: - Launch at login

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = error.localizedDescription
        }
        refreshLaunchAtLogin()
    }

    /// Re-reads the actual login-item status; the user can change it behind
    /// our back in System Settings › General › Login Items.
    func refreshLaunchAtLogin() {
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled
        if status == .requiresApproval {
            launchAtLoginError =
                "Waiting for approval in System Settings › General › Login Items."
        }
    }

    // MARK: - Persistence

    private func persist() {
        ConfigStore.save(PersistedConfig(hosts: hosts.map(\.config), settings: settings))
    }

    // MARK: - Aggregate status (menu bar icon reflects the worst state)

    var statusSymbol: String {
        if hosts.contains(where: { $0.machine.availability == .down }) {
            return "xmark.octagon.fill"
        }
        if hasDegradedHost {
            return "exclamationmark.triangle.fill"
        }
        return "wand.and.stars"
    }

    var statusDescription: String {
        if hosts.isEmpty { return "No hosts" }
        let down = hosts.count { $0.machine.availability == .down }
        if down > 0 { return "\(down) of \(hosts.count) down" }
        if hasDegradedHost { return "Checking…" }
        return "All hosts OK"
    }

    /// A host mid-ladder at rung 2+ has missed at least one reply.
    private var hasDegradedHost: Bool {
        hosts.contains { host in
            if case .probing(let rung) = host.machine.mode, rung >= 2 {
                return true
            }
            return false
        }
    }
}
