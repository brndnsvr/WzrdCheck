import Foundation
import os
import UserNotifications

/// Transition-only notifications: fired when a host transitions INTO down
/// (including a freshly added host's first full descent) and on DOWN -> UP
/// recovery. Never per-probe — a dead host's recheck timeouts stay silent,
/// and a host that is healthy from the start is silent too.
///
/// UNUserNotificationCenter only works from a real bundled .app; when running
/// as a bare binary (`swift run`) every call is skipped and logged instead.
@MainActor
final class Notifier: NSObject {

    /// True when running from a bundled .app (required for notifications).
    static let isAvailable = Bundle.main.bundleURL.pathExtension == "app"

    private nonisolated static let logger = Logger(
        subsystem: "com.brndnsvr.WzrdCheck", category: "notifications"
    )

    var timeSensitiveEnabled = false

    /// Set the delegate and request authorization. Call once at launch.
    func bootstrap() {
        guard Self.isAvailable else {
            Self.logger.warning("Not running from an .app bundle; notifications disabled")
            return
        }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error {
                Self.logger.error("Authorization error: \(error.localizedDescription)")
            }
            Self.logger.info("Notification authorization granted: \(granted)")
        }
    }

    func notifyDown(host: MonitoredHost) {
        deliver(
            hostID: host.id,
            title: "\(host.config.address) is down",
            body: "No echo reply after the full probe ladder (5m 05s). Rechecking every few minutes until it returns."
        )
    }

    func notifyRecovered(host: MonitoredHost) {
        let body: String
        if let downSince = host.downSince {
            body = "Back after \(Self.downtimeText(since: downSince))."
        } else {
            body = "Replying to pings again."
        }
        deliver(
            hostID: host.id,
            title: "\(host.config.address) is back up",
            body: body
        )
    }

    /// Remove any delivered/pending notification for a host (host removed).
    func clear(hostID: UUID) {
        guard Self.isAvailable else { return }
        let identifier = Self.requestIdentifier(hostID: hostID)
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
    }

    private func deliver(hostID: UUID, title: String, body: String) {
        guard Self.isAvailable else {
            Self.logger.info("(unbundled) would notify: \(title, privacy: .public)")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if timeSensitiveEnabled {
            // Requires the com.apple.developer.usernotifications.time-sensitive
            // entitlement; without it the system falls back to a regular alert.
            content.interruptionLevel = .timeSensitive
        }
        // Stable per-host identifier: a newer notification replaces the older
        // one instead of stacking in Notification Center.
        let request = UNNotificationRequest(
            identifier: Self.requestIdentifier(hostID: hostID),
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                Self.logger.error("Delivery failed: \(error.localizedDescription)")
            } else {
                Self.logger.info("Delivered: \(title, privacy: .public)")
            }
        }
    }

    private static func requestIdentifier(hostID: UUID) -> String {
        "com.brndnsvr.WzrdCheck.host.\(hostID.uuidString)"
    }

    static func downtimeText(since: Date) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince(since)))
        switch seconds {
        case ..<60:
            return "\(seconds)s"
        case ..<3600:
            return "\(seconds / 60)m \(seconds % 60)s"
        default:
            return "\(seconds / 3600)h \((seconds % 3600) / 60)m"
        }
    }
}

extension Notifier: UNUserNotificationCenterDelegate {
    /// Show banners even while the app is frontmost.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}
