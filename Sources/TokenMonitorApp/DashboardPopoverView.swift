import SwiftUI
import TokenMonitorCore

struct DashboardPopoverView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            let services = model.dashboardServices
            if services.isEmpty {
                HStack {
                    Text("Choose accounts to show in Providers.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Manage accounts") { model.showSettingsInPopover() }
                }
                .padding(8)
            }
            if model.isPopoverVisible && !services.isEmpty {
                UpcomingRefillsView(services: services)
            }
            ForEach(services, id: \.accountID) { status in
                ServiceSectionView(status: status)
                    .id(status.accountID.uuidString)
            }
        }
        .scrollTargetLayout()
    }

}

struct ServiceSectionView: View {
    @EnvironmentObject private var model: AppModel

    let status: ServiceStatus

    private let columns = Array(
        repeating: GridItem(.flexible(), spacing: 8),
        count: 3
    )

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                ProviderLogoView(service: status.service)
                Text(status.accountName)
                    .font(.headline)
                    .lineLimit(1)
                    .help(status.accountName)

                StateBadgeView(status: status.monitoring.loginRequired && !isRefreshing ? .authRequired : status.connectionStatus,
                               notice: status.capacityNotice, atRisk: forecast != nil)
                    .fixedSize()

                Spacer()

                Button {
                    refreshOrConnect()
                } label: {
                    ZStack {
                        Image(systemName: status.needsLogin ? "person.crop.circle.badge.plus" : "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                            .opacity(isRefreshing ? 0 : 1)
                        if isRefreshing {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                    .frame(width: 24, height: 24)
                }
                .buttonStyle(.bordered)
                .disabled(isRefreshing)
                .clipShape(Circle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(status.needsLogin ? "Connect \(status.accountName)" : "Refresh \(status.accountName)")
                .accessibilityValue(isRefreshing ? "Refreshing" : "")
                .help(status.needsLogin ? "Connect" : "Refresh")
            }

            HStack(spacing: 6) {
                Text(model.stateDescription(for: status))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(model.stateDescription(for: status))
                if status.needsLogin && !isRefreshing {
                    Button(status.snapshot == nil ? "Connect" : "Reconnect") { refreshOrConnect() }
                        .buttonStyle(.link).font(.caption2)
                } else if status.monitoring.failures > 0 && !isRefreshing && model.isPopoverVisible {
                    StatusLink(service: status.service)
                } else if let forecast {
                    Text(forecast).font(.caption2.weight(.medium)).foregroundStyle(.orange).lineLimit(1)
                        .layoutPriority(1)
                        .help("Estimate based on recent usage in this window. It may change.")
                }
            }

            if let snapshot = status.snapshot, !visibleMetrics(from: snapshot).isEmpty {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                    ForEach(visibleMetrics(from: snapshot)) { metric in
                        MetricCardView(metric: metric, capturedAt: snapshot.capturedAt, isCurrent: status.connectionStatus == .healthy)
                    }
                }
            } else if status.snapshot?.quotaAvailability == .notReported {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No usage limits reported")
                        .font(.subheadline.weight(.medium))
                    Text("Claude returned no quota values for this account. You can refresh again later.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No snapshot available yet")
                        .font(.subheadline.weight(.medium))
                    Text("Sign in, then refresh.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
            }
            if let snapshot = status.snapshot, status.service.supportsResetGrants,
               status.service == .chatGPT || snapshot.bankedResets != nil {
                BankedResetsView(reminders: model.resetReminders, accountID: status.accountID,
                                 service: status.service, inventory: snapshot.bankedResets,
                                 snapshotDate: snapshot.capturedAt, isCurrent: status.connectionStatus == .healthy) {
                    model.openLogin(accountID: status.accountID)
                }
            }
        }
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private var isRefreshing: Bool {
        if case .refreshing = status.refreshState { return true }
        return false
    }

    private var forecast: String? {
        status.connectionStatus == .healthy ? status.monitoring.warning(at: Date()) : nil
    }

    private func refreshOrConnect() {
        if status.needsLogin {
            model.openLogin(accountID: status.accountID)
        } else {
            model.refresh(status.accountID, trigger: .manual)
        }
    }

    private func visibleMetrics(from snapshot: ServiceSnapshot) -> [UsageMetric] {
        var metrics = snapshot.metrics.filter { metric in
            guard metric.key != "credits-remaining" else {
                return false
            }

            if metric.key == "spark-weekly-limit" {
                return false
            }

            guard model.showUsageDetails || snapshot.service != .claude else {
                return !["extra-usage-spend", "monthly-spend-limit", "current-balance"].contains(metric.key)
            }

            return true
        }

        guard snapshot.service == .claude,
              let limitIndex = metrics.firstIndex(where: { $0.key == "monthly-spend-limit" }),
              let balanceIndex = metrics.firstIndex(where: { $0.key == "current-balance" }) else {
            return metrics
        }

        let limit = metrics[limitIndex]
        let balance = metrics[balanceIndex]
        let combined = UsageMetric(
            key: "monthly-limit-balance",
            title: "Monthly limit / Balance",
            valueText: "\(compactMoneyText(limit.valueText)) / \(compactMoneyText(balance.valueText))",
            subtitle: nil,
            progress: nil,
            style: .stat
        )

        metrics[limitIndex] = combined
        metrics.remove(at: balanceIndex)
        return metrics
    }

    private func compactMoneyText(_ value: String) -> String {
        var compact = value
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: "€", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if compact.hasSuffix(".00") || compact.hasSuffix(",00") {
            compact.removeLast(3)
        }

        return compact.isEmpty ? value : compact
    }
}

extension CapacityNotice {
    var displayColor: Color {
        switch self {
        case .unavailable: return .secondary
        case .low: return .orange
        case .exhausted: return .red
        }
    }
}

private struct StateBadgeView: View {
    let status: ServiceConnectionStatus
    let notice: CapacityNotice?
    let atRisk: Bool

    var body: some View {
        Text(label)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.12), in: Capsule())
    }

