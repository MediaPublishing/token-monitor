import Foundation
import TokenMonitorCore
import WebKit

@MainActor
final class SessionCoordinator {
    private var controllers: [UUID: ServiceSessionController] = [:]
    #if !MAS_BUILD
    // Antigravity is read with `agy usage --json`, not from a web page.
    private var localReaders: [UUID: AntigravityUsageReader] = [:]
    #endif

    init(diagnosticsStore: DiagnosticsStore, accounts: [MonitoredAccount]) {
        for account in accounts {
            add(account, diagnosticsStore: diagnosticsStore)
        }
    }

    private static func makeController(for account: MonitoredAccount, diagnosticsStore: DiagnosticsStore) -> ServiceSessionController {
        let isolated = !account.isPrimary || account.service.isUsageDashboard
        let dataStore = isolated ? WKWebsiteDataStore(forIdentifier: account.id) : WKWebsiteDataStore.default()
        return ServiceSessionController(service: account.service, diagnosticsStore: diagnosticsStore,
                                        lastSnapshot: account.snapshot, dataStore: dataStore,
                                        isolatedAccount: isolated, accountID: account.id)
    }

    func add(_ account: MonitoredAccount, diagnosticsStore: DiagnosticsStore) {
        guard !account.service.readsLocalCommand else {
            #if !MAS_BUILD
            localReaders[account.id] = AntigravityUsageReader()
            #endif
            return
        }
        controllers[account.id] = Self.makeController(for: account, diagnosticsStore: diagnosticsStore)
    }

    func remove(_ accountID: UUID) async {
        #if !MAS_BUILD
        localReaders.removeValue(forKey: accountID)?.cancel()
        #endif
        await controllers[accountID]?.clearSession()
        controllers[accountID] = nil
    }

    func refresh(accountID: UUID) async throws -> ServiceSnapshot {
        #if !MAS_BUILD
        if let reader = localReaders[accountID] {
            return try await reader.read()
        }
        #endif
        guard let controller = controllers[accountID] else {
            throw SessionControllerError.controllerMissing(accountID.uuidString)
        }

        return try await controller.refresh()
    }

    func cancelRefresh(service: ServiceKind) {
        cancelRefresh(accountID: service.dataStoreIdentifier)
    }

    func cancelRefresh(accountID: UUID) {
        #if !MAS_BUILD
        localReaders[accountID]?.cancel()
        #endif
        controllers[accountID]?.cancelRefresh()
    }

    func showLoginWindow(
        for accountID: UUID,
        replacingExistingSession: Bool = false,
        onAuthenticated: @escaping @MainActor () -> Void,
        onDismissed: @escaping @MainActor () -> Void
    ) {
        #if !MAS_BUILD
        if localReaders[accountID] != nil {
            // agy keeps its own sign-in. Connecting reads the limits once.
            onAuthenticated()
            return
        }
        #endif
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
