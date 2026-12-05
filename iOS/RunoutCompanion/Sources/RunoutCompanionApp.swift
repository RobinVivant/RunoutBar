import BackgroundTasks
import Foundation
import RunoutDomain
import SwiftUI
import UIKit
import UserNotifications
import WidgetKit

@main
struct RunoutCompanionApp: App {
    @UIApplicationDelegateAdaptor(RunoutAppDelegate.self) private var appDelegate
    @State private var store = CompanionStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environment(store)
                .task {
                    appDelegate.store = store
                    await store.bootstrap()
                }
                .onOpenURL { url in
                    store.handleDeepLink(url)
                }
                .onChange(of: scenePhase) { _, newPhase in
                    store.handleScenePhase(newPhase)
                }
        }
    }
}

@MainActor
final class RunoutAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    weak var store: CompanionStore?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: CompanionStore.bgRefreshTaskID,
            using: nil
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task {
                let updated = await CompanionAPIClient.fetchWidgetSnapshot(timeout: 8) != nil
                WidgetCenter.shared.reloadAllTimelines()
                refreshTask.setTaskCompleted(success: updated)
            }
        }
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        store?.handleAPNsRegistration(deviceToken: deviceToken)
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        store?.handleAPNsRegistrationError(error)
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        var decodedWidget = false
        if let widgetJSON = userInfo["runout_widget"] as? String,
           let jsonData = widgetJSON.data(using: .utf8) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let widgetSnap = try? decoder.decode(WidgetSnapshot.self, from: jsonData) {
                AppGroupStore.saveWidgetSnapshot(widgetSnap)
                WidgetCenter.shared.reloadAllTimelines()
                decodedWidget = true
            }
        }

        if let fetched = await CompanionAPIClient.fetchWidgetSnapshot(timeout: 8) {
            AppGroupStore.saveWidgetSnapshot(fetched)
            WidgetCenter.shared.reloadAllTimelines()
            return .newData
        }
        return decodedWidget ? .newData : .noData
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let accountID = response.notification.request.content.userInfo["runout_account"] as? String
        if let accountID, !accountID.isEmpty,
           let encoded = accountID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let url = URL(string: "runoutbar://account/\(encoded)") {
            await MainActor.run {
                store?.handleDeepLink(url)
            }
        }
    }
}
