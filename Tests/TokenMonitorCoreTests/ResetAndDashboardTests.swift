import Foundation
import Testing
@testable import TokenMonitorCore

struct ResetAndDashboardTests {
    let now = ISO8601DateFormatter().date(from: "2026-12-13T14:24:00Z")!
    let expiry = ISO8601DateFormatter().date(from: "2026-12-26T05:53:00Z")!
    let card = "Full reset\nExpires Dec 26 at 12:53 AM EST"

    func page(_ service: ServiceKind, _ body: String, zone: String = "America/New_York") -> ServicePageExtract {
        ServicePageExtract(service: service, pageTitle: "Usage", url: service.usageURL.absoluteString,
                           bodyText: body, segments: [], pageTimeZone: zone)
    }

    @Test func midnightZoneAndReminder() throws {
        let inventory = try #require(BankedResetParser.parse(page(.chatGPT, "Usage limit resets\n" + card, zone: "Europe/Zurich"), now: now))
        #expect(inventory.groups.first?.expiresAt == expiry)
        #expect(ResetReminderPlanner.reminders(for: inventory, now: now).first?.fireAt == expiry.addingTimeInterval(-259200))
        #expect(ResetRedemption.nextCheck(inventory, now: now) == expiry.addingTimeInterval(-300))
        let ny = TimeZone(identifier: "America/New_York")!
        #expect(BankedResetParser.expiryDate("Expires Dec 26", now: now, timeZone: ny) == nil)
        #expect(BankedResetParser.expiryDate("Expires Dec 26 at 12:53 AM ABC", now: now, timeZone: ny) == nil)
        #expect(BankedResetParser.expiryDate("Expires Nov 1, 2026 at 1:30 AM", now: now, timeZone: ny) == nil)
        #expect(BankedResetParser.expiryDate("Expires Jan 2 at 12:00 PM EST", now: now, timeZone: ny) ==
                ISO8601DateFormatter().date(from: "2027-01-02T17:00:00Z"))
        #expect(BankedResetParser.expiryDate("Verfällt am 26.12.2026 um 06:53 Uhr MEZ", now: now, timeZone: ny) == expiry)
    }

    @Test func claudeGrantIsSeparateFromWeeklyRefill() throws {
        let text = "All models\nResets Fri 4:00 AM\n90% used\nLimit resets\nWeekly reset\nExpires Dec 26 at 12:53 AM EST\nReset for free\nFable limit reset\nReset for free"
        let time = expiry.addingTimeInterval(-300)
        let snapshot = try ClaudeUsageParser().parse(extract: page(.claude, text), now: time)
        #expect(snapshot.bankedResets?.availableCount(at: time) == 2)
        #expect(snapshot.bankedResets?.groups.last?.expiresAt == nil)
        #expect(snapshot.metrics.count == 1)
        #expect(ResetRedemption.candidate(snapshot, now: time)?.title == "Weekly reset")
        #expect(ResetRedemption.candidate(snapshot, now: time.addingTimeInterval(31)) == nil)
        #expect(BankedResetParser.parse(page(.claude, "All models\nResets Friday"), now: time) == nil)
    }

    @Test func chatGrantRequiresUnusedFreeOfferAndEligibleWindow() throws {
        func candidate(_ percent: Int, _ seconds: Double, cards: Int = 1) throws -> BankedResetGroup? {
            let body = "Weekly limit\n\(percent)% left\nUsage limit resets\n" + Array(repeating: card, count: cards).joined(separator: "\n")
            let time = expiry.addingTimeInterval(-seconds)
            let snapshot = try ChatGPTUsageParser().parse(extract: page(.chatGPT, body), now: time)
            return ResetRedemption.candidate(snapshot, now: time)
        }
        #expect(try candidate(98, 300) == nil)
        #expect(try candidate(80, 300) == nil)
        #expect(try candidate(79, 300) != nil)
        #expect(try candidate(79, 301) == nil)
        #expect(try candidate(0, 1) != nil)
        #expect(try candidate(0, 0) == nil)
        #expect(try candidate(0, 60, cards: 2) == nil)
    }

    @Test func countdownIsApproximateAndTiedToCaptureTime() {
        func label(_ text: String) -> String? {
            UsageMetric(key: "weekly-limit", title: "Weekly", valueText: "98% remaining", subtitle: text,
                progress: 0.98, style: .progress).resetLabel(capturedAt: now, timeZone: TimeZone(identifier: "America/New_York")!)
        }
        #expect(label("Resets in 6d 7h") == "Reset: Sat 19 Dec ≈16:24")
        #expect(label("Resets in 2h 10m") == "Reset: Sun 13 Dec ≈11:34")
        #expect(label("Bis zum Zurücksetzen: 6 Tg. 7Std") == "Reset: Sat 19 Dec ≈16:24")
        #expect(label("Bis zum Zurücksetzen: 6 Tage 7 Stunden") == "Reset: Sat 19 Dec ≈16:24")
        #expect(label("Reset: Fri 11:00") == "Reset: Fri 18 Dec 11:00")
        #expect(label("Resets Dec 16 at 3:20 PM") == "Reset: Wed 16 Dec 15:20")
        #expect(label("Resets Wednesday 15:20") == "Reset: Wed 16 Dec 15:20")
        #expect(label("Wird am Mi. um 15:20 zurückgesetzt") == "Reset: Wed 16 Dec 15:20")
        #expect(label("Resets 1:00 AM") == "Reset: Mon 14 Dec 01:00")
        #expect(label("Resets Jan 1 at 12:30 AM") == "Reset: Fri 1 Jan 00:30")
        #expect(label("Resets December 16, 2026 3:20 PM") == "Reset: Wed 16 Dec 15:20")
        #expect(label("Resets 26:70") == "Reset: 26:70")
        #expect(label("Resets Dec 16") == "Reset: Dec 16")
        #expect(label("Starts with your next message") == "Starts with your next message")
    }

    @Test func grokNeverRedirectsLoginOrReadsXAsUsage() {
        #expect(GrokUsagePage(URL(string: "https://x.com/home")) == .timeline)
        #expect(GrokUsagePage(URL(string: "https://grok.com/dashboard/usage")) == .dashboard)
        for url in ["https://x.com/i/flow/login", "https://x.com/home?state=login",
                    "https://x.com/i/oauth2/authorize", "https://accounts.x.ai/", "https://grok.com/dashboard-login",
                    "http://x.com/home", "https://example.com/dashboard", "https://grok.com:8000/dashboard"] {
            #expect(GrokUsagePage(URL(string: url)) == .other)
        }
    }

    @Test func grokIncludedQuotaIsSeparateFromBilling() throws {
        let parser = DashboardUsageParser(service: .grok)
        let card = "Weekly included usage\n1% used\nGrok Bot 1%"
        let billing = "\nAdditional usage\n30% used\nResets Jan 1, 2027 (UTC)"
        let snapshot = try parser.parse(extract: page(.grok, card + "\nResets Dec 19, 2026 (UTC)" + billing), now: now)
        #expect(snapshot.metrics.count == 1 && snapshot.statusMenuTotalScore == 0.99)
        #expect(snapshot.metrics.first?.resetLabel(capturedAt: now) == "Reset: Sat 19 Dec UTC")
        #expect(snapshot.bankedResets == nil)
        let noDate = try parser.parse(extract: page(.grok, card + billing), now: now)
        #expect(noDate.metrics.first?.subtitle == nil)
        #expect(throws: UsageParseError.self) { try parser.parse(extract: page(.grok, "Weekly included usage\nGrok Bot 1%" + billing), now: now) }
        #expect(throws: UsageParseError.self) { try parser.parse(extract: page(.gemini, card), now: now) }
    }

    @Test func dashboardsOnlyReportObservedLimits() throws {
        let gemini = DashboardUsageParser(service: .gemini)
        let data = try gemini.parse(extract: page(.gemini, "Usage limits\n5-hour limit\n20% used\nResets 5:30 PM\nWeekly usage\n71% left"), now: now)
        #expect(data.statusMenuSessionScore == 0.8 && data.statusMenuTotalScore == 0.71)
        #expect(data.metrics.first?.displaySubtitle == "Reset: 17:30")
        let grok = DashboardUsageParser(service: .grok)
        let shared = try grok.parse(extract: page(.grok, "Weekly shared pool\n10% remaining"), now: now)
        #expect(shared.statusMenuTotalScore == 0.1 && shared.statusMenuSessionScore == nil)
        #expect(shared.bankedResets == nil && data.bankedResets == nil)
        #expect(throws: UsageParseError.self) { try grok.parse(extract: page(.gemini, "Weekly\n50% used"), now: now) }
        #expect(throws: UsageParseError.self) { try gemini.parse(extract: page(.gemini, "Weekly\n100%"), now: now) }
        #expect(throws: UsageParseError.self) { try gemini.parse(extract: page(.gemini, "Weekly\n20% used\n100% used"), now: now) }
        #expect(throws: UsageParseError.self) { try grok.parse(extract: page(.grok, "Weekly\n10% left\nWeekly\n50% left"), now: now) }
    }
}
