import AppKit
import Foundation
import TokenMonitorCore
import WebKit

enum SessionControllerError: LocalizedError, Equatable {
    case controllerMissing(String)
    case refreshAlreadyInProgress
    case refreshTimedOut
    case invalidPayload
    case emptyUsagePage

    var errorDescription: String? {
        switch self {
        case let .controllerMissing(service):
            return "Missing session controller for \(service)"
        case .refreshAlreadyInProgress:
            return "Refresh already in progress"
        case .refreshTimedOut:
            return "Usage page refresh timed out"
        case .invalidPayload:
            return "The usage page returned an unreadable payload"
        case .emptyUsagePage:
            return "The usage page returned no readable text"
        }
    }
}

@MainActor
final class ServiceSessionController: NSObject, WKNavigationDelegate, WKUIDelegate {
    private let service: ServiceKind
    private let accountID: UUID?
    private let parser: any UsageParsing
    private let dataStore: WKWebsiteDataStore
    private let isolatedAccount: Bool
    private let diagnosticsStore: DiagnosticsStore
    private let refreshTimeout: Duration
    private let claudeOrganizationDiscoveryTimeout: Duration
    private let backgroundWebViewFactory: (@MainActor (WKWebViewConfiguration) -> WKWebView)?
    private let claudeUsageReader: (@MainActor (WKWebView, [String: Any]) async throws -> String)?
    private var claudeOrganizationID: String?
    private var lastClaudeOrganizationDiscovery: Date?
    var onClaudeOrganizationsDiscovered: (@MainActor ([ClaudeOrganization]) -> Void)?
    private lazy var browserController: ServiceLoginWindowController = makeBrowserController()
    private lazy var backgroundWebView: WKWebView = makeBackgroundWebView()

    private var pendingContinuation: CheckedContinuation<ServiceSnapshot, Error>?
    private var activeNavigation: WKNavigation?
    private var idleNavigation: WKNavigation?
    private var currentLoadToken = UUID()
    private var extractionScheduled = false
    private var extractionTask: Task<Void, Never>?
    private var useAuthenticatedLoginPageForNextRefresh = false
    private var refreshTimeoutTask: Task<Void, Never>?
    private var openCodeGoWorkspaceURL: URL?
    private var didTryOpenCodeConsole = false
    private var didRetryChatGPTUsage = false
    private let diagnosticReader = UUID()

    private var refreshURL: URL {
        service == .openCodeGo
            ? OpenCodeGoNavigation.refreshURL(lastKnownURL: openCodeGoWorkspaceURL?.absoluteString) : service.usageURL
    }

    init(service: ServiceKind, diagnosticsStore: DiagnosticsStore, lastSnapshot: ServiceSnapshot? = nil,
         dataStore: WKWebsiteDataStore = .default(), isolatedAccount: Bool = false,
         accountID: UUID? = nil,
         claudeOrganizationID: String? = nil,
         refreshTimeout: Duration = .seconds(75),
         claudeOrganizationDiscoveryTimeout: Duration = .seconds(10),
         backgroundWebViewFactory: (@MainActor (WKWebViewConfiguration) -> WKWebView)? = nil,
         claudeUsageReader: (@MainActor (WKWebView, [String: Any]) async throws -> String)? = nil) {
        self.service = service
        self.accountID = accountID
        self.diagnosticsStore = diagnosticsStore
        self.isolatedAccount = isolatedAccount
        self.refreshTimeout = refreshTimeout
        self.claudeOrganizationDiscoveryTimeout = claudeOrganizationDiscoveryTimeout
        self.backgroundWebViewFactory = backgroundWebViewFactory
        self.claudeUsageReader = claudeUsageReader
        self.claudeOrganizationID = claudeOrganizationID
        switch service {
        case .claude:
            parser = ClaudeUsageParser()
        case .chatGPT:
            parser = ChatGPTUsageParser()
        case .openCodeGo:
            parser = OpenCodeGoUsageParser()
        case .gemini, .grok:
            parser = DashboardUsageParser(service: service)
        }
        self.dataStore = dataStore
        openCodeGoWorkspaceURL = service == .openCodeGo
            ? OpenCodeGoNavigation.workspaceURL(from: lastSnapshot?.url) : nil
        super.init()
    }

    func refresh() async throws -> ServiceSnapshot {
        guard pendingContinuation == nil else {
            throw SessionControllerError.refreshAlreadyInProgress
        }
        let activity = diagnosticsStore.performance.begin(.providerRefresh, provider: service, reader: diagnosticReader)
        defer { diagnosticsStore.performance.end(activity) }

        if useAuthenticatedLoginPageForNextRefresh {
            defer {
                useAuthenticatedLoginPageForNextRefresh = false
                browserController.finishAuthenticationRead()
            }
            let snapshot = try await snapshotFromAuthenticatedLoginPage()
            rememberWorkspace(from: snapshot)
            return snapshot
        }

        currentLoadToken = UUID()
        extractionScheduled = false
        didTryOpenCodeConsole = false
        didRetryChatGPTUsage = false

        return try await withCheckedThrowingContinuation { continuation in
            pendingContinuation = continuation
            scheduleRefreshTimeout(loadToken: currentLoadToken)
            loadBackgroundUsage()
        }
    }

    private func loadBackgroundUsage() {
        // ChatGPT fetches limits after loading its shell. Respect the site's
        // cache headers for that first navigation, but force a clean retry.
        let policy: URLRequest.CachePolicy = service == .chatGPT && !didRetryChatGPTUsage
            ? .useProtocolCachePolicy : .reloadIgnoringLocalAndRemoteCacheData
        let request = URLRequest(url: refreshURL, cachePolicy: policy, timeoutInterval: 60)
        activeNavigation = backgroundWebView.load(request)
    }

