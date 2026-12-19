import Foundation
import Testing
@testable import TokenMonitorCore

struct ChatGPTUsageParserTests {
    @Test func parsesCurrentChatGPTUsageLayout() throws {
        let bodyText = try FixtureLoader.text(named: "chatgpt-usage-body")
        let extract = ServicePageExtract(
            service: .chatGPT,
            pageTitle: "Usage dashboard",
            url: "https://chatgpt.com/codex/cloud/settings/usage",
            bodyText: bodyText,
            segments: []
        )

        let snapshot = try ChatGPTUsageParser().parse(extract: extract, now: Date(timeIntervalSince1970: 1_700_000_000))

        #expect(snapshot.service == .chatGPT)
        #expect(snapshot.metrics.count == 5)
        #expect(snapshot.metric(for: "five-hour-limit")?.valueText == "99% remaining")
        #expect(snapshot.metric(for: "five-hour-limit")?.progress == 0.99)
        #expect(snapshot.metric(for: "five-hour-limit")?.subtitle == "Resets 5:55 PM")
        #expect(snapshot.metric(for: "weekly-limit")?.valueText == "100% remaining")
        #expect(snapshot.metric(for: "weekly-limit")?.progress == 1.0)
        #expect(snapshot.metric(for: "spark-five-hour-limit")?.valueText == "100% remaining")
        #expect(snapshot.metric(for: "spark-weekly-limit")?.valueText == "100% remaining")
        #expect(snapshot.metric(for: "credits-remaining")?.valueText == "0")
    }

