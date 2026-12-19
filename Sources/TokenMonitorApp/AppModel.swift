import AppKit
import Combine
import Foundation
import ServiceManagement
import TokenMonitorCore

enum PopoverScreen: Hashable, Sendable {
    case dashboard
    case analytics
    case settings
}

enum StatusMenuLimitDisplay: String, CaseIterable, Identifiable {
    case session
    case total
    case both

    var id: String { rawValue }

    var title: String {
        switch self {
        case .session:
            return "Session"
        case .total:
            return "Total"
        case .both:
            return "Both"
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    private enum Keys {
        static let launchAtLoginEnabled = "launchAtLoginEnabled"
        static let debugModeEnabled = "debugModeEnabled"
        static let statusMenuUsesColor = "statusMenuUsesColor"
        static let statusMenuShowsPercentages = "statusMenuShowsPercentages"
        static let statusMenuLimitDisplay = "statusMenuLimitDisplay"
        static let statusMenuAccountArrangement = "statusMenuAccountArrangement"
        static let showUsageDetails = "showUsageDetails"
        static let openCodeGoEnabled = "openCodeGoEnabled"
        static let menuBarAccountIDs = "menuBarAccountIDs"
        static let menuBarSelectionIDs = "menuBarSelectionIDs"
        static let hiddenAccountIDs = "hiddenAccountIDs"
    }

    @Published private(set) var dashboardState: DashboardState
    @Published private(set) var accounts: [MonitoredAccount]
    @Published private(set) var menuBarAccountSelection: MenuBarAccountSelection
    @Published private(set) var hiddenAccountIDs: Set<UUID>
    @Published private(set) var popoverScreen: PopoverScreen = .dashboard
    @Published private(set) var isPopoverVisible = false
    @Published var popoverMaximumHeight: CGFloat = 760
    @Published private(set) var launchAtLoginEnabled: Bool
    @Published private(set) var automaticallyChecksForUpdates: Bool
    @Published private(set) var debugModeEnabled: Bool
    @Published private(set) var savingPerformanceReport = false
    @Published private(set) var performanceReportStatus = "Older reports may contain private text."
    @Published private(set) var statusMenuUsesColor: Bool
    @Published private(set) var statusMenuShowsPercentages: Bool
    @Published private(set) var statusMenuLimitDisplay: StatusMenuLimitDisplay
    @Published private(set) var statusMenuAccountArrangement: MenuBarAccountArrangement
    @Published private(set) var showUsageDetails: Bool
    @Published private(set) var openCodeGoEnabled: Bool

    let snapshotDirectoryURL: URL
    let diagnosticsDirectoryURL: URL
    let resetReminders = ResetReminderController()
    let balanceAlerts = BalanceNotifier()
    let analytics: ProjectAnalyticsModel

    private let snapshotStore: SnapshotPersisting
    private let accountStore: AccountPersisting
    private let canPersistAccounts: Bool
    private let diagnosticsStore: DiagnosticsStore
    private let sessionCoordinator: SessionCoordinator
    private let updateController: AppUpdateController
    private var refreshTasks: [UUID: Task<Void, Never>] = [:]
    private var pendingForcedRefreshes: [UUID: RefreshTrigger] = [:]
    private var backgroundRefreshTimer: Timer?
    private var resetChecks: [UUID: Timer] = [:]

    init(
        snapshotStore: SnapshotPersisting = FileSnapshotStore(),
        accountStore: AccountPersisting = FileAccountStore(),
        updateController: AppUpdateController = .shared,
        analytics: ProjectAnalyticsModel = ProjectAnalyticsModel()
    ) {
        self.snapshotStore = snapshotStore
        self.analytics = analytics
        self.accountStore = accountStore
        self.updateController = updateController
        UserDefaults.standard.register(defaults: [
            Keys.launchAtLoginEnabled: true,
            Keys.debugModeEnabled: false,
            Keys.statusMenuUsesColor: true,
            Keys.statusMenuShowsPercentages: false,
            Keys.statusMenuLimitDisplay: StatusMenuLimitDisplay.total.rawValue,
            Keys.statusMenuAccountArrangement: MenuBarAccountArrangement.compact.rawValue,
            Keys.showUsageDetails: false,
            Keys.openCodeGoEnabled: false
        ])
        launchAtLoginEnabled = UserDefaults.standard.bool(forKey: Keys.launchAtLoginEnabled)
        let initialDebugModeEnabled = UserDefaults.standard.bool(forKey: Keys.debugModeEnabled)
        debugModeEnabled = initialDebugModeEnabled
        statusMenuUsesColor = UserDefaults.standard.bool(forKey: Keys.statusMenuUsesColor)
        statusMenuShowsPercentages = UserDefaults.standard.bool(forKey: Keys.statusMenuShowsPercentages)
        statusMenuLimitDisplay = StatusMenuLimitDisplay(
            rawValue: UserDefaults.standard.string(forKey: Keys.statusMenuLimitDisplay) ?? ""
        ) ?? .total
        statusMenuAccountArrangement = MenuBarAccountArrangement(
            persistedValue: UserDefaults.standard.string(forKey: Keys.statusMenuAccountArrangement)
        )
        showUsageDetails = UserDefaults.standard.bool(forKey: Keys.showUsageDetails)
        openCodeGoEnabled = UserDefaults.standard.bool(forKey: Keys.openCodeGoEnabled)
        hiddenAccountIDs = Set((UserDefaults.standard.stringArray(forKey: Keys.hiddenAccountIDs) ?? [])
            .compactMap(UUID.init(uuidString:)))
        menuBarAccountSelection = MenuBarAccountSelection(
            accountIDs: UserDefaults.standard.dictionary(forKey: Keys.menuBarSelectionIDs) as? [String: [String]],
            legacyAccountIDs: UserDefaults.standard.dictionary(forKey: Keys.menuBarAccountIDs) as? [String: String] ?? [:]
        )
        automaticallyChecksForUpdates = updateController.automaticallyChecksForUpdates
        let snapshots = (try? snapshotStore.loadSnapshots()) ?? [:]
        let savedAccounts = try? accountStore.loadAccounts()
        canPersistAccounts = savedAccounts != nil
        let restoredAccounts = AccountMigration.restoring(savedAccounts ?? [], legacySnapshots: snapshots)
        accounts = restoredAccounts
        dashboardState = DashboardState.initial(accounts: restoredAccounts)

        if let fileStore = snapshotStore as? FileSnapshotStore {
            snapshotDirectoryURL = fileStore.directoryURL
        } else {
            snapshotDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/TokenMonitor", isDirectory: true)
        }
        diagnosticsStore = DiagnosticsStore(baseDirectory: snapshotDirectoryURL, isEnabled: initialDebugModeEnabled)
        diagnosticsDirectoryURL = snapshotDirectoryURL.appendingPathComponent("Debug", isDirectory: true)
        sessionCoordinator = SessionCoordinator(diagnosticsStore: diagnosticsStore, accounts: restoredAccounts)
        analytics.performance = diagnosticsStore.performance
        sessionCoordinator.onClaudeOrganizationsDiscovered = { [weak self] accountID, organizations in
            let organizations = ClaudeOrganization.sanitized(organizations)
            guard let self, let index = self.accounts.firstIndex(where: { $0.id == accountID }),
                  self.accounts[index].claudeOrganizations != organizations else { return }
            self.accounts[index].claudeOrganizations = organizations
            self.persistSnapshots()
        }
        if canPersistAccounts {
            do {
                try accountStore.saveAccounts(restoredAccounts)
            } catch {
                NSLog("Failed to initialize account registry: \(error.localizedDescription)")
            }
        } else {
            NSLog("Account registry could not be loaded; leaving its existing file untouched")
        }
    }

    func start() {
        guard backgroundRefreshTimer == nil else {
            return
        }

        syncLaunchAtLoginRegistration()
        resetReminders.start()
        for account in accounts where account.service.supportsResetGrants {
            resetReminders.update(account.snapshot?.bankedResets, accountID: account.id, accountName: account.name)
            planResetCheck(account.id)
        }
        updateController.start()

        backgroundRefreshTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAll(trigger: .background)
            }
        }

        refreshAll(trigger: .launch)
    }

