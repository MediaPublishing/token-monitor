import SwiftUI
import TokenMonitorCore
import UserNotifications

@MainActor
final class BalanceNotifier: ObservableObject {
    @Published private(set) var limits = UserDefaults.standard.dictionary(forKey: "balanceThresholds") as? [String: Int] ?? [:]
    @Published private(set) var permissionIssue = false

    func configure(_ value: Int, id: UUID) {
        guard LowBalanceAlerts.choices.contains(value) else { return }
        clear(id)
        guard value > 0 else { return }
        limits[id.uuidString] = value
        UserDefaults.standard.set(limits, forKey: "balanceThresholds")
        Task {
            let center = UNUserNotificationCenter.current()
            let allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) == true
            permissionIssue = !allowed
        }
    }

    func clear(_ id: UUID) {
        limits[id.uuidString] = nil
        UserDefaults.standard.set(limits, forKey: "balanceThresholds")
        UserDefaults.standard.removeObject(forKey: "balanceSent." + id.uuidString)
    }

    func observe(_ snapshot: ServiceSnapshot, id: UUID) {
        guard let threshold = limits[id.uuidString], abs(snapshot.capturedAt.timeIntervalSinceNow) < 90 else { return }
        let key = "balanceSent." + id.uuidString
        var state = LowBalanceAlerts(notified: Set(UserDefaults.standard.stringArray(forKey: key) ?? []))
        let previous = state.notified
        let warnings = state.observe(snapshot, threshold: threshold)
        guard previous != state.notified else { return }
        if warnings.isEmpty {
            UserDefaults.standard.set(Array(state.notified), forKey: key)
            return
        }
        Task {
            // Older SDKs isolate UNNotificationSettings to the callback.
            // Only the permission decision needs to cross back to the main actor.
            let allowed: Bool = await withCheckedContinuation { continuation in
                UNUserNotificationCenter.current().getNotificationSettings { settings in
                    let status = settings.authorizationStatus
                    continuation.resume(returning: status == .authorized || status == .provisional)
                }
            }
            guard limits[id.uuidString] == threshold else { return }
            guard allowed else {
                permissionIssue = true
                return
            }
            let content = UNMutableNotificationContent()
            content.title = snapshot.service.displayName + " · Low capacity"
            content.body = warnings.joined(separator: ", ") + " remaining"
            do {
                try await UNUserNotificationCenter.current().add(
                    UNNotificationRequest(identifier: "low." + id.uuidString, content: content, trigger: nil)
                )
                if limits[id.uuidString] == threshold {
                    UserDefaults.standard.set(Array(state.notified), forKey: key)
                }
                permissionIssue = false
            } catch {
                permissionIssue = true
            }
        }
    }
}

struct BalanceMenu: View {
    @ObservedObject var notifier: BalanceNotifier
    let id: UUID
    let openSettings: () -> Void

    var body: some View {
        Picker("Alert at remaining", selection: Binding(
            get: { notifier.limits[id.uuidString] ?? 0 },
            set: { notifier.configure($0, id: id) }
        )) {
            ForEach(LowBalanceAlerts.choices, id: \.self) { percent in
                Text(percent == 0 ? "Off" : "\(percent)%").tag(percent)
            }
        }
        .pickerStyle(.menu)
        if notifier.permissionIssue && notifier.limits[id.uuidString] != nil {
            Button("Allow notifications in macOS…", action: openSettings)
        }
    }
}

// Public status only. No cookies, login, redirects, account data or response text.
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

@MainActor
final class StatusLookup {
    static let shared = StatusLookup()
    private var cache: [ServiceKind: (Date, ProviderIndicator?)] = [:]
    private var pending: [ServiceKind: Task<ProviderIndicator?, Never>] = [:]

    func check(_ service: ServiceKind) async -> ProviderIndicator? {
        guard let url = service.publicIndicatorURL else { return nil }
        if let (time, result) = cache[service], Date().timeIntervalSince(time) < 300 { return result }
        if let request = pending[service] { return await request.value }
        let task = Task<ProviderIndicator?, Never> {
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.urlCache = nil
            config.timeoutIntervalForResource = 6
            let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            do {
                let (bytes, response) = try await session.bytes(from: url)
                guard response.url == url, (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
                var data = Data()
                for try await byte in bytes {
                    guard data.count < 16384 else { return nil }
                    data.append(byte)
                }
                return ProviderIndicator.decode(data)
            } catch { return nil }
        }
        pending[service] = task
        let result = await task.value
        cache[service] = (Date(), result)
        pending[service] = nil
        return result
    }
}

struct StatusLink: View {
    let service: ServiceKind
    @State private var indicator: ProviderIndicator?
    var body: some View {
        Link(indicator?.description ?? "Provider status", destination: service.publicStatusURL)
            .font(.caption2)
            .fixedSize()
            .help("Official service status. A general incident may not affect this account.")
            .task(id: service) { indicator = await StatusLookup.shared.check(service) }
    }
}

struct WhatsNewButton: View {
    @State private var expanded = false
    @AppStorage("readWhatsNew") private var seen = ""
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.59"
    var body: some View {
        Button("What’s new?") { expanded = true }
            .controlSize(.small)
            .popover(isPresented: $expanded, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("What’s new in \(Self.version)").font(.headline)
                    Label("Expand Upcoming resets to compare visible accounts in local time. ≈ marks a countdown estimate.", systemImage: "clock")
                    Label("Refresh other accounts while one is still loading or signing in.", systemImage: "arrow.clockwise")
                    Label("ChatGPT has more time to load. Grey readings show when they were saved.", systemImage: "hourglass")
                    Label("Disconnected accounts stay disconnected when the app restores older usage data.", systemImage: "person.crop.circle")
                    HStack {
                        Spacer()
                        Button("Done") { expanded = false }
                    }
                }
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .padding(14)
                .frame(width: 326)
                .onDisappear { seen = Self.version }
            }
    }
}