    @Test func throwsAuthRequiredForChatGPTLoginPage() throws {
        let bodyText = try FixtureLoader.text(named: "chatgpt-auth-body")
        let extract = ServicePageExtract(
            service: .chatGPT,
            pageTitle: "Log in",
            url: "https://chatgpt.com/auth/login",
            bodyText: bodyText,
            segments: []
        )

        #expect(throws: UsageParseError.authRequired("ChatGPT login required")) {
            try ChatGPTUsageParser().parse(extract: extract, now: .now)
        }
    }

    @Test func throwsAuthRequiredForGermanChatGPTLoginPage() throws {
        let extract = ServicePageExtract(
            service: .chatGPT,
            pageTitle: "ChatGPT: Chat, Work, Create & Code with AI",
            url: "https://chatgpt.com/",
            bodyText: """
            Melde dich an
            Anmelden
            Mit Google fortfahren
            Kostenlos registrieren
            """,
            segments: []
        )

        #expect(throws: UsageParseError.authRequired("ChatGPT login required")) {
            try ChatGPTUsageParser().parse(extract: extract, now: .now)
        }
    }

    @Test func parsesGermanChatGPTUsageLayout() throws {
        let extract = ServicePageExtract(
            service: .chatGPT,
            pageTitle: "Nutzung",
            url: "https://chatgpt.com/codex/cloud/settings/analytics#usage",
            bodyText: """
            Nutzung

            5-Stunden-Nutzungslimit
            82 % verbleibend
            Zurücksetzung um 21:10

            Wöchentliches Nutzungslimit
            64 % verbleibend
            Zurücksetzung in 5 Tagen

            GPT-5.4-Codex 5-Stunden-Nutzungslimit
            91 % verbleibend

            GPT-5.4-Codex wöchentliches Nutzungslimit
            88 % verbleibend

            Verbleibendes Guthaben
            12,50
            """,
            segments: []
        )

        let snapshot = try ChatGPTUsageParser().parse(extract: extract, now: .now)

        #expect(snapshot.metric(for: "five-hour-limit")?.valueText == "82% remaining")
        #expect(snapshot.metric(for: "weekly-limit")?.valueText == "64% remaining")
        #expect(snapshot.metric(for: "spark-five-hour-limit")?.valueText == "91% remaining")
        #expect(snapshot.metric(for: "spark-weekly-limit")?.valueText == "88% remaining")
        #expect(snapshot.metric(for: "credits-remaining")?.valueText == "12,50")
    }

    @Test func parsesVariantChatGPTUsageLayoutWithNewerModelTitles() throws {
        let bodyText = try FixtureLoader.text(named: "chatgpt-usage-body-variant")
        let extract = ServicePageExtract(
            service: .chatGPT,
            pageTitle: "Usage dashboard",
            url: "https://chatgpt.com/codex/cloud/settings/usage",
            bodyText: bodyText,
            segments: []
        )

        let snapshot = try ChatGPTUsageParser().parse(extract: extract, now: Date(timeIntervalSince1970: 1_700_000_123))

        #expect(snapshot.metric(for: "five-hour-limit")?.valueText == "82% remaining")
        #expect(snapshot.metric(for: "weekly-limit")?.valueText == "64% remaining")
        #expect(snapshot.metric(for: "spark-five-hour-limit")?.title == "GPT-5.4-Codex 5-hour usage limit")
        #expect(snapshot.metric(for: "spark-five-hour-limit")?.valueText == "91% remaining")
        #expect(snapshot.metric(for: "spark-weekly-limit")?.title == "GPT-5.4-Codex weekly usage limit")
        #expect(snapshot.metric(for: "spark-weekly-limit")?.valueText == "88% remaining")
        #expect(snapshot.metric(for: "credits-remaining")?.valueText == "12.50")
    }

    @Test func keepsWeeklyResetFromRicherDuplicateUsageSegment() throws {
        let extract = ServicePageExtract(
            service: .chatGPT,
            pageTitle: "Codex",
            url: "https://chatgpt.com/codex/cloud/settings/analytics#usage",
            bodyText: "",
            segments: [
                """
                Weekly usage limit
                87%
                remaining
                Resets Apr 23, 2026 12:55 PM
                """,
                """
                Weekly usage limit
                87%
                remaining
                """,
                """
                5 hour usage limit
                97%
                remaining
                Resets 12:30 PM
                """,
                """
                GPT-5.3-Codex-Spark Weekly usage limit
                100%
                remaining
                """
            ]
        )

        let snapshot = try ChatGPTUsageParser().parse(extract: extract, now: .now)

        #expect(snapshot.metric(for: "weekly-limit")?.valueText == "87% remaining")
        #expect(snapshot.metric(for: "weekly-limit")?.subtitle == "Resets Apr 23, 2026 12:55 PM")
    }

    @Test func parsesPartialChatGPTUsageLayoutWithoutFailingWholeSnapshot() throws {
        let bodyText = """
        Usage dashboard
        Balance

        5 hour usage limit
        98%
        remaining
        Resets Apr 16, 2026 12:55 PM

        GPT-5.4-Codex Weekly usage limit
        100%
        remaining
        """

        let extract = ServicePageExtract(
            service: .chatGPT,
            pageTitle: "Usage dashboard",
            url: "https://chatgpt.com/codex/cloud/settings/usage",
            bodyText: bodyText,
            segments: []
        )

        let snapshot = try ChatGPTUsageParser().parse(extract: extract, now: .now)

        #expect(snapshot.metrics.count == 2)
        #expect(snapshot.metric(for: "five-hour-limit")?.valueText == "98% remaining")
        #expect(snapshot.metric(for: "five-hour-limit")?.subtitle == "Resets Apr 16, 2026 12:55 PM")
        #expect(snapshot.metric(for: "spark-weekly-limit")?.valueText == "100% remaining")
    }

    @Test func parsesSingleSharedLimitWithoutInventingModelMetricsFromCollapsedPageText() throws {
        let extract = ServicePageExtract(
            service: .chatGPT,
            pageTitle: "Codex",
            url: "https://chatgpt.com/codex/cloud/settings/analytics#usage",
            bodyText: """
            CodeSecurityAppDocsPROSettingsGeneralEnvironmentsCode reviewConnectorsAnalyticsData controlsCodex and Work AnalyticsUsageBalanceCodex and Work share the same usage limit.Weekly usage limit63% remaining Resets Sep 6, 2026 10:32 PMCredits remaining0Usage limit resetsUse a reset to restore your 5-hour limit, weekly limit, or both.TurnsBy modelgpt-5.6-sol
            Weekly usage limit
            63%
            remaining
            Resets Sep 6, 2026 10:32 PM
            Credits remaining
            0
            """,
            segments: [
                """
                Weekly usage limit
                63%
                remaining
                Resets Sep 6, 2026 10:32 PM
                """,
                "Credits remaining\n0"
            ]
        )

        let snapshot = try ChatGPTUsageParser().parse(extract: extract, now: .now)

        #expect(snapshot.metrics.map(\.key) == ["weekly-limit", "credits-remaining"])
        #expect(snapshot.metric(for: "weekly-limit")?.valueText == "63% remaining")
        #expect(snapshot.metric(for: "weekly-limit")?.subtitle == "Resets Sep 6, 2026 10:32 PM")
    }

    @Test func parsesShortGermanLimitLabels() throws {
        let extract = ServicePageExtract(
            service: .chatGPT,
            pageTitle: "Nutzung",
            url: "https://chatgpt.com/codex/cloud/settings/analytics#usage",
            bodyText: """
            5-Stunden-Limit
            82 % verbleibend
            Zurücksetzung um 21:10

            Wöchentliches Limit
            64 % verbleibend
            Zurücksetzung in 5 Tagen
            """,
            segments: []
        )

        let snapshot = try ChatGPTUsageParser().parse(extract: extract, now: .now)

        #expect(snapshot.metric(for: "five-hour-limit")?.valueText == "82% remaining")
        #expect(snapshot.metric(for: "weekly-limit")?.valueText == "64% remaining")
    }

    @Test func ignoresIncompleteSegmentCardsWhileKeepingAValidSingleLimit() throws {
        let extract = ServicePageExtract(
            service: .chatGPT,
            pageTitle: "Codex",
            url: "https://chatgpt.com/codex/cloud/settings/usage",
            bodyText: """
            Usage dashboard
            5 hour usage limit
            97% remaining
            Resets 10:57 PM
            """,
            segments: [
                "Weekly usage limit",
                "Credits remaining"
            ]
        )

        let snapshot = try ChatGPTUsageParser().parse(extract: extract, now: .now)

        #expect(snapshot.metrics.map(\.key) == ["five-hour-limit"])
        #expect(snapshot.metric(for: "five-hour-limit")?.valueText == "97% remaining")
    }

    @Test func rejectsLoadingStateThatOnlyContainsCredits() throws {
        let extract = ServicePageExtract(
            service: .chatGPT,
            pageTitle: "Codex",
            url: "https://chatgpt.com/codex/cloud/settings/usage",
            bodyText: """
            Usage dashboard
            Loading usage data
            Credits remaining
            0
            """,
            segments: [
                "Credits remaining\n0"
            ]
        )

        #expect(throws: UsageParseError.unsupportedLayout("ChatGPT usage layout could not be parsed")) {
            try ChatGPTUsageParser().parse(extract: extract, now: .now)
        }
    }
    @Test func parsesUnifiedPlanLimitsAndInlineCredits() throws {
        let extract = ServicePageExtract(service: .chatGPT, pageTitle: "ChatGPT", url: "https://chatgpt.com/#settings/Usage", bodyText: "", segments: [
            "Weekly limit\nResets in 5d 23h\n85% left",
            "62,500 credits remaining\nCurrent balance\nAdd more"
        ])
        let snapshot = try ChatGPTUsageParser().parse(extract: extract, now: .now)
        #expect(snapshot.metrics.map(\.key) == ["weekly-limit", "credits-remaining"])
        #expect(snapshot.metric(for: "weekly-limit")?.valueText == "85% remaining")
        #expect(snapshot.metric(for: "weekly-limit")?.progress == 0.85)
        #expect(snapshot.metric(for: "weekly-limit")?.subtitle == "Resets in 5d 23h")
        #expect(snapshot.metric(for: "credits-remaining")?.valueText == "62,500")
        #expect(snapshot.metric(for: "credits-remaining")?.title == "Credits remaining")
    }

    @Test(arguments: ["Weekly limit", "5-hour limit", "GPT-6.1-Sol weekly limit", "GPT-5.3-Codex-Spark 5-hour limit"])
    func parsesLeftAtBudgetBoundaries(title: String) throws {
        for value in [0, 100] {
            let extract = ServicePageExtract(service: .chatGPT, pageTitle: "Usage", url: "https://chatgpt.com/", bodyText: "\(title)\nResets in 0h 1m\n\(value)% left", segments: [])
            let snapshot = try ChatGPTUsageParser().parse(extract: extract, now: .now)
            #expect(snapshot.metrics.count == 1)
            #expect(snapshot.metrics[0].progress == Double(value) / 100)
            #expect(snapshot.metrics[0].subtitle == "Resets in 0h 1m")
        }
    }

    @Test func doesNotBorrowValueOrResetFromNextLimit() throws {
        let extract = ServicePageExtract(service: .chatGPT, pageTitle: "Usage", url: "https://chatgpt.com/", bodyText: "5-hour limit\nLoading\nWeekly limit\n80% remaining\nResets tomorrow\nCredits remaining\n0", segments: [])
        let snapshot = try ChatGPTUsageParser().parse(extract: extract, now: .now)
        #expect(snapshot.metric(for: "five-hour-limit") == nil)
        let noReset = ServicePageExtract(service: .chatGPT, pageTitle: "Usage", url: "https://chatgpt.com/", bodyText: "5-hour limit\n20% remaining\nWeekly limit\n80% remaining\nResets tomorrow", segments: [])
        #expect(try ChatGPTUsageParser().parse(extract: noReset, now: .now).metric(for: "five-hour-limit")?.subtitle == nil)
    }

    @Test(arguments: ["Weekly limit\nLoading\n62,500 credits remaining", "Weekly limit\nLoading\nDaily usage\n0% left", "Weekly limit\nFailed to load usage", "Buy credits to extend usage\n62,500 credits remaining"])
    func rejectsMissingPlanBudget(body: String) throws {
        let extract = ServicePageExtract(service: .chatGPT, pageTitle: "Usage", url: "https://chatgpt.com/", bodyText: body, segments: [])
        #expect(throws: UsageParseError.unsupportedLayout("ChatGPT usage layout could not be parsed")) {
            try ChatGPTUsageParser().parse(extract: extract, now: .now)
        }
    }

    @Test(arguments: ["Verbleibendes Guthaben", "Guthaben verbleibend"])
    func respectsGermanCreditCardBoundary(title: String) throws {
        let extract = ServicePageExtract(service: .chatGPT, pageTitle: "Usage", url: "https://chatgpt.com/", bodyText: "Weekly limit\n85% left\n\(title)\n12,50\nResets tomorrow", segments: [])
        let snapshot = try ChatGPTUsageParser().parse(extract: extract, now: .now)
        #expect(snapshot.metric(for: "weekly-limit")?.subtitle == nil)
        #expect(snapshot.metric(for: "credits-remaining")?.valueText == "12,50")
        #expect(snapshot.metric(for: "credits-remaining")?.title == title)
    }

    @Test(arguments: ["7 left", "Loading\nCode review\n93% remaining", "Code review 93% remaining",
                      "Resets in 6d\nLoading\n93% left", "7% left over", "Loading\n93% left"])
    func rejectsUnrelatedProgress(_ suffix: String) {
        let page = ServicePageExtract(service: .chatGPT, pageTitle: "Usage", url: ServiceKind.chatGPT.usageURL.absoluteString,
            bodyText: "Weekly limit\n\(suffix)", segments: ["Weekly limit", "93% remaining"])
        #expect(throws: UsageParseError.self) { try ChatGPTUsageParser().parse(extract: page, now: .now) }
    }

    @Test(arguments: ["Code review weekly limit", "Weekly limit for images", "Audio 5-hour usage limit",
                      "Use a reset to restore your 5-hour limit, weekly limit, or both."])
    func ignoresUnrelatedLimitHeadings(_ title: String) {
        let body = "\(title)\n93% remaining"
        let page = ServicePageExtract(service: .chatGPT, pageTitle: "Usage", url: ServiceKind.chatGPT.usageURL.absoluteString,
            bodyText: body, segments: [body])
        #expect(throws: UsageParseError.self) { try ChatGPTUsageParser().parse(extract: page, now: .now) }
    }

    @Test func splitPercentageKeepsDirectionWithoutBorrowingAdjacentReset() throws {
        let page = ServicePageExtract(service: .chatGPT, pageTitle: "Usage", url: ServiceKind.chatGPT.usageURL.absoluteString,
            bodyText: "Weekly limit\n37\n%\nused\nCode review\nResets tomorrow", segments: [])
        let metric = try ChatGPTUsageParser().parse(extract: page, now: .now).metric(for: "weekly-limit")
        #expect(metric?.valueText == "37% used")
        #expect(metric?.subtitle == nil)
    }

    @Test func doesNotBorrowCreditBalanceAcrossLocalizedCards() throws {
        let extract = ServicePageExtract(service: .chatGPT, pageTitle: "Usage", url: "https://chatgpt.com/", bodyText: "Weekly limit\n85% left\nCredits remaining\nLoading\nGuthaben verbleibend\n12,50", segments: [])
        let snapshot = try ChatGPTUsageParser().parse(extract: extract, now: .now)
        #expect(snapshot.metric(for: "credits-remaining") == nil)
    }

}
