import AppIntents
import Foundation
import RunoutDomain
import WidgetKit

public struct RefreshRunoutIntent: AppIntent {
    public static var title: LocalizedStringResource { "Refresh Runout Usage" }
    public static var description: IntentDescription {
        IntentDescription("Fetches the latest usage snapshot from your paired Mac.")
    }

    public init() {}

    public func perform() async throws -> some IntentResult {
        _ = await CompanionAPIClient.fetchWidgetSnapshot(timeout: 6)
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}
