import Foundation

/// A provider-reported quota window. Free reset grants have separate rules and
/// never enter this display-only schedule.
public struct CapacityRefill: Identifiable, Equatable, Sendable {
    public let accountID: UUID
    public let accountName: String
    public let service: ServiceKind
    public let window: CapacityNotice.Window
    public let date: Date
    public let estimated: Bool
    public let remaining: Double
    public var id: String { accountID.uuidString + "." + window.rawValue }

    /// Pass only accounts the user has chosen to show. A successful read ages
    /// out after three normal refresh intervals, including while the Mac sleeps.
    public static func upcoming(
        for visible: [ServiceStatus], at now: Date, timeZone: TimeZone = .current
    ) -> [CapacityRefill] {
        var result: [CapacityRefill] = []
        for status in visible {
            guard case let .success(lastSuccess) = status.refreshState,
                  let snapshot = status.snapshot, snapshot.service == status.service,
                  snapshot.capturedAt == lastSuccess, snapshot.quotaAvailability != .notReported,
                  (0..<900).contains(now.timeIntervalSince(lastSuccess)) else { continue }
            for (window, metric, remaining) in snapshot.primaryWindows {
                guard let reset = metric.resetInstant(capturedAt: lastSuccess, timeZone: timeZone),
                      reset.date > now else { continue }
                result.append(CapacityRefill(accountID: status.accountID, accountName: status.accountName,
                    service: status.service, window: window, date: reset.date,
                    estimated: reset.estimated, remaining: remaining))
            }
        }
        return result.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            if lhs.remaining != rhs.remaining { return lhs.remaining < rhs.remaining }
            return lhs.id < rhs.id
        }
    }
}

public extension ServiceStatus {
    /// A background read or an interactive login on one account must not
    /// prevent a manual refresh of another account.
    var canRefreshFromToolbar: Bool {
        !needsLogin && connectionStatus != .refreshing
    }
}
