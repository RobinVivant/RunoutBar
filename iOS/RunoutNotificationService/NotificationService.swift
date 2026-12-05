import Foundation
import RunoutDomain
import UserNotifications
import WidgetKit

final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        let bestAttempt = (request.content.mutableCopy() as? UNMutableNotificationContent)
            ?? UNMutableNotificationContent()

        if let widgetJSON = request.content.userInfo["runout_widget"] as? String,
           let jsonData = widgetJSON.data(using: .utf8) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let widgetSnap = try? decoder.decode(WidgetSnapshot.self, from: jsonData) {
                AppGroupStore.saveWidgetSnapshot(widgetSnap)
                WidgetCenter.shared.reloadAllTimelines()
            }
        }

        contentHandler(bestAttempt)
    }

    override func serviceExtensionTimeWillExpire() {
        // Best attempt already delivered if contentHandler ran synchronously above.
    }
}