    private func retryChatGPTUsageIfNeeded(_ page: ServicePageExtract) -> Bool {
        guard service == .chatGPT, !didRetryChatGPTUsage,
              let url = URL(string: page.url), url.scheme == "https", url.host?.lowercased() == "chatgpt.com",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              url.path == refreshURL.path || url.path.lowercased() == "/settings/usage"
                || (url.path == "/" && url.fragment?.lowercased() == "settings/usage") else { return false }

        // A stalled settings page can survive reloads. Keep the account store
        // and the original deadline, but give this refresh one fresh document.
        didRetryChatGPTUsage = true
        replaceBackgroundWebView()
        extractionScheduled = false
        loadBackgroundUsage()
        return true
    }

    func setClaudeOrganizationID(_ id: String?) {
        cancelRefresh()
        claudeOrganizationID = id
        // A new choice or a new login rediscovers the organizations on the next read.
        lastClaudeOrganizationDiscovery = nil
    }

    func cancelRefresh() {
        guard pendingContinuation != nil else {
            return
        }

        currentLoadToken = UUID()
        extractionScheduled = false
        backgroundWebView.stopLoading()
        finishRefresh(with: .failure(CancellationError()))
    }

    func showLoginWindow(
        replacingExistingSession: Bool = false,
        onAuthenticated: @escaping @MainActor () -> Void,
        onDismissed: @escaping @MainActor () -> Void
    ) {
        useAuthenticatedLoginPageForNextRefresh = false
        browserController.prepareForAuthentication(
            onAuthenticated: { [weak self] in
                if self?.service == .chatGPT || self?.service == .openCodeGo || self?.service.isUsageDashboard == true {
                    self?.useAuthenticatedLoginPageForNextRefresh = true
                }
                onAuthenticated()
            },
            onDismissed: onDismissed
        )

        guard replacingExistingSession else {
            browserController.showWindowAndActivate(usageURL: refreshURL)
            return
        }

        Task { @MainActor in
            await clearSession()
            browserController.showWindowAndActivate(usageURL: refreshURL)
        }
    }

    func clearSession() async {
        useAuthenticatedLoginPageForNextRefresh = false
        openCodeGoWorkspaceURL = nil
        cancelRefresh()
        backgroundWebView.stopLoading()
        browserController.prepareForSessionReset()

        let dataTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await dataStore.tm_dataRecords(ofTypes: dataTypes)
        let serviceRecords = records.filter { record in
            isolatedAccount || websiteDataBelongsToService(record.displayName, service: service)
        }

        if !serviceRecords.isEmpty {
            await dataStore.tm_removeData(ofTypes: dataTypes, for: serviceRecords)
        }

        let cookies = await dataStore.httpCookieStore.tm_allCookies()
        for cookie in cookies where isolatedAccount || websiteDataBelongsToService(cookie.domain, service: service) {
            await dataStore.httpCookieStore.tm_delete(cookie)
        }
    }

    private func beginExtractionIfNeeded() {
        guard pendingContinuation != nil, !extractionScheduled else {
            return
        }

        extractionScheduled = true
        let loadToken = currentLoadToken

        extractionTask = Task { @MainActor [weak self] in
            await self?.extractSnapshot(loadToken: loadToken)
        }
    }

