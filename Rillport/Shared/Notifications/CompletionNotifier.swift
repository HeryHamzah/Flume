import Foundation
import OSLog
import UserNotifications

/// Delivers native macOS user notifications when downloads finish.
@MainActor
enum CompletionNotifier {
    static func notifyCompleted(filename: String, totalBytes: Int64?) async {
        // Avoid invoking UNUserNotificationCenter when running inside an unbundled test host.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }

        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()

        switch settings.authorizationStatus {
        case .notDetermined:
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            guard granted else { return }
        case .authorized, .provisional, .ephemeral:
            break
        case .denied:
            return
        @unknown default:
            return
        }

        let content = UNMutableNotificationContent()
        content.title = "Download Complete"
        if let totalBytes, totalBytes > 0 {
            content.body = "\(filename) (\(DownloadFormatters.byteCount(totalBytes)))"
        } else {
            content.body = filename
        }
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "rillport.completed.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        do {
            try await center.add(request)
        } catch {
            RillportLog.ui.error("Failed to deliver completion notification: \(error.localizedDescription, privacy: .public)")
        }
    }
}
