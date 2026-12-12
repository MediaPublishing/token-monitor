import Foundation

public enum ServiceKind: String, CaseIterable, Codable, Sendable {
    case claude
    case chatGPT = "chatgpt"
    case openCodeGo = "opencode-go"

    public var displayOrder: Int {
        switch self {
        case .claude:
            return 0
        case .chatGPT:
            return 1
        case .openCodeGo:
            return 2
        }
    }

    public var displayName: String {
        switch self {
        case .claude:
            return "Claude"
        case .chatGPT:
            return "ChatGPT"
        case .openCodeGo:
            return "OpenCode Go"
        }
    }

    public var usageURL: URL {
        switch self {
        case .claude:
            return URL(string: "https://claude.ai/settings/usage")!
        case .chatGPT:
            return URL(string: "https://chatgpt.com/codex/cloud/settings/usage")!
        case .openCodeGo:
            return OpenCodeGoNavigation.accountURL
        }
    }

    public var loginRequiredMessage: String {
        switch self {
        case .claude:
            return "Claude login required"
        case .chatGPT:
            return "ChatGPT login required"
        case .openCodeGo:
            return "OpenCode Go login required"
        }
    }

    public var dataStoreIdentifier: UUID {
        switch self {
        case .claude:
            return UUID(uuidString: "E54F2F77-0C8B-4A14-A177-74DF3065A38F")!
        case .chatGPT:
            return UUID(uuidString: "2AA8D9AD-9434-4CE0-8329-F51C5FA36627")!
        case .openCodeGo:
            return UUID(uuidString: "C4BBE7F3-4F4D-4CA4-97D9-B28ECF4316A2")!
        }
    }
}

public struct ServicePageExtract: Codable, Equatable, Sendable {
    public let service: ServiceKind
    public let pageTitle: String
    public let url: String
    public let bodyText: String
    public let segments: [String]
    public let links: [String]
    public let bankedResetText: String?
    public let pageTimeZone: String?

    public init(
        service: ServiceKind,
        pageTitle: String,
        url: String,
        bodyText: String,
        segments: [String],
        links: [String] = [],
        bankedResetText: String? = nil,
        pageTimeZone: String? = nil
    ) {
        self.service = service
        self.pageTitle = pageTitle
        self.url = url
        self.bodyText = bodyText
        self.segments = segments
        self.links = links
        self.bankedResetText = bankedResetText
        self.pageTimeZone = pageTimeZone
    }

    private enum CodingKeys: String, CodingKey {
        case service
        case pageTitle
        case url
        case bodyText
        case segments
        case links
        case bankedResetText
        case pageTimeZone
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        service = try container.decode(ServiceKind.self, forKey: .service)
        pageTitle = try container.decode(String.self, forKey: .pageTitle)
        url = try container.decode(String.self, forKey: .url)
        bodyText = try container.decode(String.self, forKey: .bodyText)
        segments = try container.decode([String].self, forKey: .segments)
        links = try container.decodeIfPresent([String].self, forKey: .links) ?? []
        bankedResetText = try container.decodeIfPresent(String.self, forKey: .bankedResetText)
        pageTimeZone = try container.decodeIfPresent(String.self, forKey: .pageTimeZone)
    }
}

public enum UsageMetricStyle: String, Codable, Equatable, Sendable {
    case progress
    case stat
}

public struct UsageMetric: Codable, Equatable, Identifiable, Sendable {
    public let key: String
    public let title: String
    public let valueText: String
    public let subtitle: String?
    public let progress: Double?
    public let style: UsageMetricStyle

    public init(key: String, title: String, valueText: String, subtitle: String?, progress: Double?, style: UsageMetricStyle) {
        self.key = key
        self.title = title
        self.valueText = valueText
        self.subtitle = subtitle
        self.progress = progress
        self.style = style
    }

    public var id: String { key }

    public var displaySubtitle: String? {
        guard let subtitle else {
            return nil
        }
        if key == "weekly-fable", subtitle.localizedCaseInsensitiveContains("Separate weekly limit for Fable") {
            return "Separate Fable limit"
        }
        return compactResetText(subtitle)
    }