    private var label: String {
        switch status {
        case .healthy:
            return notice?.label ?? (atRisk ? "Pace warning" : "Healthy")
        case .refreshing:
            return "Refreshing"
        case .stale:
            return "Stale"
        case .authRequired:
            return "Auth Required"
        case .error:
            return "Error"
        }
    }

    private var color: Color {
        switch status {
        case .healthy:
            return notice?.displayColor ?? (atRisk ? .orange : .green)
        case .refreshing:
            return .blue
        case .stale:
            return .orange
        case .authRequired:
            return .yellow
        case .error:
            return .red
        }
    }
}

private struct MetricCardView: View {
    let metric: UsageMetric
    let capturedAt: Date
    let isCurrent: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(displayTitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            Text(displayValueText)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)

            if metric.style == .progress, let progress = availableProgress {
                ProgressTrack(progress: progress, tint: tintColor)
            }

            if let subtitle = metric.resetLabel(capturedAt: capturedAt) {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .help(metric.subtitle ?? subtitle)
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .topLeading)
    }

    private var displayTitle: String {
        switch metric.key {
        case "five-hour-limit":
            return "5 hour"
        case "weekly-limit":
            return metric.title == "Shared weekly" ? metric.title : "Weekly"
        case "spark-five-hour-limit":
            return "Codex 5 hour"
        case "spark-weekly-limit":
            return "Codex weekly"
        case "credits-remaining":
            return "Credits"
        case "current-session":
            return "Session"
        case "rolling-usage":
            return "Rolling"
        case "monthly-usage":
            return "Monthly"
        case "weekly-usage":
            return "Weekly"
        case "weekly-all-models":
            return "All models"
        case "weekly-sonnet":
            return "Sonnet"
        case "claude-design":
            return "Design"
        case "extra-usage-spend":
            return "Extra usage"
        case "monthly-limit-balance":
            return "Monthly limit / Balance"
        case "monthly-spend-limit":
            return "Monthly limit"
        case "current-balance":
            return "Balance"
        default:
            return metric.title
        }
    }

    private var tintColor: Color {
        guard isCurrent else { return .secondary }
        guard let progress = availableProgress else {
            return .blue
        }

        if progress >= 0.75 {
            return Color(nsColor: .systemGreen)
        }
        if progress >= 0.5 {
            return Color(nsColor: .systemMint)
        }
        if progress >= 0.25 {
            return Color(nsColor: .systemOrange)
        }
        return Color(nsColor: .systemRed)
    }

    private var availableProgress: Double? {
        guard let progress = metric.progress else {
            return nil
        }

        let clamped = max(0, min(progress, 1))
        if isUsedMetric {
            return 1 - clamped
        }

        return clamped
    }

    private var displayValueText: String {
        guard isUsedPercentageMetric, let progress = metric.progress else {
            return metric.valueText
        }

        let remaining = max(0, min(1, 1 - progress))
        return "\(Int((remaining * 100).rounded()))% remaining"
    }

    private var isUsedPercentageMetric: Bool {
        metric.valueText.contains("%") && isUsedMetric
    }

    private var isUsedMetric: Bool {
        metric.valueText.localizedCaseInsensitiveContains("used")
            || metric.valueText.localizedCaseInsensitiveContains("spent")
            || metric.valueText.localizedCaseInsensitiveContains("genutzt")
            || metric.valueText.localizedCaseInsensitiveContains("verwendet")
            || metric.valueText.localizedCaseInsensitiveContains("verbraucht")
            || metric.valueText.localizedCaseInsensitiveContains("ausgegeben")
    }

}

private struct ProgressTrack: View {
    let progress: Double
    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            let clamped = max(0, min(progress, 1))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.black.opacity(0.08))

                Capsule()
                    .fill(tint)
                    .frame(width: max(8, proxy.size.width * clamped))
            }
        }
        .frame(height: 10)
    }
}
