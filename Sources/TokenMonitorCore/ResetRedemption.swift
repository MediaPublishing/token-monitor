import Foundation

public enum ResetRedemption {
    public static let lead: TimeInterval = 5 * 60

    /// Only fresh, singular, dated offers. Unknown windows and add-on usage
    /// cannot authorize spending a general reset.
    public static func candidate(_ snapshot: ServiceSnapshot, now: Date) -> BankedResetGroup? {
        guard snapshot.service.supportsResetGrants, let inventory = snapshot.bankedResets,
              inventory.capturedAt == snapshot.capturedAt,
              (0...30).contains(now.timeIntervalSince(snapshot.capturedAt)) else { return nil }
        let due = inventory.availableGroups(at: now).filter {
            guard let expiry = $0.expiresAt else { return false }
            return expiry.timeIntervalSince(now) <= lead
        }
        guard due.count == 1, let offer = due.first, offer.count == 1, !offer.expiryText.isEmpty else { return nil }
        let chat = snapshot.service == .chatGPT
        let session = snapshot.metric(for: chat ? "five-hour-limit" : "current-session")
        let weekly = snapshot.metric(for: chat ? "weekly-limit" : "weekly-all-models")
        let targets: [UsageMetric?]
        switch offer.title {
        case "5-hour reset": targets = [session]
        case "Weekly reset": targets = [weekly]
        case "Full reset" where chat: targets = [session, weekly]
        case "Fable reset" where !chat: targets = [snapshot.metric(for: "weekly-fable")]
        default: return nil
        }
        let eligible = targets.compactMap { $0 }.contains { metric in
            guard let progress = metric.progress, (0...1).contains(progress) else { return false }
            let used: Double
            if metric.valueText.hasSuffix("% used") { used = progress }
            else if metric.valueText.hasSuffix("% remaining") { used = 1 - progress }
            else { return false }
            return chat ? used > 0.20 : used > 0
        }
        return eligible ? offer : nil
    }

    public static func nextCheck(_ inventory: BankedResetInventory, now: Date) -> Date? {
        inventory.availableGroups(at: now).compactMap(\.expiresAt).map {
            $0.addingTimeInterval(-lead)
        }.filter { $0 > now }.min()
    }
}