    private func compactResetText(_ text: String) -> String {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
        let prefix = #"^(?:resets?\b\s*:?\s*|zurück(?:setzung|setzen|gesetzt)\b\s*:?\s*|bis zum zurücksetzen\s*:\s*)"#
        var reset = normalized.replacingOccurrences(of: prefix, with: "", options: options)
        if reset == normalized {
            guard normalized.range(of: #"^wird\b.*\bzurückgesetzt[.!]?$"#, options: options) != nil else {
                return text
            }
            reset = normalized.replacingOccurrences(of: #"^wird\s+"#, with: "", options: options)
                .replacingOccurrences(of: #"\s+zurückgesetzt[.!]?$"#, with: "", options: options)
        }
        guard !reset.isEmpty else { return "Reset" }
        reset = Self.convertingMeridiemTimesToTwentyFourHour(reset)
        if !reset.lowercased().hasPrefix("in ") {
            reset = reset.replacingOccurrences(of: #",\s*\d{4}\b|\s+\d{4}\b"#, with: "", options: .regularExpression)
        }
        reset = reset.replacingOccurrences(of: #"\b(?:at|on|am|um)\s+"#, with: "", options: options)

        let abbreviations = [
            ("Monday", "Mon"), ("Tuesday", "Tue"), ("Wednesday", "Wed"),
            ("Thursday", "Thu"), ("Friday", "Fri"), ("Saturday", "Sat"), ("Sunday", "Sun"),
            ("Montag", "Mo"), ("Dienstag", "Di"), ("Mittwoch", "Mi"),
            ("Donnerstag", "Do"), ("Freitag", "Fr"), ("Samstag", "Sa"), ("Sonntag", "So"),
            ("January", "Jan"), ("February", "Feb"), ("March", "Mar"), ("April", "Apr"),
            ("June", "Jun"), ("July", "Jul"), ("August", "Aug"), ("September", "Sep"),
            ("October", "Oct"), ("November", "Nov"), ("December", "Dec"),
            ("Januar", "Jan"), ("Februar", "Feb"), ("März", "Mär"), ("Mai", "Mai"),
            ("Juni", "Jun"), ("Juli", "Jul"), ("Oktober", "Okt"), ("Dezember", "Dez")
        ]
        for (word, short) in abbreviations {
            reset = reset.replacingOccurrences(of: "\\b\(word)\\b", with: short, options: options)
        }
        let units = [
            (#"(?<=\d)\s*(?:days?|d)\b\.?"#, "d"),
            (#"(?<=\d)\s*(?:hours?|hrs?|h)\b\.?"#, "h"),
            (#"(?<=\d)\s*(?:minutes?|mins?|min)\b\.?"#, "min"),
            (#"(?<=\d)\s*(?:Tage[n]?|T)\b\.?"#, "T"),
            (#"(?<=\d)\s*(?:Stunden?|Std)\b\.?"#, "Std"),
            (#"(?<=\d)\s*Minuten?\b\.?"#, "min")
        ]
        for (pattern, short) in units {
            reset = reset.replacingOccurrences(of: pattern, with: short, options: options)
        }
        reset = reset.replacingOccurrences(of: #",\s*"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "Reset: \(reset)"
    }

    private static func convertingMeridiemTimesToTwentyFourHour(_ text: String) -> String {
        let pattern = #"\b(\d{1,2})(?::(\d{2}))?\s*([AP]M)\b"#
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }

        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = expression.matches(in: text, options: [], range: range).reversed()
        var result = text

        for match in matches {
            guard
                let fullRange = Range(match.range(at: 0), in: result),
                let hourRange = Range(match.range(at: 1), in: result),
                let meridiemRange = Range(match.range(at: 3), in: result),
                let hour = Int(result[hourRange]), (1...12).contains(hour)
            else {
                continue
            }

            let minute = Range(match.range(at: 2), in: result).map { String(result[$0]) } ?? "00"
            guard let minuteValue = Int(minute), (0...59).contains(minuteValue) else { continue }
            let meridiem = result[meridiemRange].uppercased()
            let convertedHour: Int
            if meridiem == "AM" {
                convertedHour = hour == 12 ? 0 : hour
            } else {
                convertedHour = hour == 12 ? 12 : hour + 12
            }

            result.replaceSubrange(fullRange, with: String(format: "%02d:%@", convertedHour, String(minute)))
        }

        return result
    }
}

public struct ServiceSnapshot: Codable, Equatable, Sendable {
    public enum QuotaAvailability: String, Codable, Sendable { case notReported }
    public let service: ServiceKind
    public let capturedAt: Date
    public let pageTitle: String
    public let url: String
    public let metrics: [UsageMetric]
    public var bankedResets: BankedResetInventory?
    public var quotaAvailability: QuotaAvailability?

    public init(service: ServiceKind, capturedAt: Date, pageTitle: String, url: String, metrics: [UsageMetric], bankedResets: BankedResetInventory? = nil, quotaAvailability: QuotaAvailability? = nil) {
        self.service = service
        self.capturedAt = capturedAt
        self.pageTitle = pageTitle
        self.url = url
        self.metrics = metrics
        self.bankedResets = bankedResets
        self.quotaAvailability = quotaAvailability
    }

    public func metric(for key: String) -> UsageMetric? {
        metrics.first(where: { $0.key == key })
    }

    public var statusMenuTotalScore: Double? {
        observedStatusMenuTotalScore
    }

    public var statusMenuSessionScore: Double? {
        observedStatusMenuSessionScore
    }

    public var observedStatusMenuTotalScore: Double? {
        switch service {
        case .chatGPT:
            return remainingScore(for: "weekly-limit") ?? remainingScore(for: "spark-weekly-limit")
        case .claude:
            return remainingScore(for: "weekly-all-models")
        case .openCodeGo:
            return remainingScore(for: "weekly-usage")
        }
    }

    public var observedStatusMenuSessionScore: Double? {
        switch service {
        case .chatGPT:
            return remainingScore(for: "five-hour-limit") ?? remainingScore(for: "spark-five-hour-limit")
        case .claude:
            return remainingScore(for: "current-session")
        case .openCodeGo:
            return remainingScore(for: "rolling-usage")
        }
    }

    public var capacityScore: Double? {
        let relevantKeys: [String]
        switch service {
        case .chatGPT:
            relevantKeys = ["five-hour-limit", "weekly-limit", "spark-five-hour-limit", "spark-weekly-limit"]
        case .claude:
            relevantKeys = ["current-session", "weekly-all-models", "weekly-sonnet", "claude-design"]
        case .openCodeGo:
            relevantKeys = ["rolling-usage", "weekly-usage", "monthly-usage"]
        }

        let scores = relevantKeys.compactMap { key -> Double? in
            guard let metric = metric(for: key), let progress = metric.progress else {
                return nil
            }

            if metric.valueText.localizedCaseInsensitiveContains("remaining") {
                return progress
            }

            if metric.valueText.localizedCaseInsensitiveContains("used") {
                return max(0, 1 - progress)
            }

            return progress
        }

        guard !scores.isEmpty else {
            return nil
        }

        return scores.min()
    }

    private func remainingScore(for key: String) -> Double? {
        guard let metric = metric(for: key), let progress = metric.progress else {
            return nil
        }

        if metric.valueText.localizedCaseInsensitiveContains("remaining") {
            return progress
        }

        if metric.valueText.localizedCaseInsensitiveContains("used") {
            return max(0, 1 - progress)
        }

        return progress
    }

    fileprivate var primaryLimitNotice: CapacityNotice? {
        // A model-specific allowance is not evidence of an account-wide limit.
        let windows: [(CapacityNotice.Window, String)]
        switch service {
        case .chatGPT: windows = [(.session, "five-hour-limit"), (.weekly, "weekly-limit")]
        case .claude: windows = [(.session, "current-session"), (.weekly, "weekly-all-models")]
        case .openCodeGo: windows = [(.session, "rolling-usage"), (.weekly, "weekly-usage"), (.monthly, "monthly-usage")]
        }
        var lowest: (window: CapacityNotice.Window, remaining: Double)?
        for (window, key) in windows {
            guard let score = remainingScore(for: key), (0...1).contains(score) else { continue }
            if score < (lowest?.remaining ?? .infinity) {
                lowest = (window, score)
            }
        }
        guard let lowest else { return .unavailable }
        guard lowest.remaining < 0.25 else { return nil }
        return lowest.remaining == 0 ? .exhausted(lowest.window) : .low(lowest.window)
    }
}

public enum CapacityNotice: Equatable, Sendable {
    public enum Window: String, Sendable {
        case session = "Session", weekly = "Weekly", monthly = "Monthly"
    }

    case unavailable
    case low(Window)
    case exhausted(Window)

    public var label: String {
        switch self {
        case .unavailable: "Limits unknown"
        case .low(let window): "\(window.rawValue) low"
        case .exhausted(let window): "\(window.rawValue) exhausted"
        }
    }
}

public enum UsageParseError: Error, Equatable, Sendable {
    case authRequired(String)
    case unsupportedLayout(String)
}

public enum RefreshTrigger: String, Codable, Equatable, Sendable {
    case launch
    case popover
    case manual
    case background
    case login
}

public enum RefreshState: Equatable, Sendable {
    case idle
    case refreshing(trigger: RefreshTrigger)
    case success(lastSuccess: Date)
    case stale(lastSuccess: Date, message: String)
    case authRequired(message: String)
    case failed(message: String)
}

public enum ServiceConnectionStatus: String, Equatable, Sendable {
    case healthy
    case refreshing
    case stale
    case authRequired
    case error
}

public struct ServiceStatus: Equatable, Sendable {
    public let accountID: UUID
    public var accountName: String
    public let isPrimary: Bool
    public let service: ServiceKind
    public var snapshot: ServiceSnapshot?
    public var refreshState: RefreshState

    public init(service: ServiceKind, snapshot: ServiceSnapshot?, refreshState: RefreshState,
                accountID: UUID? = nil, accountName: String? = nil, isPrimary: Bool = true) {
        self.accountID = accountID ?? service.dataStoreIdentifier
        self.accountName = accountName ?? service.displayName
        self.isPrimary = isPrimary
        self.service = service
        self.snapshot = snapshot
        self.refreshState = refreshState
    }

    public var connectionStatus: ServiceConnectionStatus {
        switch refreshState {
        case .success:
            return .healthy
        case .refreshing:
            return .refreshing
        case .stale:
            return .stale
        case .authRequired:
            return .authRequired
        case .failed, .idle:
            return snapshot == nil ? .error : .stale
        }
    }

    public var capacityNotice: CapacityNotice? {
        guard connectionStatus == .healthy else { return nil }
        guard let snapshot, snapshot.service == service else { return .unavailable }
        return snapshot.primaryLimitNotice
    }

    public var lastSuccessfulRefresh: Date? {
        switch refreshState {
        case let .success(lastSuccess), let .stale(lastSuccess, _):
            return lastSuccess
        case .refreshing, .authRequired, .failed, .idle:
            return snapshot?.capturedAt
        }
    }

    // Call only for enabled providers. A missing snapshot does not imply that
    // an opted-in OpenCode provider has lost its persistent browser session.
    public func shouldSkipAutomaticRefresh(trigger: RefreshTrigger) -> Bool {
        switch trigger {
        case .launch, .background:
            if trigger == .launch && service == .openCodeGo {
                return false
            }
            if case .authRequired = refreshState, snapshot == nil {
                return true
            }
            if case let .stale(_, message) = refreshState,
               message.localizedCaseInsensitiveContains("login required") {
                return true
            }
            return false
        case .manual, .popover, .login:
            return false
        }
    }
}
