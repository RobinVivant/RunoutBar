import RunoutDomain
import SwiftUI
import UIKit

struct AlertsSettingsView: View {
    @Environment(CompanionStore.self) private var store

    var body: some View {
        let prefs = store.alertPreferences

        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    deliveryStatusCard
                    alertCategoriesCard(prefs: prefs)
                    liveActivitiesCard(prefs: prefs)
                    quietHoursCard(prefs: prefs)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)
            .navigationTitle("Alerts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ConnectionStatusPill(status: store.connectionStatus)
                }
            }
        }
    }

    private var deliveryStatusCard: some View {
        let authorized = store.notificationAuthStatus == .authorized || store.notificationAuthStatus == .provisional
        let tokenReady = store.apnsToken != nil

        return GlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "bell.and.waves.left.and.right.fill")
                        .foregroundStyle(authorized ? RunoutPalette.ok : RunoutPalette.amber)
                    Text("Push & Local Reminders")
                        .font(.headline.weight(.semibold))
                    Spacer()
                    GlassPill(
                        text: authorized ? "Allowed" : "Off",
                        color: authorized ? RunoutPalette.ok : RunoutPalette.amber
                    )
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(tokenReady
                         ? "APNs token registered (\(store.apnsEnvironment.rawValue))."
                         : "Waiting for iOS APNs push registration.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("\(store.scheduledLocalRemindersCount) timed expiry reminders scheduled locally on iPhone.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        if !authorized {
                            Button("Allow Notifications") {
                                Task { await store.requestNotificationPermissions() }
                            }
                            .buttonStyle(.glassProminent)
                        } else {
                            Button("Send Test Push") {
                                Task { await store.sendTestPush() }
                            }
                            .buttonStyle(.glassProminent)
                            .disabled(store.isDemoMode)
                        }

                        if store.notificationAuthStatus == .denied,
                           let url = URL(string: UIApplication.openSettingsURLString) {
                            Link("iOS Settings", destination: url)
                                .buttonStyle(.glass)
                        }
                    }
                }
            }
        }
    }

    private func alertCategoriesCard(prefs: AlertPreferences) -> some View {
        GlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Enable Companion Alerts", isOn: binding(prefs, \.enabled))
                    .font(.headline.weight(.semibold))

                Divider().opacity(0.35)

                Group {
                    Toggle("Quota Tier Warnings (90% & Full)", isOn: binding(prefs, \.quotaTierAlerts))
                    Toggle("Work-Week Runway Short / Critical", isOn: binding(prefs, \.runwayAlerts))
                    Toggle("OAuth & CLI Sign-In Expiry", isOn: binding(prefs, \.signInExpiryAlerts))
                    Toggle("Banked Reset Grant Expiry (7d / 24h)", isOn: binding(prefs, \.bankedResetExpiryAlerts))
                    Toggle("Subscription Billing & Cancellation", isOn: binding(prefs, \.subscriptionAlerts))
                    Toggle("Under-Utilization Before Reset", isOn: binding(prefs, \.underUtilizationAlerts))
                    Toggle("Prepaid API Credit Low & Cycle End", isOn: binding(prefs, \.prepaidCreditAlerts))
                    Toggle("Extra Usage Billing & Spend Caps", isOn: binding(prefs, \.extraUsageAlerts))
                    Toggle("TeamClaude Proxy Health", isOn: binding(prefs, \.proxyHealthAlerts))
                }
                .font(.subheadline)
                .disabled(!prefs.enabled)

                Divider().opacity(0.35)

                VStack(alignment: .leading, spacing: 6) {
                    let pctText = prefs.lowRemainingThreshold.map { "\(Int($0))%" } ?? "Off"
                    HStack {
                        Text("Low Remaining Weekly Alert")
                            .font(.subheadline)
                        Spacer()
                        Text(pctText)
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Picker("Threshold", selection: Binding(
                        get: { Int(prefs.lowRemainingThreshold ?? 0) },
                        set: { value in
                            var updated = prefs
                            updated.lowRemainingThreshold = value == 0 ? nil : Double(value)
                            Task { await store.updateAlertPreferences(updated) }
                        }
                    )) {
                        Text("Off").tag(0)
                        Text("10%").tag(10)
                        Text("15%").tag(15)
                        Text("20%").tag(20)
                        Text("30%").tag(30)
                    }
                    .pickerStyle(.segmented)
                    .disabled(!prefs.enabled)
                }
            }
        }
    }

    private func liveActivitiesCard(prefs: AlertPreferences) -> some View {
        GlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Dynamic Island & Live Activities", systemImage: "platter.filled.bottom.iphone")
                    .font(.headline.weight(.semibold))
                Toggle("Show while billing extra usage", isOn: binding(prefs, \.liveActivityOnBilling))
                    .font(.subheadline)
                Toggle("Show on critical work-week runway", isOn: binding(prefs, \.liveActivityOnCriticalRunway))
                    .font(.subheadline)
            }
        }
    }

    private func quietHoursCard(prefs: AlertPreferences) -> some View {
        GlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Quiet Hours", isOn: binding(prefs, \.quietHoursEnabled))
                    .font(.headline.weight(.semibold))
                if prefs.quietHoursEnabled {
                    Text("Time-sensitive alerts (sign-in expired, critical runway, billing out of credits) still break through.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        DatePicker(
                            "From",
                            selection: minutesBinding(prefs, \.quietStartMinutes),
                            displayedComponents: .hourAndMinute
                        )
                        DatePicker(
                            "To",
                            selection: minutesBinding(prefs, \.quietEndMinutes),
                            displayedComponents: .hourAndMinute
                        )
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    private func binding(
        _ current: AlertPreferences,
        _ keyPath: WritableKeyPath<AlertPreferences, Bool>
    ) -> Binding<Bool> {
        Binding(
            get: { store.alertPreferences[keyPath: keyPath] },
            set: { newValue in
                var updated = current
                updated[keyPath: keyPath] = newValue
                Task { await store.updateAlertPreferences(updated) }
            }
        )
    }

    private func minutesBinding(
        _ current: AlertPreferences,
        _ keyPath: WritableKeyPath<AlertPreferences, Int>
    ) -> Binding<Date> {
        Binding(
            get: {
                let mins = store.alertPreferences[keyPath: keyPath]
                return Calendar.current.date(bySettingHour: mins / 60, minute: mins % 60, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
                let mins = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
                var updated = current
                updated[keyPath: keyPath] = mins
                Task { await store.updateAlertPreferences(updated) }
            }
        )
    }
}
