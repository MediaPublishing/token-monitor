import Foundation
import Testing
@testable import TokenMonitorCore

struct MonitoringTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func reading(_ minute: Int, _ percent: Int, _ reset: String = "Resets in 2d 3h") -> ServiceSnapshot {
        ServiceSnapshot(service: .claude, capturedAt: start.addingTimeInterval(Double(minute * 60)),
                        pageTitle: "", url: "", metrics: [
            UsageMetric(key: "weekly-all-models", title: "Weekly", valueText: "\(100 - percent)% used",
                        subtitle: reset, progress: Double(100 - percent) / 100, style: .progress)
        ])
    }

    @Test func forecastRequiresSustainedPaceAndExpires() {
        var monitor = AccountMonitoring()
        monitor.record(reading(0, 80))
        monitor.record(reading(5, 77))
        let now = start.addingTimeInterval(600)
        #expect(monitor.warning(at: now) == nil)
        monitor.record(reading(10, 74))
        #expect(monitor.warning(at: now)?.contains("Weekly") == true)
        #expect(monitor.warning(at: now.addingTimeInterval(901)) == nil)
        monitor.failed(at: now, login: false)
        #expect(monitor.warning(at: now) == nil)
    }

    @Test func noForecastAfterBurstGapRefillOrNewWindow() {
        for third in [reading(10, 77), reading(10, 100), reading(10, 72, "Resets in 6d 3h"),
                      reading(10, 70, "Resets Dec 19, 2026 (UTC)"), reading(40, 60), reading(10, 0)] {
            var monitor = AccountMonitoring()
            monitor.record(reading(0, 80))
            monitor.record(reading(5, 77))
            monitor.record(third)
            #expect(monitor.warning(at: third.capturedAt) == nil)
        }
        var slow = AccountMonitoring()
        for t in [0, 5, 10] { slow.record(reading(t, 95 - t / 5, "Resets in 20min")) }
        #expect(slow.warning(at: start.addingTimeInterval(600)) == nil)
    }

    @Test func alertAtBoundaryOnceEvenAfterRelaunch() {
        var alerts = LowBalanceAlerts()
        #expect(alerts.observe(reading(0, 21), threshold: 20).isEmpty)
        #expect(alerts.observe(reading(1, 20), threshold: 20) == ["Weekly 20%"])
        var restart = LowBalanceAlerts(notified: alerts.notified)
        #expect(restart.observe(reading(2, 12), threshold: 20).isEmpty)
        #expect(restart.observe(reading(3, 100), threshold: 20).isEmpty)
        #expect(restart.observe(reading(4, 0), threshold: 20) == ["Weekly 0%"])
        var off = LowBalanceAlerts()
        #expect(off.observe(reading(5, 0), threshold: 0).isEmpty)
    }

    @Test func eventNotMessageControlsReconnect() {
        let snapshot = reading(0, 80)
        var state = DashboardState.initial(lastSnapshots: [.claude: snapshot])
        DashboardReducer.reduce(&state, event: .service(.claude, .refreshFailed(message: "login required")))
        #expect(!state.service(.claude).needsLogin)
        DashboardReducer.reduce(&state, event: .service(.claude, .authRequired(message: "Anmeldung nötig")))
        let account = state.service(.claude)
        #expect(account.needsLogin && account.snapshot == snapshot)
        #expect(account.shouldSkipAutomaticRefresh(trigger: .background))
        #expect(!account.shouldSkipAutomaticRefresh(trigger: .login))
        DashboardReducer.reduce(&state, event: .service(.claude, .refreshSucceeded(snapshot)))
        #expect(!state.service(.claude).needsLogin)
    }

    @Test func retriesSlowDownAndRecover() {
        var monitor = AccountMonitoring()
        for wait in [0, 540, 840, 1740, 1740] {
            monitor.failed(at: start, login: false)
            #expect((monitor.retryAfter ?? start).timeIntervalSince(start) == Double(wait))
        }
        monitor.record(reading(1, 50))
        #expect(monitor.retryAfter == nil && monitor.failures == 0)
    }

    @Test func statusIsExplicitNotInferredFromLocalErrors() {
        #expect(ProviderIndicator.decode(Data(#"{"status":{"indicator":"major"}}"#.utf8)) == .major)
        #expect(ProviderIndicator.decode(Data(#"{"status":{"indicator":"none"}}"#.utf8)) == ProviderIndicator.none)
        #expect(ProviderIndicator.decode(Data(#"{"status":{"indicator":"new"}}"#.utf8)) == nil)
        #expect(ProviderIndicator.decode(Data("error".utf8)) == nil)
        #expect(ServiceKind.allCases.allSatisfy { $0.publicStatusURL.scheme == "https" })
        #expect(ServiceKind.allCases.compactMap(\.publicIndicatorURL).count == 2)
    }
}