    private func handleNavigationFailure(_ error: Error) {
        handleNavigationError(error)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView === backgroundWebView, pendingContinuation != nil,
              navigation !== idleNavigation else { return }
        activeNavigation = navigation
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === backgroundWebView, navigation === activeNavigation, activeNavigation != nil else {
            return
        }

        beginExtractionIfNeeded()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard webView === backgroundWebView, navigation === activeNavigation, activeNavigation != nil else { return }
        // Usage can be ready while an unrelated image keeps didFinish from arriving.
        beginExtractionIfNeeded()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === backgroundWebView else { return }
        let error = NSError(domain: WKError.errorDomain, code: WKError.webContentProcessTerminated.rawValue,
                            userInfo: [NSLocalizedDescriptionKey: "The usage page browser process stopped"])
        writeDebugRecord(from: ServicePageExtract(service: service, pageTitle: webView.title ?? "",
            url: webView.url?.absoluteString ?? refreshURL.absoluteString, bodyText: "", segments: []),
            outcome: .transportFailure, message: error.localizedDescription)
        if pendingContinuation != nil { finishRefresh(with: .failure(error)) }
        else { replaceBackgroundWebView() }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        guard webView === backgroundWebView else {
            decisionHandler(.cancel)
            return
        }

        if navigationAction.targetFrame == nil {
            recordBlockedNavigation(
                navigationAction.request.url,
                reason: "Blocked new-window navigation during automatic refresh"
            )
            decisionHandler(.cancel)
            return
        }

        guard allowsEmbeddedWebNavigation(navigationAction) else {
            recordBlockedNavigation(
                navigationAction.request.url,
                reason: "Blocked non-web navigation during automatic refresh"
            )
            decisionHandler(.cancel)
            if navigationAction.targetFrame?.isMainFrame != false {
                beginExtractionIfNeeded()
            }
            return
        }

        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        guard webView === backgroundWebView else {
            decisionHandler(.cancel)
            return
        }

        guard allowsEmbeddedWebNavigation(navigationResponse.response.url) else {
            recordBlockedNavigation(
                navigationResponse.response.url,
                reason: "Blocked non-web response during automatic refresh"
            )
            decisionHandler(.cancel)
            beginExtractionIfNeeded()
            return
        }

        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        recordBlockedNavigation(
            navigationAction.request.url,
            reason: "Blocked popup during automatic refresh"
        )
        return nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === backgroundWebView, pendingContinuation != nil,
              navigation == nil || navigation === activeNavigation else {
            return
        }

        handleNavigationError(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard webView === backgroundWebView, pendingContinuation != nil,
              navigation == nil || navigation === activeNavigation else {
            return
        }

        handleNavigationError(error)
    }

    // didCommit can belong to the redirect, well before ChatGPT renders
    // settings. Don't spend the parser's retries on the empty document.
    private func waitForChatGPTContent(loadToken: UUID) async throws {
        let started = ContinuousClock.now
        let readiness = #"""
        (() => {
          const text = document.body?.innerText.trim();
          if (!text) return "waiting";
          if (location.origin !== "https://chatgpt.com") return "ready";
          if (/log in|sign in|anmelden|verify you|%|credits remaining|guthaben/i.test(text)) return "ready";
          return document.readyState === "complete" && /limit/i.test(text) ? "ready" : "waiting";
        })()
        """#
        try await Task.sleep(for: .milliseconds(300))
        while started.duration(to: .now) < .seconds(55) {
            try Task.checkCancellation()
            guard currentLoadToken == loadToken, pendingContinuation != nil else { throw CancellationError() }
            if !backgroundWebView.isLoading && started.duration(to: .now) >= .seconds(32) { return }
            // Navigation may discard the old JavaScript context during this read.
            if (try? await backgroundWebView.tm_evaluateJavaScript(readiness)) == "ready" { return }
            try await Task.sleep(for: .seconds(1))
        }
    }

    private func extractSnapshot(loadToken: UUID) async {
        let delays: [UInt64]
        if service == .chatGPT {
            let started = ContinuousClock.now
            do { try await waitForChatGPTContent(loadToken: loadToken) }
            catch { return }
            // A visible heading or credit balance may still be a placeholder.
            // Allow at least 26s from commit and 11s from first content, not
            // their sum. The single overall timeout covers both documents.
            var schedule: [UInt64] = [0, 600_000_000, 1_400_000_000, 2_000_000_000, 3_000_000_000, 4_000_000_000]
            var window = started.duration(to: .now) + .seconds(11)
            while window < .seconds(26) {
                schedule.append(3_000_000_000)
                window += .seconds(3)
            }
            delays = schedule
        } else {
            delays = [500_000_000, 1_500_000_000, 3_000_000_000, 6_000_000_000, 10_000_000_000]
        }
        var latestExtract: ServicePageExtract?

        for (index, delay) in delays.enumerated() {
            do { try await Task.sleep(nanoseconds: delay) }
            catch { return }

            guard loadToken == currentLoadToken, pendingContinuation != nil else {
                return
            }

            do {
                let extract = try await evaluateCurrentPage()
                try Task.checkCancellation()
                guard loadToken == currentLoadToken, pendingContinuation != nil else { return }

                // Migrated workspaces redirect to Console login even when a
                // Console session exists. Let its Go entry resolve that session.
                if service == .openCodeGo, !didTryOpenCodeConsole,
                   OpenCodeGoNavigation.isConsoleURL(extract.url),
                   extract.openCodeGoWorkspaceURL == nil {
                    didTryOpenCodeConsole = true
                    extractionScheduled = false
                    activeNavigation = backgroundWebView.load(URLRequest(url: OpenCodeGoNavigation.consoleUsageURL,
                        cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 60))
                    return
                }

                if service == .openCodeGo,
                   let workspaceURL = extract.openCodeGoWorkspaceURL,
                   OpenCodeGoNavigation.workspaceURL(from: extract.url) == nil {
                    extractionScheduled = false
                    activeNavigation = backgroundWebView.load(
                        URLRequest(
                            url: workspaceURL,
                            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                            timeoutInterval: 60
                        )
                    )
                    return
                }

                latestExtract = extract
                if extract.isEmptyUsagePayload {
                    if index == delays.count - 1 {
                        if retryChatGPTUsageIfNeeded(extract) { return }
                        writeDebugRecord(
                            from: extract,
                            outcome: .transportFailure,
                            message: "Usage page returned no readable text"
                        )
                        finishRefresh(with: .failure(SessionControllerError.emptyUsagePage))
                    }
                    continue
                }
                let snapshot = try diagnosticsStore.performance.measure(.usageParsing, provider: service, reader: diagnosticReader) {
                    try parser.parse(extract: extract, now: Date())
                }
                if service == .claude, claudeOrganizationID != nil {
                    await finishClaudeUsage(from: extract, loadToken: loadToken)
                    return
                }
                if service.supportsResetGrants, snapshot.bankedResets == nil,
                   BankedResetParser.isLoading(extract), index < delays.count - 1,
                   service != .chatGPT || index < 5 {
                    continue
                }
                await checkReset(snapshot)
                guard !Task.isCancelled, loadToken == currentLoadToken, pendingContinuation != nil else { return }
                if service == .claude {
                    // Runs after the reset check so it cannot use up the redemption window.
                    await discoverClaudeOrganizations(loadToken: loadToken)
                    guard !Task.isCancelled, loadToken == currentLoadToken, pendingContinuation != nil else { return }
                }
                writeDebugRecord(from: extract, outcome: .success, message: nil)
                finishRefresh(with: .success(snapshot))
                return
            } catch is CancellationError {
                return
            } catch let parseError as UsageParseError {
                switch parseError {
                case .authRequired:
                    // Account redirects and client-side hydration can briefly
                    // show login text before the existing session is resolved.
                    if index < delays.count - 1, service == .openCodeGo || service == .grok || backgroundWebView.isLoading { continue }
                    if let latestExtract {
                        writeDebugRecord(from: latestExtract, outcome: .authRequired, message: String(describing: parseError))
                    }
                    finishRefresh(with: .failure(parseError))
                    return
                case .unsupportedLayout:
                    if index == delays.count - 1 {
                        if let latestExtract, retryChatGPTUsageIfNeeded(latestExtract) { return }
                        if service == .claude, let latestExtract {
                            await finishClaudeUsage(from: latestExtract, loadToken: loadToken)
                            return
                        }
                        if let latestExtract {
                            writeDebugRecord(from: latestExtract, outcome: .parseFailure, message: String(describing: parseError))
                        }
                        finishRefresh(with: .failure(parseError))
                    }
                }
            } catch {
                guard !Task.isCancelled, loadToken == currentLoadToken, pendingContinuation != nil else { return }
                if index == delays.count - 1 {
                    if let latestExtract {
                        writeDebugRecord(from: latestExtract, outcome: .transportFailure, message: error.localizedDescription)
                    } else {
                        writeDebugRecord(
                            from: ServicePageExtract(
                                service: service,
                                pageTitle: backgroundWebView.title ?? "",
                                url: backgroundWebView.url?.absoluteString ?? service.usageURL.absoluteString,
                                bodyText: "",
                                segments: []
                            ),
                            outcome: .transportFailure,
                            message: error.localizedDescription
                        )
                    }
                    finishRefresh(with: .failure(error))
                }
            }
        }
    }

    private func readClaudeUsage(loadToken: UUID, discoveryOnly: Bool = false) async throws -> ClaudeUsageResponse {
        let arguments: [String: Any] = [
            "chosenOrganizationID": claudeOrganizationID.map { $0 as Any } ?? NSNull(),
            "discoveryOnly": discoveryOnly
        ]
        let payload: String
        if let claudeUsageReader { payload = try await claudeUsageReader(backgroundWebView, arguments) }
        else {
            payload = try await backgroundWebView.tm_evaluateJavaScript(ClaudeUsageAPI.script, asynchronous: true,
                arguments: arguments)
        }
        try Task.checkCancellation()
        guard loadToken == currentLoadToken, pendingContinuation != nil else { throw CancellationError() }
        let response = try JSONDecoder().decode(ClaudeUsageResponse.self, from: Data(payload.utf8))
        // A successful discovery remains useful even if the subsequent usage read failed.
        if let organizations = response.organizations { onClaudeOrganizationsDiscovered?(organizations) }
        return response
    }

    /// Lists the account's organizations for Settings while the page reading stays valid.
    /// At most once an hour, and bounded, so a slow or hung request cannot turn a valid
    /// Automatic page reading into a failure or add a request to every refresh.
    private func discoverClaudeOrganizations(loadToken: UUID) async {
        if let last = lastClaudeOrganizationDiscovery, Date().timeIntervalSince(last) < 3600 { return }
        lastClaudeOrganizationDiscovery = Date()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let finish = OneShotResume(continuation)
            Task { @MainActor [weak self] in
                _ = try? await self?.readClaudeUsage(loadToken: loadToken, discoveryOnly: true)
                finish.resume()
            }
            Task { @MainActor in
                try? await Task.sleep(for: claudeOrganizationDiscoveryTimeout)
                finish.resume()
            }
        }
    }

    private func finishClaudeUsage(from extract: ServicePageExtract, loadToken: UUID) async {
        let response: ClaudeUsageResponse?
        do { response = try await readClaudeUsage(loadToken: loadToken) }
        catch is CancellationError { return }
        catch { response = nil }
        guard !Task.isCancelled, loadToken == currentLoadToken, pendingContinuation != nil else { return }
        if let response, var snapshot = try? response.snapshot(now: Date()) {
            if claudeOrganizationID == nil {
                snapshot.bankedResets = BankedResetParser.parse(extract, now: snapshot.capturedAt)
            }
            await checkReset(snapshot)
            guard !Task.isCancelled, loadToken == currentLoadToken, pendingContinuation != nil else { return }
            writeDebugRecord(from: extract, outcome: .success, message: nil, claudeUsage: response)
            finishRefresh(with: .success(snapshot))
            return
        }
        let message = response?.failureMessage ?? "Claude usage layout could not be parsed"
        let unauthorized = response?.outcome == .unauthorized
        writeDebugRecord(from: extract, outcome: unauthorized ? .authRequired : .parseFailure,
            message: message, claudeUsage: response)
        finishRefresh(with: .failure(unauthorized
            ? UsageParseError.authRequired(message) : UsageParseError.unsupportedLayout(message)))
    }

    private func evaluateCurrentPage() async throws -> ServicePageExtract {
        let activity = diagnosticsStore.performance.begin(.pageExtraction, provider: service, reader: diagnosticReader)
        defer { diagnosticsStore.performance.end(activity) }
        let payload = try await backgroundWebView.tm_evaluateJavaScript(extractionScript(for: service, navigate: true))

        return try decodePageExtract(payload)
    }

    private func checkReset(_ snapshot: ServiceSnapshot) async {
        guard service.supportsResetGrants, let accountID else { return }
        await ResetAutomation.shared.check(snapshot, id: accountID, webView: backgroundWebView)
    }

    private func snapshotFromAuthenticatedLoginPage() async throws -> ServiceSnapshot {
        let delays: [UInt64] = [0, 500_000_000, 1_500_000_000, 3_000_000_000]
        var latestExtract: ServicePageExtract?
        var latestError: Error = SessionControllerError.emptyUsagePage

        for (index, delay) in delays.enumerated() {
            if delay > 0 {
                try await Task.sleep(nanoseconds: delay)
            }
            try Task.checkCancellation()

            do {
                let payload = try await browserController.evaluateJavaScript(extractionScript(for: service))
                let extract = try decodePageExtract(payload)
                latestExtract = extract

                guard !extract.isEmptyUsagePayload else {
                    latestError = SessionControllerError.emptyUsagePage
                    continue
                }

                let snapshot = try parser.parse(extract: extract, now: Date())
                if service.supportsResetGrants, snapshot.bankedResets == nil,
                   BankedResetParser.isLoading(extract), index < delays.count - 1 {
                    continue
                }
                writeDebugRecord(from: extract, outcome: .success, message: nil)
                return snapshot
            } catch let parseError as UsageParseError {
                latestError = parseError
            } catch {
                latestError = error
            }
        }

        if let latestExtract {
            let outcome: RefreshDebugRecord.Outcome
            if let parseError = latestError as? UsageParseError {
                switch parseError {
                case .authRequired:
                    outcome = .authRequired
                case .unsupportedLayout:
                    outcome = .parseFailure
                }
            } else {
                outcome = .transportFailure
            }
            writeDebugRecord(from: latestExtract, outcome: outcome, message: latestError.localizedDescription)
        }

        throw latestError
    }

    private func decodePageExtract(_ payload: String) throws -> ServicePageExtract {
        guard let data = payload.data(using: .utf8) else {
            throw SessionControllerError.invalidPayload
        }

        return try JSONDecoder().decode(ServicePageExtract.self, from: data)
    }

    private func handleNavigationError(_ error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
            return
        }
        if nsError.domain == WKError.errorDomain, nsError.code == 102 {
            beginExtractionIfNeeded()
            return
        }

        finishRefresh(with: .failure(error))
    }

    private func finishRefresh(with result: Result<ServiceSnapshot, Error>) {
        guard let continuation = pendingContinuation else { return }
        pendingContinuation = nil
        activeNavigation = nil
        currentLoadToken = UUID()
        extractionScheduled = false
        extractionTask?.cancel()
        extractionTask = nil
        refreshTimeoutTask?.cancel()
        refreshTimeoutTask = nil

        var needsReplacement = false
        if case let .failure(error) = result {
            let failure = error as NSError
            if error as? SessionControllerError == .refreshTimedOut ||
                (failure.domain == NSURLErrorDomain && failure.code == NSURLErrorTimedOut) ||
                (failure.domain == WKError.errorDomain && failure.code == WKError.webContentProcessTerminated.rawValue) {
                needsReplacement = true
            }
        }
        if needsReplacement {
            replaceBackgroundWebView()
        } else {
            // stopLoading alone does not stop scripts and workers in the loaded document.
            backgroundWebView.stopLoading()
            idleNavigation = backgroundWebView.loadHTMLString("", baseURL: nil)
        }

        switch result {
        case let .success(snapshot):
            rememberWorkspace(from: snapshot)
            continuation.resume(returning: snapshot)
        case let .failure(error):
            continuation.resume(throwing: error)
        }
    }

    private func rememberWorkspace(from snapshot: ServiceSnapshot) {
        if service == .openCodeGo, let url = OpenCodeGoNavigation.workspaceURL(from: snapshot.url) {
            openCodeGoWorkspaceURL = url
        }
    }

    private func scheduleRefreshTimeout(loadToken: UUID) {
        refreshTimeoutTask?.cancel()
        refreshTimeoutTask = Task { @MainActor [weak self] in
            guard let timeout = self?.refreshTimeout else { return }
            try? await Task.sleep(for: timeout)

            guard !Task.isCancelled,
                  let self,
                  loadToken == self.currentLoadToken,
                  self.pendingContinuation != nil else {
                return
            }

            self.writeDebugRecord(
                from: ServicePageExtract(
                    service: self.service,
                    pageTitle: self.backgroundWebView.title ?? "",
                    url: self.backgroundWebView.url?.absoluteString ?? self.service.usageURL.absoluteString,
                    bodyText: "",
                    segments: []
                ),
                outcome: .transportFailure,
                message: "\(SessionControllerError.refreshTimedOut.localizedDescription). Stage: \(self.extractionScheduled ? "reading page" : "loading document")"
            )
            self.finishRefresh(with: .failure(SessionControllerError.refreshTimedOut))
        }
    }

    private func writeDebugRecord(from extract: ServicePageExtract, outcome: RefreshDebugRecord.Outcome, message: String?, claudeUsage: ClaudeUsageResponse? = nil) {
        guard diagnosticsStore.isEnabled else { return }
        diagnosticsStore.record(
            RefreshDebugRecord(
                timestamp: Date(),
                service: service,
                outcome: outcome,
                pageTitle: "", url: "", bodyPreview: "", segments: [], message: nil,
                accountID: accountID,
                pageDiagnostics: RefreshPageDiagnostics(extract: extract, claudeUsage: claudeUsage)
            )
        )
    }

    private func recordBlockedNavigation(_ url: URL?, reason: String) {
        guard diagnosticsStore.isEnabled else { return }
        diagnosticsStore.record(
            RefreshDebugRecord(
                timestamp: Date(),
                service: service,
                outcome: .navigationBlocked,
                pageTitle: "",
                url: "",
                bodyPreview: "",
                segments: [],
                message: nil,
                accountID: accountID,
                pageDiagnostics: RefreshPageDiagnostics(extract: ServicePageExtract(
                    service: service, pageTitle: "", url: url?.absoluteString ?? "", bodyText: "", segments: []))
            )
        )
    }

    private func makeBrowserController() -> ServiceLoginWindowController {
        ServiceLoginWindowController(service: service, dataStore: dataStore,
                                     performance: diagnosticsStore.performance, diagnosticReader: diagnosticReader)
    }

    private func replaceBackgroundWebView() {
        backgroundWebView.navigationDelegate = nil
        backgroundWebView.uiDelegate = nil
        backgroundWebView.stopLoading()
        backgroundWebView.loadHTMLString("", baseURL: nil)
        backgroundWebView = makeBackgroundWebView()
        idleNavigation = nil
    }

    private func makeBackgroundWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false

        let webView = backgroundWebViewFactory?(configuration)
            ?? WKWebView(frame: NSRect(x: 0, y: 0, width: 1440, height: 2200), configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        return webView
    }
}

@MainActor
private func allowsEmbeddedWebNavigation(_ navigationAction: WKNavigationAction) -> Bool {
    allowsEmbeddedWebNavigation(navigationAction.request.url)
}

private func allowsEmbeddedWebNavigation(_ url: URL?) -> Bool {
    guard let scheme = url?.scheme?.lowercased() else {
        return false
    }

    return ["about", "http", "https"].contains(scheme)
}

private func websiteDataBelongsToService(_ value: String, service: ServiceKind) -> Bool {
    let normalized = value
        .lowercased()
        .trimmingCharacters(in: CharacterSet(charactersIn: "."))
    return serviceWebsiteHosts(service).contains { host in
        normalized == host || normalized.hasSuffix(".\(host)")
    }
}

private func serviceWebsiteHosts(_ service: ServiceKind) -> [String] {
    switch service {
    case .chatGPT:
        return ["chatgpt.com", "openai.com"]
    case .claude:
        return ["claude.ai", "anthropic.com"]
    case .openCodeGo:
        return ["opencode.ai"]
    case .gemini, .grok:
        // Dashboard accounts always have a dedicated store. Never clear SSO
        // domains in the shared store if that invariant changes.
        return []
    }
}

private extension WKWebsiteDataStore {
    func tm_dataRecords(ofTypes dataTypes: Set<String>) async -> [WKWebsiteDataRecord] {
        await withCheckedContinuation { continuation in
            fetchDataRecords(ofTypes: dataTypes) { records in
                continuation.resume(returning: records)
            }
        }
    }

    func tm_removeData(ofTypes dataTypes: Set<String>, for records: [WKWebsiteDataRecord]) async {
        await withCheckedContinuation { continuation in
            removeData(ofTypes: dataTypes, for: records) {
                continuation.resume()
            }
        }
    }
}

private extension WKHTTPCookieStore {
    func tm_allCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }

    func tm_delete(_ cookie: HTTPCookie) async {
        await withCheckedContinuation { continuation in
            delete(cookie) {
                continuation.resume()
            }
        }
    }
}

@MainActor
private extension WKWebView {
    func tm_evaluateJavaScript(_ script: String, asynchronous: Bool = false,
                               arguments: [String: Any] = [:]) async throws -> String {
        let result = PageJavaScriptResult()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                result.continuation = continuation
                if Task.isCancelled {
                    result.finish(.failure(CancellationError()))
                    return
                }
                let complete: @MainActor (Any?, Error?) -> Void = { value, error in
                    if let error { result.finish(.failure(error)) }
                    else if let value = value as? String { result.finish(.success(value)) }
                    else { result.finish(.failure(SessionControllerError.invalidPayload)) }
                }
                if asynchronous {
                    callAsyncJavaScript(script, arguments: arguments, in: nil, in: .defaultClient) { outcome in
                        switch outcome {
                        case let .success(value): complete(value, nil)
                        case let .failure(error): complete(nil, error)
                        }
                    }
                } else { evaluateJavaScript(script, completionHandler: complete) }
            }
        } onCancel: {
            Task { @MainActor in result.finish(.failure(CancellationError())) }
        }
    }
}

@MainActor
private final class PageJavaScriptResult {
    var continuation: CheckedContinuation<String, Error>?

    func finish(_ result: Result<String, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(with: result)
    }
}

private extension ServicePageExtract {
    var isEmptyUsagePayload: Bool {
        pageTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && segments.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

func extractionScript(for service: ServiceKind, navigate: Bool = false, retry: Bool = false) -> String {
    switch service {
    case .gemini, .grok:
        return #"""
        (() => {
          const result = bodyText => JSON.stringify({service: "\#(service.rawValue)", pageTitle: "Usage",
            url: location.origin + location.pathname, bodyText, segments: []});
          if (location.origin !== "https://\#(service.usageURL.host!)") return result("");
          const gemini = \#(service == .gemini ? "true" : "false");
          if (!gemini && !/^\/dashboard(\/|$)/.test(location.pathname)) return result("");
          const visible = node => node.getClientRects().length && !node.closest('[aria-hidden="true"],[hidden]');
          const label = node => (node.getAttribute("aria-label") || node.innerText || "").trim();
          const billing = /^(?:usage\s*(?:&|and)\s*billing|nutzung\s*(?:&|und)\s*abrechnung)$/i;
          const usage = gemini ? /^(usage limits|nutzungslimits|nutzungsgrenzen)$/i : /^(usage|nutzung|verbrauch)$/i;
          if (!gemini) {
            // Overview also has a "Weekly included usage" teaser. Prefer the
            // workspace's own usage link over any summary on the landing page.
            if (\#(navigate ? "true" : "false")) {
              const destinations = [...document.querySelectorAll("a[href]")].filter(n => {
                if (!(n instanceof HTMLAnchorElement) || !visible(n) || !(billing.test(label(n)) || billing.test(n.innerText.trim())) ||
                    n.closest('[role="dialog"],[data-message-id],[contenteditable]')) return false;
                const url = new URL(n.href);
                return url.origin === location.origin && /^\/dashboard(\/|$)/.test(url.pathname)
                  && !url.username && !url.password && n.getAttribute("aria-current") !== "page"
                  && (url.pathname !== location.pathname || (url.search && url.search !== location.search));
              });
              if (destinations.length === 1 && (!destinations[0].dataset.tmOpened || \#(retry ? "true" : "false"))) {
                destinations[0].dataset.tmOpened = "usage";
                destinations[0].click();
                return result("");
              }
            }
            // The workspace dashboard has no guaranteed <main>. Read the included
            // card only, not product percentages or the adjacent monthly spend.
            const headings = [...document.querySelectorAll('div,span,p,h1,h2,h3,h4,h5,label,dt,strong')]
              .filter(n => n.firstChild?.nodeType === 3 && /^weekly included usage$/i.test(n.firstChild.textContent.trim())
                && visible(n) && !n.closest('nav,aside,user-query,model-response,[data-message-id],[contenteditable]'));
            if (headings.length > 1) return result("");
            if (headings.length === 1) {
              let node = headings[0], found = "";
              for (let i = 0; node && node !== document.body && i < 9; i++, node = node.parentElement) {
                const block = node.innerText || "";
                if (block.length > 1600) break;
                // Stop at the first container that includes a different billing card.
                if (/additional usage|credit balance|buy credits|tokens per day/i.test(block)) break;
                const card = block.replace(/[\u200b-\u200f\ufeff]/g, "");
                // The header may contain help text. The total has an explicit
                // direction ("1% used"); the product split ("Grok Bot 1%") does not.
                const totals = [...card.matchAll(/(?:^|[^\d.,\-])(\d{1,3}(?:[.,]\d+)?)\s*%\s*(used|remaining|left)/gi)];
                if (totals.length > 1) return result("");
                if (!totals.length) continue;
                const total = totals[0];
                found = "Weekly included usage\n" + total[1] + "% " + total[2];
                const reset = card.match(/\bResets?\s+[A-Za-z]{3,9}\s+\d{1,2},\s+\d{4}\s*\(UTC\)/i);
                if (reset) return result(found + "\n" + reset[0].replace(/\s+/g, " "));
                const otherTime = card.split("\n").map(s => s.trim()).find(s => /^Resets? [\w .,():+-]{1,65}$/i.test(s));
                if (otherTime) return result(found + "\n" + otherTime);
              }
              if (found || document.querySelector('a[data-tm-opened="usage"]')) return result(found);
            }
          }
          const panel = [...document.querySelectorAll('usage-limits,usage-limits-dialog,[role="dialog"],[role="tabpanel"],main section,main,mat-dialog-container')]
            .filter(visible).find(n => !n.querySelector('message-content,user-query,model-response,[contenteditable="true"],[data-message-id],textarea')
              && (gemini ? /(?:usage limits|nutzungslimits|nutzungsgrenzen)/i : /usage|nutzung|verbrauch/i).test(n.innerText)
              && /(?:weekly|5[- ]hour|wöchentlich|wochenlimit|5[- ]stunden)/i.test(n.innerText));
          if (panel) {
            const lines = panel.innerText.split('\n').map(s => s.trim()).filter(Boolean);
            const safe = lines.map(s => s.length <= 100 && /^(?:(?:shared )?weekly|five[- ]hour|5[- ](?:hour|stunden)|wöchentlich|wochenlimit|resets?\b|zurücksetzung|wird .+zurückgesetzt|\d+(?:[.,]\d+)?\s*%|used$|remaining$|verbleibend$|verwendet$|genutzt$)/i.test(s) ? s : "---");
            return result(safe.join('\n').replace(/%\n(?=used|remaining|verbleibend|verwendet|genutzt)/gi, '% '));
          }
          if (\#(navigate ? "true" : "false")) {
            const links = [...document.querySelectorAll(gemini
              ? 'nav a,aside a,nav button,aside button,[role="menuitem"],[role="tab"],button[aria-label]'
              : 'a[href],button,[role="button"],[role="link"],[role="menuitem"],[role="tab"],[data-sidebar="menu-button"]')].filter(visible);
            const open = (pattern, key) => {
              const matches = links.filter(n => {
                if (!(pattern.test(label(n)) || (!gemini && pattern.test((n.innerText || "").trim()))) ||
                    n.disabled || n.getAttribute("aria-selected") === "true" || n.getAttribute("aria-current") === "page") return false;
                if (!gemini && (n.form || n.closest('[role="dialog"],[data-message-id],[contenteditable]'))) return false;
                if (!n.href) return true;
                const url = new URL(n.href);
                return url.origin === location.origin && url.href !== location.href &&
                  (gemini || /^\/dashboard(\/|$)/.test(url.pathname));
              });
              if (matches.length !== 1 || (matches[0].dataset.tmOpened && !\#(retry ? "true" : "false"))) return false;
              matches[0].dataset.tmOpened = key;
              matches[0].click();
              return true;
            };
            if (!gemini && links.some(n => billing.test(label(n)) || billing.test((n.innerText || "").trim()))) {
              open(billing, "usage");
            } else if (!open(usage, "usage") && gemini) open(/^(settings(?: & help)?|einstellungen(?: und hilfe)?)$/i, "settings");
          }
          return result("");
        })()
        """#
    case .claude:
        return """
        (() => {
          const textParts = (node, seen = new Set()) => {
            if (!node || seen.has(node)) return [];
            seen.add(node);
            const parts = [];
            if (node.nodeType === Node.TEXT_NODE) {
              const value = (node.nodeValue || '').trim();
              if (value) parts.push(value);
              return parts;
            }
            if (node.nodeType !== Node.ELEMENT_NODE && node.nodeType !== Node.DOCUMENT_NODE && node.nodeType !== Node.DOCUMENT_FRAGMENT_NODE) {
              return parts;
            }
            if (node.matches && node.matches('script, style, noscript, template')) {
              return parts;
            }
            const label = node.getAttribute ? (node.getAttribute('aria-label') || node.getAttribute('title') || node.getAttribute('placeholder')) : '';
            if (label && label.trim()) parts.push(label.trim());
            if (node.shadowRoot) parts.push(...textParts(node.shadowRoot, seen));
            for (const child of Array.from(node.childNodes || [])) {
              parts.push(...textParts(child, seen));
            }
            return parts;
          };
          const readableText = (root) => {
            if (!root) return "";
            const clone = root.cloneNode(true);
            clone.querySelectorAll('script, style, noscript, template').forEach(node => node.remove());
            const visible = clone.innerText || clone.textContent || "";
            return visible || Array.from(new Set(textParts(root))).join("\\n");
          };
          const roots = [document.body, document.documentElement].filter(Boolean);
          const bodyText = Array.from(new Set(roots.map(readableText).filter(Boolean))).join("\\n");
          const interesting = Array.from(document.querySelectorAll('main, main *, section, article, div, span, p, h1, h2, h3, button, [aria-label]'))
            .map(node => (node.innerText || node.textContent || node.getAttribute('aria-label') || '').trim())
            .filter(text => text.length > 0 && text.length < 320)
            .filter(text => /%\\s*(used|genutzt|verwendet|verbraucht)|Current session|Aktuelle Sitzung|All models|Alle Modelle|Sonnet only|Nur Sonnet|Sonnet|Extra usage|Zusätzliche Nutzung|Zusätzliche Verwendung|Monthly spend limit|Monatliches Ausgabenlimit|Current balance|Aktueller Kontostand|Guthaben|\\$\\s?\\d|€\\s?\\d|\\d[\\d.,]*\\s?€/i.test(text));
          return JSON.stringify({
            service: "\(service.rawValue)",
            pageTitle: document.title || "",
            url: location.href,
            bodyText,
            segments: Array.from(new Set(interesting)).slice(0, 200),
            bankedResetText: (document.body?.innerText || "").split(/\\n(?:Limit resets|Limit-Zurücksetzungen|Limit-Resets|Gespeicherte Resets)\\s*\\n/i)[1]?.split(/\\n(?:Extra usage|Usage credits|History of usage|Zusätzliche Nutzung)\\b/i)[0]?.trim() || null,
            pageTimeZone: Intl.DateTimeFormat().resolvedOptions().timeZone,
            links: []
          });
        })();
        """

    case .chatGPT:
        return """
        (() => {
          const visibleBody = document.body?.innerText || '';
          const resetHeading = /Usage limit resets|Banked resets|Gespeicherte Resets|Nutzungslimit-Zurücksetzungen/i.exec(visibleBody);
          const bankedResetText = resetHeading
            ? visibleBody.slice(resetHeading.index + resetHeading[0].length)
                .split(/\\n(?:Auto reload|Auto-reload credits|Usage breakdown|Credits usage history|Automatisches Aufladen)\\b/i)[0].trim()
            : null;
          // Detached clones lose line breaks and expose hidden, outdated cards.
          const rendered = node => node.getClientRects().length > 0;
          const cardTexts = Array.from(document.querySelectorAll('main section, main article, main div'))
            .filter(rendered)
            .map(node => node.innerText.trim())
            .filter(text => /usage limit|nutzungslimit|credits remaining|guthaben|remaining|verbleibend|resets|zurücksetz/i.test(text))
            .filter(text => text.length > 0 && text.length < 800);
          const interesting = Array.from(document.querySelectorAll('main, main *, section, article, div, span, button, h1, h2, h3'))
            .filter(rendered)
            .map(node => (node.innerText || '').trim())
            .filter(text => text.length > 0 && text.length < 320)
            .filter(text => /% remaining|% used|% verbleibend|% genutzt|usage limit|nutzungslimit|credits remaining|guthaben|codex|gpt-|weekly|wöchentlich|5-hour|5 hour|5-stunden|resets|zurücksetz/i.test(text));
          return JSON.stringify({
            service: "\(service.rawValue)",
            pageTitle: document.title || "",
            url: location.href,
            bodyText: visibleBody,
            segments: Array.from(new Set(interesting.concat(cardTexts))).slice(0, 240),
            links: [],
            bankedResetText,
            pageTimeZone: Intl.DateTimeFormat().resolvedOptions().timeZone
          });
        })();
        """

    case .openCodeGo:
        return """
        (() => {
          const readableText = (root) => {
            if (!root) return "";
            const clone = root.cloneNode(true);
            clone.querySelectorAll('script, style, noscript, template').forEach(node => node.remove());
            return clone.innerText || clone.textContent || "";
          };
          const consoleLimits = document.querySelector('section[aria-label="Go usage limits"]');
          const bodyText = readableText(consoleLimits || document.body);
          const usageItems = Array.from(consoleLimits ? consoleLimits.children : document.querySelectorAll('[data-slot="usage-item"]'))
            .map(node => (node.innerText || node.textContent || '').trim())
            .filter(text => text.length > 0 && text.length < 800);
          const interesting = Array.from(document.querySelectorAll('main, main *, section, article, div, span, p, h1, h2, h3'))
            .map(node => (node.innerText || node.textContent || '').trim())
            .filter(text => text.length > 0 && text.length < 320)
            .filter(text => /%|(?:rolling|5[- ]hour)\\s+usage|weekly\\s+usage|monthly\\s+usage|resets?\\s+in/i.test(text));
          const links = Array.from(document.querySelectorAll('a[href]'))
            .map(node => {
              try { return new URL(node.getAttribute('href'), location.href).href; } catch (_) { return ''; }
            })
            .filter(url => /https:\\/\\/opencode\\.ai\\/(?:(?:[a-z]{2}(?:-[a-z]{2,4})?\\/)?workspace\\/[^/]+|console\\/(?:org_|wrk_)[^/]+)\\/go(?:[/?#]|$)/i.test(url));
          return JSON.stringify({
            service: "\(service.rawValue)",
            pageTitle: document.title || "",
            url: location.href,
            bodyText: [bodyText].concat(usageItems).join("\\n"),
            segments: Array.from(new Set(interesting.concat(usageItems))).slice(0, 240),
            links: Array.from(new Set(links)).slice(0, 20)
          });
        })();
        """
    }
}

/// Resumes a continuation once, whichever of several main-actor tasks finishes first.
@MainActor
private final class OneShotResume {
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}
