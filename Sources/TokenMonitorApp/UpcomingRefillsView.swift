import SwiftUI
import TokenMonitorCore

struct UpcomingRefillsView: View {
    let services: [ServiceStatus]
    @State private var expanded = false

    var body: some View {
        TimelineView(.everyMinute) { _ in
            // A manual refresh may have completed after the last clock tick.
            let items = CapacityRefill.upcoming(for: services, at: Date())
            if let first = items.first {
                DisclosureGroup(isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(items) { item in
                            row(item)
                        }
                        Text("Local time · ≈ estimated from a countdown")
                            .foregroundStyle(.secondary)
                            .font(.caption2)
                    }
                    .padding(.vertical, 6)
                } label: {
                    HStack {
                        Label("Upcoming resets (\(items.count))", systemImage: "clock")
                            .font(.caption.weight(.semibold))
                        Spacer()
                        if !expanded { resetTime(first) }
                    }
                    .contentShape(Rectangle())
                }
                .font(.caption)
                .padding(8)
            }
        }
    }

    private func row(_ item: CapacityRefill) -> some View {
        HStack(spacing: 6) {
            ProviderLogoView(service: item.service)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.accountName).lineLimit(1)
                Text("\(item.window.rawValue) · \(item.remaining.formatted(.percent.precision(.fractionLength(0...1)))) left")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            resetTime(item)
        }
        .help("\(item.service.displayName) · \(item.accountName)")
        .accessibilityElement(children: .combine)
    }

    private func resetTime(_ item: CapacityRefill) -> some View {
        let time = item.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
        return Text(item.estimated ? "≈ \(time)" : time)
            .monospacedDigit()
            .fixedSize()
            .accessibilityLabel(item.estimated ? "Estimated reset \(time)" : "Reset \(time)")
    }
}
