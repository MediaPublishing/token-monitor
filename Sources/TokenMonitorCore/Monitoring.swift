import Foundation

/// Kept in memory per account. Only primary windows with a known end can produce forecasts.
public struct AccountMonitoring: Sendable, Equatable {
    private struct Sample: Sendable, Equatable {
        let time: Date
        let remaining: Double
        let end: Date
        let estimated: Bool
    }
    private var history: [String: [Sample]] = [:]
    public private(set) var loginRequired = false
    public private(set) var failures = 0
    public private(set) var retryAfter: Date?
    private var label: String?
    private var validUntil: Date?

    public func warning(at time: Date) -> String? {
        guard let validUntil, time < validUntil else { return nil }
        return label
    }

    mutating func failed(at now: Date, login: Bool) {
        loginRequired = login
        failures = login ? 0 : min(failures + 1, 4)
        retryAfter = failures < 2 ? nil : now.addingTimeInterval(failures == 2 ? 540 : failures == 3 ? 840 : 1740)
        history.removeAll()
        label = nil
    }

    mutating func record(_ snapshot: ServiceSnapshot) {
        loginRequired = false
        failures = 0
        retryAfter = nil
        label = nil
        let now = snapshot.capturedAt
        var updated: [String: [Sample]] = [:]
        var soonest = TimeInterval.infinity
        for (window, metric, remaining) in snapshot.primaryWindows {
            guard remaining > 0, let reset = metric.resetInstant(capturedAt: now),
                  reset.date > now else { continue }
            let current = Sample(time: now, remaining: remaining, end: reset.date, estimated: reset.estimated)
            var points = history[metric.key, default: []].filter { now.timeIntervalSince($0.time) <= 3600 }
            if let last = points.last {
                let gap = now.timeIntervalSince(last.time)
                let tolerance: TimeInterval = reset.estimated ? 3600 : 60
                if gap <= 0 || gap > 900 || last.end <= now || remaining > last.remaining ||
                    reset.estimated != last.estimated || abs(last.end.timeIntervalSince(reset.date)) > tolerance {
                    points.removeAll()
                }
            }
            if let last = points.last, now.timeIntervalSince(last.time) < 60, points.count > 1 {
                points.removeLast()
            }
            points.append(current)
            updated[metric.key] = Array(points.suffix(64))
            guard points.count >= 3, let first = points.first else { continue }
            let span = now.timeIntervalSince(first.time)
            let spent = first.remaining - remaining
            // Ignore a single burst, measurement noise and marginal predictions.
            guard span >= 600, spent >= 0.01999,
                  zip(points, points.dropFirst()).filter({ $0.remaining > $1.remaining }).count >= 2 else { continue }
            let secondsLeft = remaining * span / spent
            let safety: TimeInterval = reset.estimated ? 3600 : 300
            guard secondsLeft < soonest, secondsLeft * 1.2 + safety < reset.date.timeIntervalSince(now) else { continue }
            soonest = secondsLeft
            let hours = Int((secondsLeft / 3600).rounded(.up))
            label = "\(window.rawValue) may run out \(hours <= 1 ? "within 1h" : "in ~\(hours)h")"
            validUntil = min(now.addingTimeInterval(900), reset.date)
        }
        history = updated
    }
}

public struct LowBalanceAlerts: Sendable {
    public static let choices = [0, 5, 10, 15, 20, 25, 30, 50]
    public private(set) var notified: Set<String>
    public init(notified: Set<String> = []) { self.notified = notified }

    public mutating func observe(_ snapshot: ServiceSnapshot, threshold: Int) -> [String] {
        guard threshold > 0, Self.choices.contains(threshold) else { return [] }
        var warnings: [String] = []
        for (window, metric, fraction) in snapshot.primaryWindows {
            if fraction * 100 > Double(threshold) + 0.000001 {
                notified.remove(metric.key)
            } else if notified.insert(metric.key).inserted {
                warnings.append("\(window.rawValue) \(Int((fraction * 100).rounded()))%")
            }
        }
        return warnings
    }
}

public extension ServiceKind {
    var publicStatusURL: URL {
        switch self {
        case .chatGPT: URL(string: "https://status.openai.com/")!
        case .claude: URL(string: "https://status.claude.com/")!
        case .gemini, .antigravity: URL(string: "https://www.google.com/appsstatus/dashboard/")!
        case .grok: URL(string: "https://status.x.ai/")!
        case .openCodeGo: URL(string: "https://status.opencode.ai/")!
        }
    }

    var publicIndicatorURL: URL? {
        guard self == .chatGPT || self == .claude else { return nil }
        return publicStatusURL.appendingPathComponent("api/v2/status.json")
    }
}

public enum ProviderIndicator: String, Decodable, Sendable {
    case none, minor, major, critical, maintenance

    public static func decode(_ data: Data) -> Self? {
        struct Status: Decodable { let indicator: ProviderIndicator }
        struct Payload: Decodable { let status: Status }
        return try? JSONDecoder().decode(Payload.self, from: data).status.indicator
    }

    public var description: String {
        switch self {
        case .none: "No incident reported"
        case .maintenance: "Provider maintenance"
        case .minor, .major, .critical: "Provider reports issues"
        }
    }
}
