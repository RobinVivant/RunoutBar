import Foundation
import RunoutDomain
import UserNotifications

@MainActor
public enum LocalExpiryScheduler {
    private static let identifierPrefix = "runout.expiry."

    @discardableResult
    public static func syncSchedules(
        snapshot: CompanionSnapshot,
        preferences: AlertPreferences,
        now: Date = Date()
    ) async -> Int {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let staleIDs = pending.map(\.identifier).filter { $0.hasPrefix(identifierPrefix) }
        if !staleIDs.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: staleIDs)
        }

        guard preferences.enabled else { return 0 }

        var candidates: [(id: String, title: String, body: String, date: Date, accountID: String?, timeSensitive: Bool)] = []

        if preferences.signInExpiryAlerts {
            for signIn in snapshot.signIns {
                guard let expiresAt = signIn.expiresAt, expiresAt > now else { continue }
                let acctLabel = snapshot.identity(for: signIn.account).label
                let title = Alerts.signInTitle(signIn) { snapshot.identity(for: $0).label }
                let intervals: [(String, TimeInterval, Bool, String)] = [
                    ("3d", -3 * 86_400, false, "\(title) expires in 3 days."),
                    ("24h", -86_400, true, "\(title) expires in 24 hours."),
                    ("due", 0, true, "\(title) has expired. Sign in again on \(snapshot.hostName)."),
                ]
                for (suffix, offset, sensitive, body) in intervals {
                    let fireDate = expiresAt.addingTimeInterval(offset)
                    guard fireDate > now else { continue }
                    candidates.append((
                        id: "\(identifierPrefix)signin.\(sanitized(signIn.id)).\(suffix)",
                        title: "\(acctLabel) sign-in",
                        body: body,
                        date: fireDate,
                        accountID: signIn.account.isEmpty ? nil : signIn.account,
                        timeSensitive: sensitive
                    ))
                }
            }
        }

        if preferences.bankedResetExpiryAlerts {
            for account in snapshot.accounts {
                guard let resets = account.resets else { continue }
                let acctLabel = snapshot.identity(for: account.id).label
                for (idx, grant) in (resets.grants ?? []).enumerated() {
                    guard let expiresAt = grant.expiresAt, expiresAt > now else { continue }
                    let grantTitle = grant.title ?? "Banked reset"
                    let grantID = grant.id ?? "idx\(idx)"
                    let offsets: [(String, TimeInterval, Bool, String)] = [
                        ("7d", -7 * 86_400, false, "\(grantTitle) on \(acctLabel) expires in 7 days."),
                        ("24h", -86_400, true, "\(grantTitle) on \(acctLabel) expires in 24 hours."),
                    ]
                    for (suffix, offset, sensitive, body) in offsets {
                        let fireDate = expiresAt.addingTimeInterval(offset)
                        guard fireDate > now else { continue }
                        candidates.append((
                            id: "\(identifierPrefix)reset.\(sanitized(account.id)).\(sanitized(grantID)).\(suffix)",
                            title: "\(acctLabel) banked reset",
                            body: body,
                            date: fireDate,
                            accountID: account.id,
                            timeSensitive: sensitive
                        ))
                    }
                }
            }
        }

        if preferences.subscriptionAlerts {
            for record in snapshot.subscriptions.values {
                guard let effective = record.effectiveDate, effective > now else { continue }
                let acctLabel = snapshot.identity(for: record.id).label
                let plan = (record.planName?.isEmpty == false ? record.planName : nil) ?? acctLabel
                let verb = record.status == .active ? "renews" : "ends"

                var days = Array(Set(record.notifyDaysBefore)).sorted(by: >)
                if !days.contains(0) { days.append(0) }
                for day in days where day >= 0 {
                    let fireDate = effective.addingTimeInterval(-Double(day) * 86_400)
                    guard fireDate > now else { continue }
                    let whenText = day == 0 ? "today" : (day == 1 ? "tomorrow" : "in \(day) days")
                    let priceSuffix = record.formattedPrice.map { " (\($0))" } ?? ""
                    candidates.append((
                        id: "\(identifierPrefix)sub.\(sanitized(record.id)).d\(day)",
                        title: "\(plan) \(verb) \(whenText)",
                        body: "\(acctLabel) subscription \(verb) on \(Format.day(effective))\(priceSuffix).",
                        date: fireDate,
                        accountID: record.id,
                        timeSensitive: day <= 1
                    ))
                }
            }
        }

        if preferences.prepaidCreditAlerts {
            for account in snapshot.accounts {
                guard let credit = account.credit, let cycleEnd = credit.cycleEnd, cycleEnd > now else { continue }
                let fireDate = cycleEnd.addingTimeInterval(-86_400)
                guard fireDate > now else { continue }
                let acctLabel = snapshot.identity(for: account.id).label
                candidates.append((
                    id: "\(identifierPrefix)credit.\(sanitized(account.id)).24h",
                    title: "\(acctLabel) credit cycle ends soon",
                    body: "Remaining balance \(credit.compactBalance) ends on \(Format.day(cycleEnd)).",
                    date: fireDate,
                    accountID: account.id,
                    timeSensitive: false
                ))
            }
        }

        // Respect UNUserNotificationCenter's 64-notification pending cap, scheduling earliest deadlines first.
        let sorted = candidates
            .sorted { $0.date < $1.date }
            .prefix(56)

        var added = 0
        for item in sorted {
            let content = UNMutableNotificationContent()
            content.title = item.title
            content.body = item.body
            content.sound = .default
            content.interruptionLevel = item.timeSensitive ? .timeSensitive : .active
            if let accountID = item.accountID {
                content.userInfo = ["runout_account": accountID]
            }
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: item.date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            let request = UNNotificationRequest(identifier: item.id, content: content, trigger: trigger)
            do {
                try await center.add(request)
                added += 1
            } catch {
                // Skip individual failures cleanly.
            }
        }
        return added
    }

    private static func sanitized(_ raw: String) -> String {
        String(raw.map { ch in (ch.isLetter || ch.isNumber || ch == "-" || ch == "_") ? ch : "_" })
    }
}
