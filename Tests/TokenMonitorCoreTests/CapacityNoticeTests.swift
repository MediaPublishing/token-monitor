import Foundation
import Testing
@testable import TokenMonitorCore

struct CapacityNoticeTests {
    private func status(_ service: ServiceKind, _ body: String) throws -> ServiceStatus {
        let parser: any UsageParsing
        switch service {
        case .claude: parser = ClaudeUsageParser()
        case .chatGPT: parser = ChatGPTUsageParser()
        case .openCodeGo: parser = OpenCodeGoUsageParser()
        case .gemini, .grok: parser = DashboardUsageParser(service: service)
        case .antigravity: throw UsageParseError.unsupportedLayout("Antigravity is read from agy usage, not a page")
        }
        let page = ServicePageExtract(service: service, pageTitle: "Usage",
            url: service == .openCodeGo ? "https://opencode.ai/console/wrk_demo/go" : service.usageURL.absoluteString,
            bodyText: body, segments: [])
        let snapshot = try parser.parse(extract: page, now: .now)
        return ServiceStatus(service: service, snapshot: snapshot, refreshState: .success(lastSuccess: snapshot.capturedAt))
    }

    @Test func reportsOnlyAccountWideWindowsAndUsesTheTightest() throws {
        let claude = try status(.claude, "Current session\n86% used\nAll models\nResets Friday\n100% used")
        #expect(claude.capacityNotice == .exhausted(.weekly))
        #expect(claude.connectionStatus == .healthy)
        let modelOnly = try status(.chatGPT, "GPT-5.3-Codex-Spark weekly limit\n0% left")
        #expect(modelOnly.capacityNotice == .unavailable)
        let plan = try status(.chatGPT, "Weekly limit\n75% remaining\nGPT-5.3-Codex-Spark weekly limit\n0% left")
        #expect(plan.capacityNotice == nil)
        let monthly = try status(.openCodeGo, "Weekly usage\n5% used\nMonthly usage\n2% left")
        #expect(monthly.capacityNotice == .low(.monthly))
    }

    @Test func warningIsBasedOnUnroundedRemainingNotUsedPercent() throws {
        #expect(try status(.chatGPT, "Weekly limit\n75% used").capacityNotice == nil)
        #expect(try status(.chatGPT, "Weekly limit\n75,1% used").capacityNotice == .low(.weekly))
        #expect(try status(.claude, "Current session\n99.9% used").capacityNotice == .low(.session))
        #expect(try status(.claude, "Current session\n100% used").capacityNotice == .exhausted(.session))
    }

    @Test func staleRetryAndLoginNeverWarnBasedOnOldReadings() throws {
        var account = try status(.chatGPT, "5-hour limit\n2% left")
        #expect(account.capacityNotice == .low(.session))
        for state in [RefreshState.refreshing(trigger: .manual), .stale(lastSuccess: .now, message: "Timeout"),
                      .authRequired(message: "Login"), .failed(message: "Failure")] {
            account.refreshState = state
            #expect(account.capacityNotice == nil)
        }
    }
}