    func setAutomaticResets(_ enabled: Bool) {
        ResetAutomation.shared.setEnabled(enabled)
        for account in accounts where account.service.supportsResetGrants {
            planResetCheck(account.id)
            if enabled, dashboardState.account(account.id)?.snapshot != nil {
                refresh(account.id, trigger: .background, force: true)
            }
        }
    }

    private func planResetCheck(_ id: UUID) {
        resetChecks.removeValue(forKey: id)?.invalidate()
        guard ResetAutomation.shared.enabled,
              let inventory = dashboardState.account(id)?.snapshot?.bankedResets,
              let date = ResetRedemption.nextCheck(inventory, now: Date()) else { return }
        // A timer only requests a fresh read. Cached values can never authorize a click.
        let timer = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, ResetAutomation.shared.enabled else { return }
                self.planResetCheck(id)
                self.refresh(id, trigger: .background, force: true)
            }
        }
        resetChecks[id] = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func didOpenPopover() {
        isPopoverVisible = true
        popoverScreen = .dashboard
    }

    func didClosePopover() {
        isPopoverVisible = false
        popoverScreen = .dashboard
    }

    func showSettingsInPopover() {
        popoverScreen = .settings
    }

    func showDashboardInPopover() {
        popoverScreen = .dashboard
    }

    func showAnalyticsInPopover() {
        guard analytics.enabled else { return }
        popoverScreen = .analytics
        analytics.refreshIfNeeded()
    }

    func setProjectAnalyticsEnabled(_ enabled: Bool) {
        analytics.setEnabled(enabled)
        if !enabled, popoverScreen == .analytics { popoverScreen = .dashboard }
    }

    var manualRefreshTargets: [ServiceStatus] {
        let candidates = popoverScreen == .dashboard
            ? dashboardServices
            : enabledAccounts.compactMap { dashboardState.account($0.id) }
        return candidates.filter(\.canRefreshFromToolbar)
    }

    func refreshAll(trigger: RefreshTrigger) {
        if trigger == .manual {
            for status in manualRefreshTargets { refresh(status.accountID, trigger: .manual) }
            return
        }
        for account in enabledAccounts {
            let status = dashboardState.account(account.id)
            if trigger == .background {
                if let deadline = status?.monitoring.retryAfter, deadline > Date() { continue }
                if let last = status?.lastSuccessfulRefresh, Date().timeIntervalSince(last) < 240 { continue }
            }
            refresh(account.id, trigger: trigger)
        }
    }

    func isAccountVisible(_ id: UUID) -> Bool {
        !hiddenAccountIDs.contains(id)
    }

    // Visibility is a display filter. Keep refresh, reminders and the saved bar order independent.
    func setAccountVisible(_ id: UUID, _ visible: Bool) {
        guard accounts.contains(where: { $0.id == id }), isAccountVisible(id) != visible else { return }
        if visible { hiddenAccountIDs.remove(id) } else { hiddenAccountIDs.insert(id) }
        UserDefaults.standard.set(hiddenAccountIDs.map(\.uuidString).sorted(), forKey: Keys.hiddenAccountIDs)
    }

    func canShowInDashboard(_ status: ServiceStatus) -> Bool {
        if status.service.isUsageDashboard { return status.snapshot != nil }
        if status.service == .openCodeGo { return openCodeGoEnabled && (status.snapshot != nil || !status.isPrimary) }
        return true
    }

    var dashboardServices: [ServiceStatus] {
        let order: [ServiceKind] = [.chatGPT, .claude, .gemini, .grok, .openCodeGo]
        return order.flatMap { service in
            dashboardState.services.filter { status in
                status.service == service && isAccountVisible(status.accountID) && canShowInDashboard(status)
            }
        }
    }

    func providerSettingsServices(for service: ServiceKind) -> [ServiceStatus] {
        dashboardState.services.filter { $0.service == service }
    }

    var statusMenuServices: [ServiceKind] {
        var services: [ServiceKind] = [.chatGPT, .claude]
        services += [ServiceKind.gemini, .grok].filter { service in
            dashboardState.services.contains { $0.service == service && $0.snapshot != nil }
        }
        if openCodeGoEnabled {
            services.append(.openCodeGo)
        }
        return services
    }

    var isRefreshing: Bool {
        dashboardState.services.contains {
            if case .refreshing = $0.refreshState {
                return popoverScreen != .dashboard || isAccountVisible($0.accountID)
            }
            return false
        }
    }

    func refresh(_ service: ServiceKind, trigger: RefreshTrigger, force: Bool = false) {
        refresh(service.dataStoreIdentifier, trigger: trigger, force: force)
    }

    func refresh(_ accountID: UUID, trigger: RefreshTrigger, force: Bool = false) {
        guard let status = dashboardState.account(accountID) else { return }
        let service = status.service
        guard service != .openCodeGo || openCodeGoEnabled else {
            return
        }

        // Interactive login owns the browser until its authenticated callback.
        if shouldSkipAutomaticRefresh(for: accountID, trigger: trigger) { return }
        if refreshTasks[accountID] != nil {
            if force {
                pendingForcedRefreshes[accountID] = trigger
            }
            return
        }

        DashboardReducer.reduce(&dashboardState, event: .account(accountID, .refreshStarted(trigger: trigger)))

        let task = Task { [weak self] in
            guard let self else {
                return
            }

            defer {
                Task { @MainActor in
                    self.refreshTasks[accountID] = nil
                    if let pendingTrigger = self.pendingForcedRefreshes.removeValue(forKey: accountID) {
                        self.refresh(accountID, trigger: pendingTrigger)
                    }
                }
            }

            do {
                let snapshot = try await sessionCoordinator.refresh(accountID: accountID)
                try Task.checkCancellation()
                guard snapshot.service == service else {
                    throw UsageParseError.unsupportedLayout("Unexpected provider data")
                }
                await MainActor.run {
                    DashboardReducer.reduce(
                        &self.dashboardState,
                        event: .account(accountID, .refreshSucceeded(snapshot,
                            preserveBankedResets: service != .claude || self.accounts.first(where: { $0.id == accountID })?.claudeOrganizationID == nil))
                    )
                    self.persistSnapshots()
                    self.balanceAlerts.observe(snapshot, id: accountID)
                    if service.supportsResetGrants {
                        self.resetReminders.update(snapshot.bankedResets, accountID: accountID, accountName: status.accountName)
                        self.planResetCheck(accountID)
                        if ResetAutomation.shared.needsVerification(accountID) {
                            self.pendingForcedRefreshes[accountID] = .background
                        }
                    }
                }
            } catch let parseError as UsageParseError {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.applyParseError(parseError, for: accountID)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    DashboardReducer.reduce(
                        &self.dashboardState,
                        event: .account(accountID, .refreshFailed(message: self.userVisibleMessage(for: error)))
                    )
                }
            }
        }

        refreshTasks[accountID] = task
    }

    func openLogin(for service: ServiceKind, replacingExistingSession: Bool = false) {
        openLogin(accountID: service.dataStoreIdentifier, replacingExistingSession: replacingExistingSession)
    }

    func openLogin(accountID: UUID, replacingExistingSession: Bool = false) {
        guard let account = accounts.first(where: { $0.id == accountID }) else { return }
        let needsLogin = dashboardState.account(accountID)?.needsLogin == true || replacingExistingSession
        let service = account.service
        // Connecting an optional provider also opts it into refreshes and the menu.
        if service == .openCodeGo && !openCodeGoEnabled {
            setOpenCodeGoEnabledWithoutRefreshing(true)
        }
        pendingForcedRefreshes[accountID] = nil
        refreshTasks[accountID]?.cancel()
        sessionCoordinator.cancelRefresh(accountID: accountID)

        if replacingExistingSession {
            forgetClaudeOrganizations(for: accountID)
            balanceAlerts.clear(accountID)
            resetChecks.removeValue(forKey: accountID)?.invalidate()
            if service.supportsResetGrants { resetReminders.disconnect(accountID: accountID) }
            DashboardReducer.reduce(
                &dashboardState,
                event: .account(accountID, .disconnected(message: "Connect account"))
            )
            persistSnapshots()
        }

        DashboardReducer.reduce(&dashboardState, event: .account(accountID, .refreshStarted(trigger: .login)))
        sessionCoordinator.showLoginWindow(
            for: accountID,
            replacingExistingSession: replacingExistingSession,
            onAuthenticated: { [weak self] in
                self?.refresh(accountID, trigger: .login, force: true)
            },
            onDismissed: { [weak self] in
                guard let self else {
                    return
                }
                if case .refreshing(trigger: .login) = self.dashboardState.account(accountID)?.refreshState {
                    DashboardReducer.reduce(
                        &self.dashboardState,
                        event: .account(accountID, needsLogin ? .authRequired(message: "Sign in to continue") :
                            .refreshFailed(message: "Reconnect window closed before a successful refresh"))
                    )
                }
            }
        )
    }

    func switchAccount(for service: ServiceKind) {
        openLogin(for: service, replacingExistingSession: true)
    }

    func disconnect(_ service: ServiceKind) {
        disconnect(accountID: service.dataStoreIdentifier)
    }

    func disconnect(accountID: UUID) {
        guard let account = accounts.first(where: { $0.id == accountID }) else { return }
        balanceAlerts.clear(accountID)
        let service = account.service
        resetChecks.removeValue(forKey: accountID)?.invalidate()
        if service.supportsResetGrants { resetReminders.disconnect(accountID: accountID) }
        pendingForcedRefreshes[accountID] = nil
        refreshTasks[accountID]?.cancel()
        sessionCoordinator.cancelRefresh(accountID: accountID)
        forgetClaudeOrganizations(for: accountID)

        Task { @MainActor [weak self] in
            guard let self else {
                return
            }

            await self.sessionCoordinator.clearSession(for: accountID)
            if service == .openCodeGo && self.accounts.filter({ $0.service == .openCodeGo }).count == 1 {
                self.setOpenCodeGoEnabledWithoutRefreshing(false)
            }
            DashboardReducer.reduce(
                &self.dashboardState,
                event: .account(accountID, .disconnected(message: "Connect account"))
            )
            self.persistSnapshots()
        }
    }

    func addAccount(for service: ServiceKind) {
        guard canPersistAccounts else { return }
        let account = MonitoredAccount(id: UUID(), service: service,
                                       name: MonitoredAccount.nextName(for: service, in: accounts), isPrimary: false)
        accounts.append(account)
        dashboardState = DashboardState(services: dashboardState.services + [
            ServiceStatus(service: service, snapshot: nil,
                          refreshState: .authRequired(message: "Connect account"),
                          accountID: account.id, accountName: account.name, isPrimary: false)
        ])
        sessionCoordinator.add(account, diagnosticsStore: diagnosticsStore)
        if service == .openCodeGo { setOpenCodeGoEnabledWithoutRefreshing(true) }
        persistSnapshots()
        openLogin(accountID: account.id)
    }

    func setClaudeOrganization(_ organizationID: String?, for accountID: UUID) {
        guard let index = accounts.firstIndex(where: { $0.id == accountID && $0.service == .claude }),
              accounts[index].claudeOrganizationID != organizationID,
              ClaudeOrganizationChoice.resolve(chosen: organizationID,
                  available: accounts[index].claudeOrganizations ?? []) != .notFound else { return }
        accounts[index].claudeOrganizationID = organizationID
        ResetAutomation.shared.forget(accountID)
        // The old numbers belong to the previous organization; drop them before the new read.
        if let statusIndex = dashboardState.services.firstIndex(where: { $0.accountID == accountID }) {
            dashboardState.services[statusIndex].snapshot = nil
        }
        resetChecks.removeValue(forKey: accountID)?.invalidate()
        resetReminders.disconnect(accountID: accountID)
        persistSnapshots()
        refreshTasks[accountID]?.cancel()
        sessionCoordinator.setClaudeOrganizationID(organizationID, for: accountID)
        refresh(accountID, trigger: .manual, force: true)
    }

    /// Another login can belong to other organizations, so the saved choice and list are dropped.
    private func forgetClaudeOrganizations(for accountID: UUID) {
        guard let index = accounts.firstIndex(where: { $0.id == accountID && $0.service == .claude }),
              accounts[index].claudeOrganizationID != nil || accounts[index].claudeOrganizations != nil else { return }
        accounts[index].claudeOrganizationID = nil
        accounts[index].claudeOrganizations = nil
        sessionCoordinator.setClaudeOrganizationID(nil, for: accountID)
        persistSnapshots()
    }

    func renameAccount(_ accountID: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 40,
              let index = accounts.firstIndex(where: { $0.id == accountID }) else { return }
        accounts[index].name = trimmed
        if let statusIndex = dashboardState.services.firstIndex(where: { $0.accountID == accountID }) {
            dashboardState.services[statusIndex].accountName = trimmed
        }
        persistSnapshots()
    }

    func removeAccount(_ accountID: UUID) {
        guard let account = accounts.first(where: { $0.id == accountID }), !account.isPrimary else { return }
        balanceAlerts.clear(accountID)
        resetChecks.removeValue(forKey: accountID)?.invalidate()
        if account.service.supportsResetGrants { resetReminders.disconnect(accountID: accountID) }
        pendingForcedRefreshes[accountID] = nil
        refreshTasks[accountID]?.cancel()
        sessionCoordinator.cancelRefresh(accountID: accountID)
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.sessionCoordinator.remove(accountID)
            self.setAccountVisible(accountID, true)
            self.accounts.removeAll { $0.id == accountID }
            self.dashboardState.services.removeAll { $0.accountID == accountID }
            var selection = self.menuBarAccountSelection
            selection.reconcile(available: self.accounts)
            self.storeMenuBarSelection(selection)
            if account.service == .openCodeGo && self.accounts.filter({ $0.service == .openCodeGo }).count == 1,
               self.dashboardState.service(.openCodeGo).snapshot == nil {
                self.setOpenCodeGoEnabledWithoutRefreshing(false)
            }
            self.persistSnapshots()
        }
    }

    func menuBarAccountID(for service: ServiceKind) -> UUID {
        menuBarAccounts(for: service).first?.id ?? service.dataStoreIdentifier
    }

    func menuBarAccounts(for service: ServiceKind) -> [MonitoredAccount] {
        menuBarAccountSelection.accounts(for: service, available: accounts)
    }

    var statusMenuAccounts: [ServiceStatus] {
        statusMenuServices.flatMap { service in
            menuBarAccounts(for: service).compactMap { dashboardState.account($0.id) }
        }.filter { status in
            guard isAccountVisible(status.accountID) else { return false }
            guard let snapshot = status.snapshot else { return !status.service.isUsageDashboard }
            switch statusMenuLimitDisplay {
            case .session: return snapshot.observedStatusMenuSessionScore != nil
            case .total: return snapshot.observedStatusMenuTotalScore != nil
            case .both: return snapshot.observedStatusMenuSessionScore != nil || snapshot.observedStatusMenuTotalScore != nil
            }
        }
    }

    var statusMenuAccountLayout: MenuBarAccountLayout {
        MenuBarAccountLayout(accountServices: statusMenuAccounts.map(\.service), arrangement: statusMenuAccountArrangement)
    }

    func menuBarPositionDescription(for accountID: UUID) -> String {
        guard let index = statusMenuAccounts.firstIndex(where: { $0.accountID == accountID }) else {
            return "Not shown in menu bar"
        }
        guard let position = statusMenuAccountLayout.position(at: index) else {
            return "Additional selected account. Open the menu to see all accounts."
        }
        if statusMenuAccountArrangement == .byAccount && statusMenuLimitDisplay == .both {
            let scores = statusMenuScores(for: accountID)
            if scores.session == nil { return "Menu bar: column \(position.column + 1), Total only" }
            if scores.total == nil { return "Menu bar: column \(position.column + 1), Session only" }
            return "Menu bar: column \(position.column + 1), Session above Total"
        }
        return "Menu bar: column \(position.column + 1), row \(position.row + 1)"
    }

    func setMenuBarAccount(_ accountID: UUID, for service: ServiceKind) {
        var selection = menuBarAccountSelection
        guard selection.select(accountID, for: service, available: accounts) else { return }
        storeMenuBarSelection(selection)
    }

    func showMenuBarAccountAlongside(_ accountID: UUID, for service: ServiceKind) {
        var selection = menuBarAccountSelection
        guard selection.showAlongside(accountID, for: service, available: accounts) else { return }
        storeMenuBarSelection(selection)
    }

    func hideMenuBarAccount(_ accountID: UUID, for service: ServiceKind) {
        var selection = menuBarAccountSelection
        guard selection.hide(accountID, for: service, available: accounts) else { return }
        storeMenuBarSelection(selection)
    }

    private func storeMenuBarSelection(_ selection: MenuBarAccountSelection) {
        menuBarAccountSelection = selection
        UserDefaults.standard.set(selection.accountIDs, forKey: Keys.menuBarSelectionIDs)
        // Keep the primary-account preference readable by earlier app versions.
        UserDefaults.standard.set(selection.accountIDs.compactMapValues(\.first), forKey: Keys.menuBarAccountIDs)
    }

    func openUsagePageInDefaultBrowser(for service: ServiceKind) {
        NSWorkspace.shared.open(service.usageURL)
    }

    func quitApplication() {
        NSApp.terminate(nil)
    }

    func setLaunchAtLoginEnabled(_ enabled: Bool) {
        guard launchAtLoginEnabled != enabled else {
            return
        }

        launchAtLoginEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Keys.launchAtLoginEnabled)
        syncLaunchAtLoginRegistration()
    }

    func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
        guard automaticallyChecksForUpdates != enabled else {
            return
        }

        automaticallyChecksForUpdates = enabled
        updateController.automaticallyChecksForUpdates = enabled
    }

    func setDebugModeEnabled(_ enabled: Bool) {
        guard debugModeEnabled != enabled else {
            return
        }

        debugModeEnabled = enabled
        diagnosticsStore.isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Keys.debugModeEnabled)
    }

    func setStatusMenuUsesColor(_ enabled: Bool) {
        guard statusMenuUsesColor != enabled else {
            return
        }

        statusMenuUsesColor = enabled
        UserDefaults.standard.set(enabled, forKey: Keys.statusMenuUsesColor)
    }

    func setStatusMenuShowsPercentages(_ enabled: Bool) {
        guard statusMenuShowsPercentages != enabled else {
            return
        }

        statusMenuShowsPercentages = enabled
        UserDefaults.standard.set(enabled, forKey: Keys.statusMenuShowsPercentages)
    }

    func setStatusMenuLimitDisplay(_ display: StatusMenuLimitDisplay) {
        guard statusMenuLimitDisplay != display else {
            return
        }

        statusMenuLimitDisplay = display
        UserDefaults.standard.set(display.rawValue, forKey: Keys.statusMenuLimitDisplay)
    }

    func setStatusMenuAccountArrangement(_ arrangement: MenuBarAccountArrangement) {
        guard statusMenuAccountArrangement != arrangement else { return }
        statusMenuAccountArrangement = arrangement
        UserDefaults.standard.set(arrangement.rawValue, forKey: Keys.statusMenuAccountArrangement)
    }

    func setShowUsageDetails(_ enabled: Bool) {
        guard showUsageDetails != enabled else {
            return
        }

        showUsageDetails = enabled
        UserDefaults.standard.set(enabled, forKey: Keys.showUsageDetails)
    }

    func setOpenCodeGoEnabled(_ enabled: Bool) {
        guard openCodeGoEnabled != enabled else {
            return
        }

        openCodeGoEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Keys.openCodeGoEnabled)

        if enabled {
            for account in accounts where account.service == .openCodeGo {
                refresh(account.id, trigger: .manual, force: true)
            }
        } else {
            for account in accounts where account.service == .openCodeGo {
                pendingForcedRefreshes[account.id] = nil
                sessionCoordinator.cancelRefresh(accountID: account.id)
            }
        }
    }

    private func setOpenCodeGoEnabledWithoutRefreshing(_ enabled: Bool) {
        openCodeGoEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Keys.openCodeGoEnabled)
    }

    func checkForUpdates() {
        updateController.checkForUpdates()
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func openDiagnosticsFolder() {
        NSWorkspace.shared.open(diagnosticsDirectoryURL)
    }

    func saveDebugReport() {
        if let url = diagnosticsStore.writeReport(makeDebugReport()) {
            performanceReportStatus = "Debug report saved locally. No chat titles."
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            performanceReportStatus = "Could not save the debug report."
        }
    }

    func savePerformanceReport() {
        guard debugModeEnabled, !savingPerformanceReport else { return }
        savingPerformanceReport = true
        performanceReportStatus = "Recording 3 seconds. Local only."
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.diagnosticsStore.performance.captureNow()
            self.savingPerformanceReport = false
            guard self.debugModeEnabled else {
                self.performanceReportStatus = "Debug off. Recording stopped."
                return
            }
            if let url = self.diagnosticsStore.writePerformanceReport() {
                self.performanceReportStatus = "Saved locally. Review before sharing."
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                self.performanceReportStatus = "Could not save the local report."
            }
        }
    }

    func openGitHubDebugReportDraft() {
        let report = makeDebugReport()
        _ = diagnosticsStore.writeReport(report)
        var components = URLComponents(string: "https://github.com/MediaPublishing/token-monitor/issues/new")
        components?.queryItems = [
            URLQueryItem(name: "title", value: "Token Monitor debug report"),
            URLQueryItem(name: "body", value: report)
        ]
        guard let url = components?.url else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    func openEmailDebugReportDraft() {
        let report = makeDebugReport()
        _ = diagnosticsStore.writeReport(report)
        let recipient = ["info", "@", "etraininghq", ".", "com"].joined()
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = recipient
        components.queryItems = [
            URLQueryItem(name: "subject", value: "Token Monitor debug report"),
            URLQueryItem(name: "body", value: report)
        ]
        guard let url = components.url else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    var launchAtLoginStatusText: String {
        switch SMAppService.mainApp.status {
        case .enabled:
            return "Enabled in macOS Login Items."
        case .requiresApproval:
            return "macOS requires approval in Login Items before Token Monitor can start automatically."
        case .notRegistered:
            return "Not registered yet. Keep Launch at login enabled after moving the app to Applications."
        case .notFound:
            return "macOS cannot find Token Monitor as a login item. Move the app to Applications, open it once, then toggle this setting again."
        @unknown default:
            return "macOS returned an unknown Login Items status."
        }
    }

    func stateDescription(for status: ServiceStatus) -> String {
        switch status.refreshState {
        case let .success(lastSuccess):
            return "Updated \(relativeDateText(from: lastSuccess))"
        case let .stale(lastSuccess, message):
            if message == "Last successful snapshot" {
                return "Saved reading from \(relativeDateText(from: lastSuccess))"
            }
            return "\(message) · last good snapshot \(relativeDateText(from: lastSuccess))"
        case let .authRequired(message):
            return message
        case let .failed(message):
            return message
        case let .refreshing(trigger):
            guard let date = status.lastSuccessfulRefresh else {
                return trigger == .login ? "Waiting for sign-in…" : "Reading usage…"
            }
            return "Last reading: \(date.formatted(date: .abbreviated, time: .shortened))"
        case .idle:
            return "Waiting for first refresh"
        }
    }

    var lastRefreshText: String {
        lastRefreshText(for: dashboardServices)
    }

    func lastRefreshText(for visible: [ServiceStatus]) -> String {
        guard !visible.isEmpty else { return "All accounts hidden" }
        let pending = visible.filter { $0.connectionStatus == .refreshing }
        if let only = pending.first, pending.count == 1 {
            return "Updating \(only.service.displayName)…"
        }
        if !pending.isEmpty { return "Updating \(pending.count) accounts…" }
        let stale = visible.filter { $0.connectionStatus == .stale }.count
        if stale > 0 { return stale == 1 ? "1 account out of date" : "\(stale) accounts out of date" }
        guard let lastRefresh = visible.compactMap(\.lastSuccessfulRefresh).max() else {
            return "No successful refresh yet"
        }

        return "Last updated \(relativeDateText(from: lastRefresh))"
    }

    var snapshotPathText: String {
        snapshotDirectoryURL.path
    }

    var diagnosticsPathText: String {
        diagnosticsDirectoryURL.path
    }

    var overallConnectionStatus: ServiceConnectionStatus {
        let states = enabledAccounts.compactMap { dashboardState.account($0.id)?.connectionStatus }
        if states.contains(.error) {
            return .error
        }
        if states.contains(.authRequired) {
            return .authRequired
        }
        if states.contains(.refreshing) {
            return .refreshing
        }
        if states.contains(.stale) {
            return .stale
        }
        return .healthy
    }

    func statusMenuScores(for service: ServiceKind) -> (session: Double?, total: Double?) {
        statusMenuScores(for: menuBarAccountID(for: service))
    }

    func statusMenuScores(for accountID: UUID) -> (session: Double?, total: Double?) {
        guard let snapshot = dashboardState.account(accountID)?.snapshot else {
            return (nil, nil)
        }
        return (snapshot.statusMenuSessionScore, snapshot.statusMenuTotalScore)
    }

    func statusMenuStatus(for service: ServiceKind) -> ServiceStatus? {
        dashboardState.account(menuBarAccountID(for: service))
    }

    private func persistSnapshots() {
        let snapshots = Dictionary(
            uniqueKeysWithValues: dashboardState.services.filter(\.isPrimary).compactMap { status in
                status.snapshot.map { (status.service, $0) }
            }
        )

        do {
            try snapshotStore.saveSnapshots(snapshots)
        } catch {
            NSLog("Failed to persist legacy snapshots: \(error.localizedDescription)")
        }
        guard canPersistAccounts else { return }
        let updatedAccounts = accounts.map { account -> MonitoredAccount in
            var updated = account
            updated.snapshot = dashboardState.account(account.id)?.snapshot
            return updated
        }
        do {
            try accountStore.saveAccounts(updatedAccounts)
        } catch {
            NSLog("Failed to persist account snapshots: \(error.localizedDescription)")
        }
    }

    private func applyParseError(_ error: UsageParseError, for accountID: UUID) {
        switch error {
        case let .authRequired(message):
            DashboardReducer.reduce(
                &dashboardState,
                event: .account(accountID, .authRequired(message: message))
            )

        case let .unsupportedLayout(message):
            DashboardReducer.reduce(
                &dashboardState,
                event: .account(accountID, .refreshFailed(message: message))
            )
        }
    }

    private func shouldSkipAutomaticRefresh(for accountID: UUID, trigger: RefreshTrigger) -> Bool {
        dashboardState.account(accountID)?.shouldSkipAutomaticRefresh(trigger: trigger) ?? true
    }

    private var enabledAccounts: [MonitoredAccount] {
        accounts.filter { account in
            (!account.service.isUsageDashboard || dashboardState.account(account.id)?.snapshot != nil)
                && (account.service != .openCodeGo || openCodeGoEnabled)
        }
    }

    private func userVisibleMessage(for error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription, !description.isEmpty {
            return description
        }

        return error.localizedDescription
    }

    private func makeDebugReport() -> String {
        let shortVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let buildVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        let diagnosticAccounts = enabledAccounts.compactMap { account -> RefreshDiagnosticAccount? in
            guard let status = dashboardState.account(account.id) else { return nil }
            return RefreshDiagnosticAccount(id: account.id, service: account.service, status: status.connectionStatus)
        }
        return RefreshDiagnosticsReport.render(version: shortVersion, build: buildVersion,
            os: ProcessInfo.processInfo.operatingSystemVersion, enabled: debugModeEnabled,
            accounts: diagnosticAccounts, records: diagnosticsStore.latestRecords())
    }

    private func relativeDateText(from date: Date) -> String {
        if abs(date.timeIntervalSinceNow) < 5 { return "just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    private func syncLaunchAtLoginRegistration() {
        do {
            if launchAtLoginEnabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("Failed to update launch-at-login state: \(error.localizedDescription)")
        }
    }
}
