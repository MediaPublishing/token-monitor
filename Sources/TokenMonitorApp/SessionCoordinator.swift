import Foundation
import TokenMonitorCore
import WebKit

@MainActor
final class SessionCoordinator {
    private var controllers: [UUID: ServiceSessionController]
    var onClaudeOrganizationsDiscovered: (@MainActor (UUID, [ClaudeOrganization]) -> Void)?

    init(diagnosticsStore: DiagnosticsStore, accounts: [MonitoredAccount]) {
        controllers = Dictionary(uniqueKeysWithValues: accounts.map { account in
            (account.id, Self.makeController(for: account, diagnosticsStore: diagnosticsStore))
        })
        for account in accounts { observeOrganizations(for: account.id) }
    }

    private static func makeController(for account: MonitoredAccount, diagnosticsStore: DiagnosticsStore) -> ServiceSessionController {
        let isolated = !account.isPrimary || account.service.isUsageDashboard
        let dataStore = isolated ? WKWebsiteDataStore(forIdentifier: account.id) : WKWebsiteDataStore.default()
        return ServiceSessionController(service: account.service, diagnosticsStore: diagnosticsStore,
                                        lastSnapshot: account.snapshot, dataStore: dataStore,
                                        isolatedAccount: isolated, accountID: account.id,
                                        claudeOrganizationID: account.claudeOrganizationID)
    }

    func add(_ account: MonitoredAccount, diagnosticsStore: DiagnosticsStore) {
        controllers[account.id] = Self.makeController(for: account, diagnosticsStore: diagnosticsStore)
        observeOrganizations(for: account.id)
    }

    private func observeOrganizations(for accountID: UUID) {
        controllers[accountID]?.onClaudeOrganizationsDiscovered = { [weak self] organizations in
            self?.onClaudeOrganizationsDiscovered?(accountID, organizations)
        }
    }

    func setClaudeOrganizationID(_ id: String?, for accountID: UUID) {
        controllers[accountID]?.setClaudeOrganizationID(id)
    }

    func remove(_ accountID: UUID) async {
        await controllers[accountID]?.clearSession()
        controllers[accountID] = nil
    }

    func refresh(accountID: UUID) async throws -> ServiceSnapshot {
        guard let controller = controllers[accountID] else {
            throw SessionControllerError.controllerMissing(accountID.uuidString)
        }

        return try await controller.refresh()
    }

    func cancelRefresh(service: ServiceKind) {
        cancelRefresh(accountID: service.dataStoreIdentifier)
    }

    func cancelRefresh(accountID: UUID) {
        controllers[accountID]?.cancelRefresh()
    }

    func showLoginWindow(
        for accountID: UUID,
        replacingExistingSession: Bool = false,
        onAuthenticated: @escaping @MainActor () -> Void,
        onDismissed: @escaping @MainActor () -> Void
    ) {
        controllers[accountID]?.showLoginWindow(
            replacingExistingSession: replacingExistingSession,
            onAuthenticated: onAuthenticated,
            onDismissed: onDismissed
        )
    }

    func clearSession(for service: ServiceKind) async {
        await controllers[service.dataStoreIdentifier]?.clearSession()
    }

    func clearSession(for accountID: UUID) async {
        await controllers[accountID]?.clearSession()
    }
}
