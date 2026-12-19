import Foundation
import Testing
@testable import TokenMonitorCore

struct CapacityValidationTests {
    private func page(_ service: ServiceKind, _ body: String) -> ServicePageExtract {
        let url = service == .openCodeGo ? "https://opencode.ai/console/wrk_demo/go" : service.usageURL.absoluteString
        return ServicePageExtract(service: service, pageTitle: "Usage", url: url,
                           bodyText: body, segments: [])
    }

    @Test(arguments: ["101", "100,1", "-95", "−90", "1.2.3"])
    func impossiblePercentagesAreNotQuotaReadings(_ value: String) {
        #expect(throws: UsageParseError.self) {
            try ChatGPTUsageParser().parse(extract: page(.chatGPT, "Weekly limit\n\(value)% left"), now: .now)
        }
        #expect(throws: UsageParseError.self) {
            try ClaudeUsageParser().parse(extract: page(.claude, "Current session\n\(value)% used"), now: .now)
        }
        #expect(throws: UsageParseError.unsupportedLayout("OpenCode Go usage layout could not be parsed")) {
            try OpenCodeGoUsageParser().parse(extract: page(.openCodeGo, "Rolling usage\n\(value)%"), now: .now)
        }
    }

    @Test(arguments: ["5 % verbleibend", "5% übrig", "5% left", "5% remaining"])
    func explicitRemainingIsNotUsed(_ value: String) throws {
        let snapshot = try OpenCodeGoUsageParser().parse(
            extract: page(.openCodeGo, "Wöchentliche Nutzung\n\(value)"), now: .now)
        #expect(snapshot.statusMenuTotalScore == 0.05)
        #expect(snapshot.metrics.first?.valueText == "5% remaining")
    }

    @Test(arguments: ["Sonnet", "Opus", "Zusätzliche Verwendung", "Nutzungsguthaben"])
    func claudeDoesNotBorrowOtherQuotas(_ heading: String) {
        let body = "All models\nLoading\n\(heading)\nResets Friday\n3% used"
        #expect(throws: UsageParseError.self) {
            try ClaudeUsageParser().parse(extract: page(.claude, body), now: .now)
        }
    }
}
