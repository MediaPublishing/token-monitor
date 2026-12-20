import Foundation
import Testing
@testable import TokenMonitorCore

struct CapacityScheduleTests {
    private let now = Date(timeIntervalSince1970: 1_704_067_200) // Monday, 00:00 UTC
    private let utc = TimeZone(secondsFromGMT: 0)!

    private func metric(_ key: String, _ label: String, _ remaining: Double = 0.4) -> UsageMetric {
        UsageMetric(key: key, title: "", valueText: "remaining", subtitle: label, progress: remaining, style: .progress)
    }

    private func account(_ service: ServiceKind, _ metrics: [UsageMetric], id: UUID = UUID()) -> ServiceStatus {
        let snapshot = ServiceSnapshot(service: service, capturedAt: now, pageTitle: "", url: "", metrics: metrics)
        return ServiceStatus(service: service, snapshot: snapshot, refreshState: .success(lastSuccess: now),
                             accountID: id, accountName: "Work")
    }

    @Test func sortsAcrossAccountsAndWindowsInLocalTime() throws {
        let used = UsageMetric(key: "current-session", title: "", valueText: "80% used",
                               subtitle: "Resets in 45 minutes", progress: 0.8, style: .progress)
        let work = account(.claude, [used, metric("weekly-all-models", "Resets Tue 11:00")])
        let other = account(.openCodeGo, [metric("monthly-usage", "Resets Mon 03:00", 0)])
        let items = CapacityRefill.upcoming(for: [work, other], at: now,
                                            timeZone: try #require(TimeZone(secondsFromGMT: 7200)))
        #expect(items.map(\.window) == [.session, .monthly, .weekly])
        #expect(items.map(\.accountID) == [work.accountID, other.accountID, work.accountID])
        #expect(items.map(\.estimated) == [true, false, false])
        #expect(items.map { $0.date.timeIntervalSince(now) } == [2700, 3600, 118800])
        #expect(abs(try #require(items.first).remaining - 0.2) < 0.0001)
        #expect(Set(items.map(\.id)).count == 3)
    }

    @Test func tiesPutLeastRemainingFirstAndKeepStableIDs() {
        let a = account(.chatGPT, [metric("weekly-limit", "Resets in 2h", 0.9)])
        let b = account(.chatGPT, [metric("weekly-limit", "Resets in 2h", 0.1)])
        let c = account(.chatGPT, [metric("weekly-limit", "Resets in 2h", 0.1)])
        let items = CapacityRefill.upcoming(for: [a, b, c], at: now)
        #expect(items.map(\.remaining) == [0.1, 0.1, 0.9])
        #expect(items == CapacityRefill.upcoming(for: [c, b, a], at: now))
        #expect(Set(items.map(\.id)).count == 3)
    }

    @Test func countdownIsAnchoredToCaptureAndExpiresEvenWithoutNewData() {
        let work = account(.grok, [metric("weekly-limit", "Resets in 10 min")])
        let before = CapacityRefill.upcoming(for: [work], at: now.addingTimeInterval(599))
        #expect(before.first?.date == now.addingTimeInterval(600))
        #expect(CapacityRefill.upcoming(for: [work], at: now.addingTimeInterval(600)).isEmpty)
    }

    @Test func dropsOldOrFutureSnapshots() {
        let work = account(.gemini, [metric("weekly-limit", "Resets in 3h")])
        #expect(CapacityRefill.upcoming(for: [work], at: now.addingTimeInterval(-1)).isEmpty)
        #expect(CapacityRefill.upcoming(for: [work], at: now.addingTimeInterval(899)).count == 1)
        #expect(CapacityRefill.upcoming(for: [work], at: now.addingTimeInterval(900)).isEmpty)
    }

    @Test func ignoresUnknownModelOnlyAndInvalidReadings() {
        let work = account(.chatGPT, [metric("spark-weekly-limit", "Resets in 1h"),
                                     metric("weekly-limit", "Resets Jan 2, 2024 (UTC)"),
                                     metric("five-hour-limit", "Resets in 15min", 1.01)])
        let other = account(.claude, [metric("weekly-all-models", "Reset time unknown")])
        #expect(CapacityRefill.upcoming(for: [work, other], at: now, timeZone: utc).isEmpty)
    }

    @Test func omitsNonCurrentAndUnreportedQuotas() {
        var work = account(.claude, [metric("current-session", "Resets in 1h")])
        for state in [RefreshState.failed(message: ""), .stale(lastSuccess: now, message: ""),
                      .refreshing(trigger: .manual), .authRequired(message: ""),
                      .success(lastSuccess: now.addingTimeInterval(-10))] {
            work.refreshState = state
            #expect(CapacityRefill.upcoming(for: [work], at: now).isEmpty)
        }
        work.refreshState = .success(lastSuccess: now)
        work.snapshot?.quotaAvailability = .notReported
        #expect(CapacityRefill.upcoming(for: [work], at: now).isEmpty)
    }

    @Test func toolbarSkipsBusyOrDisconnectedAccountsButKeepsRetryAvailable() {
        var busy = account(.claude, [])
        busy.refreshState = .refreshing(trigger: .background)
        var retry = account(.chatGPT, [])
        retry.refreshState = .stale(lastSuccess: now, message: "Timeout")
        var disconnected = account(.gemini, [])
        disconnected.refreshState = .authRequired(message: "")
        #expect([busy, retry, disconnected].filter(\.canRefreshFromToolbar) == [retry])
        var state = DashboardState(services: [retry])
        DashboardReducer.reduce(&state, event: .account(retry.accountID, .authRequired(message: "")), now: now)
        #expect(!state.service(.chatGPT).canRefreshFromToolbar)
    }

    @Test func onlyLoginCallbackMayRefreshDuringSignIn() {
        var status = account(.openCodeGo, [])
        status.refreshState = .refreshing(trigger: .login)
        for trigger in [RefreshTrigger.manual, .launch, .background, .popover] {
            #expect(status.shouldSkipAutomaticRefresh(trigger: trigger))
        }
        #expect(!status.shouldSkipAutomaticRefresh(trigger: .login))
        #expect(!status.canRefreshFromToolbar)
    }

    @Test func legacyFileCannotReconnectOrOverwriteStoredAccounts() {
        var work = MonitoredAccount.primary(for: .claude)
        let legacy = account(.claude, []).snapshot!
        let restored = AccountMigration.restoring([work], legacySnapshots: [.claude: legacy])
        #expect(restored.first(where: { $0.id == work.id })?.snapshot == nil)
        work.snapshot = account(.claude, [metric("current-session", "Resets 12:00")]).snapshot
        let latest = AccountMigration.restoring([work], legacySnapshots: [.claude: legacy])
        #expect(latest.first(where: { $0.id == work.id }) == work)
    }

    @Test func migrationRestoresPrimaryIdentityAndQuarantinesMismatchedReadings() throws {
        let wrong = try #require(account(.chatGPT, []).snapshot)
        let primary = MonitoredAccount(id: ServiceKind.claude.dataStoreIdentifier, service: .claude, name: "Work",
                                       isPrimary: false, snapshot: wrong)
        let secondary = MonitoredAccount(id: UUID(), service: .claude, name: "Other", isPrimary: false, snapshot: wrong)
        let saved = AccountMigration.restoring([primary, secondary, secondary], legacySnapshots: [.gemini: wrong])
        #expect(saved.count == ServiceKind.allCases.count + 1)
        #expect(saved.allSatisfy { $0.snapshot == nil })
        let state = DashboardState.initial(accounts: saved)
        #expect(state.service(.claude).accountName == "Work")
        #expect(state.account(secondary.id)?.isPrimary == false)
    }

    @Test func providerMismatchPreservesPreviousSnapshotAndRecordsFailure() {
        let previous = account(.claude, [])
        var state = DashboardState(services: [previous])
        let wrong = account(.chatGPT, []).snapshot!
        DashboardReducer.reduce(&state, event: .account(previous.accountID, .refreshSucceeded(wrong)), now: now)
        let result = state.service(.claude)
        #expect(result.snapshot == previous.snapshot)
        #expect(result.connectionStatus == .stale)
        #expect(result.monitoring.failures == 1)
    }
}
