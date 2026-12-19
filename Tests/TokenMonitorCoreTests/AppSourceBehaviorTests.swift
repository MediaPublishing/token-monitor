import Foundation
import Testing

struct AppSourceBehaviorTests {
    @Test func claudeOrganizationReadsStayAccountScopedAndDiagnosticsExcludeChoices() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let controller = try String(contentsOf: root.appendingPathComponent("Sources/TokenMonitorApp/ServiceSessionController.swift"), encoding: .utf8)
        let coordinator = try String(contentsOf: root.appendingPathComponent("Sources/TokenMonitorApp/SessionCoordinator.swift"), encoding: .utf8)
        let model = try String(contentsOf: root.appendingPathComponent("Sources/TokenMonitorApp/AppModel.swift"), encoding: .utf8)
        let settings = try String(contentsOf: root.appendingPathComponent("Sources/TokenMonitorApp/SettingsView.swift"), encoding: .utf8)
        let diagnostics = try String(contentsOf: root.appendingPathComponent("Sources/TokenMonitorApp/RefreshDiagnosticsPrivacy.swift"), encoding: .utf8)
        #expect(coordinator.contains("claudeOrganizationID: account.claudeOrganizationID"))
        #expect(coordinator.contains("self?.onClaudeOrganizationsDiscovered?(accountID, organizations)"))
        #expect(model.contains("self.accounts[index].claudeOrganizations != organizations"))
        #expect(model.contains("sessionCoordinator.setClaudeOrganizationID(organizationID, for: accountID)"))
        #expect(model.contains("refresh(accountID, trigger: .manual, force: true)"))
        #expect(settings.contains("(current.claudeOrganizations?.count ?? 0) >= 2 || current.claudeOrganizationID != nil"))
        #expect(model.contains("dashboardState.services[statusIndex].snapshot = nil"))
        #expect(model.contains("forgetClaudeOrganizations(for: accountID)"))
        let resetCheck = try #require(controller.range(of: "await checkReset(snapshot)"))
        let discovery = try #require(controller.range(of: "await discoverClaudeOrganizations(loadToken: loadToken)"))
        #expect(controller.contains("Date().timeIntervalSince(last) < 3600"))
        #expect(resetCheck.lowerBound < discovery.lowerBound)
        #expect(settings.contains("Menu(\"Organization\")"))
        #expect(settings.contains("Automatic (active in Claude)"))
        let selectedRead = try #require(controller.range(of: "if service == .claude, claudeOrganizationID != nil"))
        let resetLoading = try #require(controller.range(of: "if service.supportsResetGrants, snapshot.bankedResets == nil,"))
        #expect(selectedRead.lowerBound < resetLoading.lowerBound)
        #expect(controller.contains("readClaudeUsage(loadToken: loadToken, discoveryOnly: true)"))
        #expect(controller.contains("if claudeOrganizationID == nil {\n                snapshot.bankedResets = BankedResetParser.parse"))
        for unsafe in ["claudeOrganizationID", "claudeOrganizations", "ClaudeOrganization", "claudeUsage?.organizations", "claudeUsage?.windows"] {
            #expect(!diagnostics.contains(unsafe))
        }
    }

    @Test func debugExportsUseOneAllowlistedRendererWithoutAccountNamesOrProviderErrors() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let model = try String(contentsOf: root.appendingPathComponent("Sources/TokenMonitorApp/AppModel.swift"), encoding: .utf8)
        let report = model.components(separatedBy: "private func makeDebugReport() -> String {")[1]
            .components(separatedBy: "private func relativeDateText")[0]
        #expect(report.contains("RefreshDiagnosticsReport.render"))
        for unsafe in ["account.name", "accountName", "diagnosticsText", "stateDescription", "bodyPreview", "record.url"] {
            #expect(!report.contains(unsafe))
        }
        let settings = try String(contentsOf: root.appendingPathComponent("Sources/TokenMonitorApp/SettingsView.swift"), encoding: .utf8)
        #expect(settings.contains("Button(\"Save Debug Report\")"))
        #expect(settings.contains("model.saveDebugReport()"))
        #expect(settings.contains("Button(\"Save Performance Report\")"))
    }
    @Test func providerLogosKeepVectorResourcesAndNativeDisplayScale() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/TokenMonitorApp/ProviderLogoView.swift"), encoding: .utf8)
        #expect(source.contains("withExtension: \"pdf\""))
        #expect(source.contains("NSImageView"))
        #expect(source.contains(".scaleProportionallyUpOrDown"))
        #expect(source.contains("image.isTemplate = service == .chatGPT"))
        #expect(source.contains("CGSize(width: size, height: size)"))
        #expect(!source.contains("Image(nsImage: image)"))
        for name in ["openai", "claude", "opencode", "opencode-dark"] {
            let url = root.appendingPathComponent("Sources/TokenMonitorApp/Resources/ProviderLogos/\(name).pdf")
            let data = try Data(contentsOf: url)
            #expect(data.starts(with: Data("%PDF-".utf8)))
            let objects = String(decoding: data, as: UTF8.self)
            #expect(!objects.contains("/Subtype /Image"))
        }
    }

    @Test func toolbarFocusOutlineOnlyAppearsForKeyboardInput() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let header = try String(contentsOf: root.appendingPathComponent("Sources/TokenMonitorApp/PopoverHeaderView.swift"), encoding: .utf8)
        #expect(header.contains("@FocusState private var focusedControl: String?"))
        #expect(header.contains(".focused($focusedControl, equals: systemImage)"))
        #expect(header.contains(".focusEffectDisabled()"))
        #expect(header.contains("@State private var showsKeyboardFocus = false"))
        #expect(header.contains("let hasKeyboardFocus = showsKeyboardFocus && focusedControl == systemImage"))
        #expect(header.contains(".strokeBorder("))
        #expect(header.contains("lineWidth: hasKeyboardFocus ? 2 : 1"))
        #expect(header.contains(".accessibilityAddTraits(isSelected ? .isSelected : [])"))
        #expect(header.contains(".frame(width: 28, height: 28)"))
        #expect(header.contains("event.window === window"))
        #expect(header.contains("self.onInput(event.type == .keyDown)"))
        #expect(header.contains("return event"))
        #expect(header.contains("static func dismantleNSView"))
        #expect(header.contains("NSEvent.removeMonitor(monitor)"))
        #expect(header.contains("NSWindow.didResignKeyNotification"))
        #expect(!header.contains("addGlobalMonitor"))
    }

    @Test func localInstallationDoesNotTrashTheInstalledAppOrTouchSignInData() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("scripts/install-local-app.sh"), encoding: .utf8)
        #expect(script.contains("mv \"$TARGET\" \"$PREVIOUS\""))
        #expect(script.contains("codesign --verify --deep --strict"))
        #expect(script.contains("--check"))
        for unsafe in ["trash ", "rm ", "removeData", "httpCookieStore", "accounts.json", "Library/WebKit"] {
            #expect(!script.contains(unsafe))
        }
    }

    @Test func analyticsUsesTheSameEnglishInterfaceAsCapacityAndSettings() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let files = ["Sources/TokenMonitorApp/ProjectAnalyticsView.swift",
                     "Sources/TokenMonitorApp/ProjectAnalyticsModel.swift",
                     "Sources/TokenMonitorApp/PopoverHeaderView.swift",
                     "Sources/TokenMonitorApp/SettingsView.swift",
                     "Sources/TokenMonitorCore/AnalyticsLogScanner.swift",
                     "Sources/TokenMonitorCore/ProjectAnalytics.swift"]
        let sources = try files.map { try String(contentsOf: root.appendingPathComponent($0), encoding: .utf8) }
        let combined = sources.joined(separator: "\n")
        for label in ["Capacity", "Analysis", "Project usage", "Projects", "Topics", "Show analysis",
                      "Incomplete coverage", "Unassigned", "Local logs"] {
            #expect(combined.contains(label))
        }
        for label in ["Kapazität", "Analyse", "Projektanalyse", "Projekte", "Themen", "Zuordnung",
                      "Lokale Protokolle", "Nicht zugeordnet", "Aktualisiert", "Erfassung unvollständig"] {
            #expect(!combined.contains("\"\(label)"))
        }
    }

    @Test func sharedPopoverShellOwnsScrollingAndIconNavigationWithoutChangingAccountCode() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let view = try String(contentsOf: root.appendingPathComponent("Sources/TokenMonitorApp/ProjectAnalyticsView.swift"), encoding: .utf8)
        let shell = try String(contentsOf: root.appendingPathComponent("Sources/TokenMonitorApp/PopoverRootView.swift"), encoding: .utf8)
        let header = try String(contentsOf: root.appendingPathComponent("Sources/TokenMonitorApp/PopoverHeaderView.swift"), encoding: .utf8)
        #expect(!view.contains("DashboardTabsView"))
        #expect(!view.contains("ScrollView"))
        #expect(!view.contains("height: model.desiredPopoverHeight()"))
        #expect(shell.components(separatedBy: "ScrollView {").count == 2)
        #expect(shell.contains(".scrollDisabled(!layout.scrolls)"))
        #expect(shell.contains(".fixedSize(horizontal: false, vertical: true)"))
        #expect(header.contains("if analytics.enabled"))
        for symbol in ["arrow.clockwise", "chart.bar.xaxis", "chart.pie", "gearshape", "xmark"] {
            #expect(header.contains("\"\(symbol)\""))
        }
        for label in ["Period", "Grouping"] {
            #expect(view.contains(".accessibilityLabel(\"\(label)\")"))
        }
        let model = try String(contentsOf: root.appendingPathComponent("Sources/TokenMonitorApp/ProjectAnalyticsModel.swift"), encoding: .utf8)
        #expect(model.contains("\"projectAnalyticsEnabled\": false"))
        #expect(!model.contains("SessionCoordinator"))
        #expect(!model.contains("URLSession"))
    }
    @Test func syntheticAnalyticsAppStaysInsideHiddenBuildDirectory() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("scripts/build-analytics-qa.sh"), encoding: .utf8)
        #expect(script.contains("APP=\"$ROOT/.build/analytics-qa/AnalyticsQA.app\""))
        #expect(!script.contains("$ROOT/dist/AnalyticsQA.app"))
    }
    @Test func popoverSizingWaitsForPublishedStateToBeCommitted() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/AppDelegate.swift"),
            encoding: .utf8
        )
        #expect(source.contains("Publishers.CombineLatest(model.$dashboardState, model.$hiddenAccountIDs)\n            .receive(on: RunLoop.main)"))
        #expect(source.contains("model.$showUsageDetails\n        )\n            .receive(on: RunLoop.main)"))
    }

    @Test func menuBarAccountChangesRenderCommittedStateWithoutAccountRefresh() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let delegate = try String(contentsOf: root.appendingPathComponent("Sources/TokenMonitorApp/AppDelegate.swift"), encoding: .utf8)
        let model = try String(contentsOf: root.appendingPathComponent("Sources/TokenMonitorApp/AppModel.swift"), encoding: .utf8)
        let settings = try String(contentsOf: root.appendingPathComponent("Sources/TokenMonitorApp/SettingsView.swift"), encoding: .utf8)
        #expect(delegate.contains("menuBarAccountSubscription = model.$menuBarAccountSelection\n            .receive(on: RunLoop.main)"))
        #expect(delegate.contains("model.$openCodeGoEnabled\n        )\n        .receive(on: RunLoop.main)"))
        #expect(delegate.contains("model.statusMenuAccountLayout"))
        #expect(delegate.contains("accounts.enumerated()"))
        #expect(delegate.contains("guard let position = layout.position(at: index) else { continue }"))
        #expect(delegate.contains("offset + 1"))
        let start = try #require(model.range(of: "func setMenuBarAccount("))
        let end = try #require(model.range(of: "func openUsagePageInDefaultBrowser", range: start.upperBound..<model.endIndex))
        let selectionMethods = model[start.lowerBound..<end.lowerBound]
        #expect(!selectionMethods.contains("refresh("))
        #expect(!selectionMethods.contains("openLogin("))
        #expect(!selectionMethods.contains("sessionCoordinator"))
        #expect(model.contains("legacyAccountIDs:"))
        #expect(settings.contains("Add to menu bar"))
        #expect(settings.contains("Hide from menu bar"))
        #expect(delegate.contains("menuBarArrangementSubscription = model.$statusMenuAccountArrangement\n            .receive(on: RunLoop.main)"))
        #expect(settings.contains("Picker(\"Bar layout\", selection: statusMenuAccountArrangementBinding)"))
        let layoutStart = try #require(model.range(of: "func setStatusMenuAccountArrangement("))
        let layoutEnd = try #require(model.range(of: "func setShowUsageDetails", range: layoutStart.upperBound..<model.endIndex))
        let layoutSetter = model[layoutStart.lowerBound..<layoutEnd.lowerBound]
        #expect(layoutSetter.contains("UserDefaults.standard.set(arrangement.rawValue"))
        #expect(!layoutSetter.contains("refresh("))
        #expect(!layoutSetter.contains("openLogin("))
        #expect(!layoutSetter.contains("storeMenuBarSelection"))
    }

    @Test func refreshIndicatorStaysInsideTheFixedSizeButton() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let view = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/DashboardPopoverView.swift"),
            encoding: .utf8
        )
        let label = try #require(view.range(of: "} label: {"))
        let buttonEnd = try #require(view.range(of: ".buttonStyle(.bordered)", range: label.upperBound..<view.endIndex))
        let buttonLabel = view[label.upperBound..<buttonEnd.lowerBound]
        #expect(buttonLabel.contains("ProgressView()"))
        #expect(buttonLabel.contains(".frame(width: 24, height: 24)"))
        #expect(buttonLabel.contains(".opacity(isRefreshing ? 0 : 1)"))
        #expect(view.components(separatedBy: "ProgressView()").count == 2)
        #expect(!view.contains("if case .refreshing = status.refreshState {\n                ProgressView()"))
        #expect(view.contains(".help(metric.subtitle ?? subtitle)"))
    }

    @Test func automaticChatGPTRefreshDoesNotOrderAWindowToTheFront() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let loginWindowController = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/ServiceLoginWindowController.swift"),
            encoding: .utf8
        )
        let sessionController = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/ServiceSessionController.swift"),
            encoding: .utf8
        )
        let appModel = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/AppModel.swift"),
            encoding: .utf8
        )

        #expect(!loginWindowController.contains("orderFrontRegardless"))
        #expect(!loginWindowController.contains("removeData(ofTypes:"))
        #expect(!sessionController.contains("browserController.loadUsagePage()"))
        #expect(!sessionController.contains("WKWebsiteDataStore(forIdentifier:"))
        #expect(sessionController.contains("dataStore: WKWebsiteDataStore = .default()"))
        #expect(!sessionController.contains("beginBackgroundRefreshPresentationIfNeeded"))
        #expect(!sessionController.contains("endBackgroundPresentationIfNeeded"))
        #expect(sessionController.contains("decidePolicyFor navigationAction"))
        #expect(sessionController.contains("createWebViewWith configuration"))
        #expect(sessionController.contains("javaScriptCanOpenWindowsAutomatically = false"))
        #expect(sessionController.contains("recordBlockedNavigation"))
        #expect(sessionController.contains("allowsEmbeddedWebNavigation"))
        #expect(appModel.contains("shouldSkipAutomaticRefresh"))
        #expect(appModel.contains("dashboardState.account(accountID)?.shouldSkipAutomaticRefresh(trigger: trigger)"))
    }

    @Test func remainingProgressBarsUseThresholdColors() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let dashboardView = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/DashboardPopoverView.swift"),
            encoding: .utf8
        )
        let appDelegate = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/AppDelegate.swift"),
            encoding: .utf8
        )

        #expect(dashboardView.contains("if progress >= 0.75"))
        #expect(dashboardView.contains("if progress >= 0.5"))
        #expect(dashboardView.contains("if progress >= 0.25"))
        #expect(dashboardView.contains("return .red"))
        #expect(dashboardView.contains("1 - clamped"))
        #expect(dashboardView.contains("ProgressTrack(progress: progress, tint: tintColor)"))
        #expect(dashboardView.contains("Text(displayValueText)"))
        #expect(dashboardView.contains("isUsedPercentageMetric"))
        #expect(dashboardView.contains("% remaining"))
        #expect(!dashboardView.contains("showsProgressPercentage"))
        #expect(!dashboardView.contains("ScrollView"))
        #expect(dashboardView.contains("ServiceSectionView(status: status)"))
        #expect(dashboardView.contains("count: 3"))
        #expect(dashboardView.contains("Image(systemName: status.needsLogin ? \"person.crop.circle.badge.plus\" : \"arrow.clockwise\")"))
        #expect(dashboardView.contains("if status.needsLogin {"))
        #expect(dashboardView.contains("StatusLink(service: status.service)"))
        #expect(dashboardView.contains("minHeight: 58"))
        #expect(dashboardView.contains("model.showUsageDetails"))
        #expect(!dashboardView.contains("desiredPopoverHeight"))
        #expect(dashboardView.contains("ProviderLogoView(service: status.service)"))
        #expect(dashboardView.contains("extra-usage-spend"))
        #expect(dashboardView.contains("monthly-spend-limit"))
        #expect(dashboardView.contains("current-balance"))
        #expect(dashboardView.contains("monthly-limit-balance"))
        #expect(dashboardView.contains("Monthly limit / Balance"))
        #expect(appDelegate.contains("model.statusMenuUsesColor"))
        #expect(appDelegate.contains("model.statusMenuShowsPercentages"))
        #expect(appDelegate.contains("showsBothLimits ? 74 : 56"))
        #expect(appDelegate.contains("model.statusMenuShowsPercentages ? 21 : 18"))
        #expect(appDelegate.contains("rowCount > 2 ? 4 : 5"))
        #expect(appDelegate.contains("model.statusMenuAccounts"))
        #expect(appDelegate.contains("for scale in [1, 2]"))
        #expect(!appDelegate.contains("image.lockFocus()"))
        #expect(appDelegate.contains("model.statusMenuScores(for: account.accountID)"))
        #expect(appDelegate.contains("model.$statusMenuLimitDisplay"))
        #expect(appDelegate.contains("drawCombinedBar"))
        #expect(appDelegate.contains("drawStatusPair"))
        #expect(appDelegate.contains("let rowHeight"))
        #expect(appDelegate.contains("let barHeight"))
        #expect(appDelegate.contains("drawStatusValue"))
        #expect(appDelegate.contains("button.effectiveAppearance"))
        #expect(appDelegate.contains("statusBarForegroundColor"))
        #expect(appDelegate.contains("availableUpdate == nil ? \"\" : \" Update\""))
        #expect(appDelegate.contains("if score >= 0.75 { return .systemGreen }"))
        #expect(appDelegate.contains("if score >= 0.5 { return .systemMint }"))
        #expect(appDelegate.contains("if score >= 0.25 { return .systemOrange }"))
        #expect(!dashboardView.contains("localizedCaseInsensitiveContains(\"remaining\") {\n            return .green"))
    }

    @Test func debugReportingRequiresExplicitModeAndUsesDrafts() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let appModel = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/AppModel.swift"),
            encoding: .utf8
        )
        let diagnosticsStore = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/DiagnosticsStore.swift"),
            encoding: .utf8
        )
        let settingsView = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/SettingsView.swift"),
            encoding: .utf8
        )
        let appDelegate = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/AppDelegate.swift"),
            encoding: .utf8
        )

        #expect(appModel.contains("Keys.debugModeEnabled: false"))
        #expect(appModel.contains("Keys.statusMenuUsesColor: true"))
        #expect(appModel.contains("Keys.statusMenuShowsPercentages: false"))
        #expect(appModel.contains("Keys.statusMenuLimitDisplay: StatusMenuLimitDisplay.total.rawValue"))
        #expect(appModel.contains("case both"))
        #expect(!appModel.contains("showUsageDetails ? 650 : 540"))
        #expect(appModel.contains("popoverMaximumHeight"))
        #expect(appModel.contains("snapshot.statusMenuSessionScore, snapshot.statusMenuTotalScore"))
        #expect(appDelegate.contains("Menu bar: Session / Total"))
        #expect(appModel.contains("Keys.showUsageDetails: false"))
        #expect(!appModel.contains("dashboardShowsProgressPercentages"))
        #expect(appModel.contains("openGitHubDebugReportDraft"))
        #expect(appModel.contains("openEmailDebugReportDraft"))
        #expect(diagnosticsStore.contains("guard isEnabled else"))
        #expect(settingsView.contains("Enable debug mode"))
        #expect(settingsView.contains("Status menu"))
        #expect(settingsView.contains("Use colored status bars"))
        #expect(settingsView.contains("Menu bar percentages"))
        #expect(settingsView.contains("Limit display"))
        #expect(settingsView.contains("pickerStyle(.segmented)"))
        #expect(settingsView.contains("Show usage details"))
        #expect(!settingsView.contains("Show percentages in dashboard bars"))
        #expect(settingsView.contains("GitHub Issue Draft"))
        #expect(settingsView.contains("Email Draft"))
        #expect(appDelegate.contains("drawStatusValue"))
    }

    @Test func claudeExtractionHandlesEmptyAndLocalizedDomText() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let sessionController = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/ServiceSessionController.swift"),
            encoding: .utf8
        )
        #expect(sessionController.contains("emptyUsagePage"))
        #expect(sessionController.contains("Usage page returned no readable text"))
        #expect(sessionController.contains("document.documentElement"))
        #expect(sessionController.contains("shadowRoot"))
        #expect(sessionController.contains("aria-label"))
        #expect(sessionController.contains("Aktuelle Sitzung"))
        #expect(sessionController.contains("€"))
    }

    @Test func reconnectRecoversFromAStuckProviderRefresh() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let appModel = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/AppModel.swift"),
            encoding: .utf8
        )
        let sessionCoordinator = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/SessionCoordinator.swift"),
            encoding: .utf8
        )
        let sessionController = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/ServiceSessionController.swift"),
            encoding: .utf8
        )

        #expect(appModel.contains("pendingForcedRefreshes"))
        #expect(appModel.contains("sessionCoordinator.cancelRefresh(accountID: accountID)"))
        #expect(appModel.contains("catch is CancellationError"))
        #expect(sessionCoordinator.contains("func cancelRefresh(service: ServiceKind)"))
        #expect(sessionController.contains("func cancelRefresh()"))
        #expect(sessionController.contains("scheduleRefreshTimeout"))
        #expect(sessionController.contains("Usage page refresh timed out"))
    }

    @Test func chatGPTLoginDoesNotReloadOrTreatAuthNavigationAsSuccessfulSignIn() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let loginController = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/ServiceLoginWindowController.swift"),
            encoding: .utf8
        )

        #expect(!loginController.contains("reloadUsagePageAfterBlankLoad"))
        #expect(!loginController.contains("didEnterChatGPTAuthenticationFlow"))
        #expect(loginController.contains("ChatGPTLoginNavigation.connectionURL"))
        #expect(loginController.contains("didStartProvisionalNavigation"))
        #expect(loginController.contains("navigationToken == currentNavigationToken"))
        #expect(loginController.contains("hasAuthenticatedSession: readiness.hasAuthenticatedSession"))
        #expect(loginController.contains("webView.callAsyncJavaScript"))
        #expect(loginController.contains("guard !readiness.hasLoginControls else { continue }"))
        #expect(loginController.contains("hasAccountMenu"))
        #expect(loginController.contains("&& !hasLoginControls &&"))
        #expect(loginController.contains("#selector(readUsageAfterSignIn)"))
    }

    @Test func firstChatGPTRefreshAfterLoginUsesTheAuthenticatedLoginPage() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let sessionController = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/ServiceSessionController.swift"),
            encoding: .utf8
        )

        #expect(sessionController.contains("useAuthenticatedLoginPageForNextRefresh"))
        #expect(sessionController.contains("snapshotFromAuthenticatedLoginPage"))
        #expect(sessionController.contains("browserController.evaluateJavaScript(extractionScript(for: service))"))
        #expect(sessionController.contains("useAuthenticatedLoginPageForNextRefresh = true"))
        #expect(sessionController.contains("useAuthenticatedLoginPageForNextRefresh = false"))
        #expect(sessionController.contains("self?.service == .chatGPT || self?.service == .openCodeGo"))
        #expect(sessionController.contains("lastSnapshot?.url"))
        #expect(sessionController.contains("openCodeGoWorkspaceURL = nil"))
        #expect(sessionController.contains("showWindowAndActivate(usageURL: refreshURL)"))
    }

    @Test func openCodeGoIsOptInAndHiddenUntilItHasASnapshot() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let appModel = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/AppModel.swift"),
            encoding: .utf8
        )
        let settingsView = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/SettingsView.swift"),
            encoding: .utf8
        )
        let sessionController = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/ServiceSessionController.swift"),
            encoding: .utf8
        )
        let loginController = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/ServiceLoginWindowController.swift"),
            encoding: .utf8
        )

        #expect(appModel.contains("Keys.openCodeGoEnabled: false"))
        #expect(appModel.contains("openCodeGoEnabled && (status.snapshot != nil || !status.isPrimary)"))
        #expect(appModel.contains("service != .openCodeGo || openCodeGoEnabled"))
        #expect(settingsView.contains("service.displayName"))
        #expect(settingsView.contains("model.providerSettingsServices(for: service)"))
        #expect(sessionController.contains("extract.openCodeGoWorkspaceURL"))
        #expect(sessionController.contains("OpenCodeGoUsageParser()"))
        #expect(loginController.contains("isOpenCodeGoWorkspaceURL(currentURL)"))
        #expect(loginController.contains("hasSubscriptionMessage"))
        #expect(loginController.contains("while !Task.isCancelled"))
        #expect(loginController.contains("window?.isVisible == true"))
        #expect(loginController.contains("OpenCodeGoNavigation.consoleUsageURL"))
        #expect(sessionController.contains("OpenCodeGoNavigation.consoleUsageURL"))
        #expect(sessionController.contains("section[aria-label=\"Go usage limits\"]"))
    }

    @Test func providersCanDisconnectOrSwitchAccountsWithoutClearingOtherProviders() throws {
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let appModel = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/AppModel.swift"),
            encoding: .utf8
        )
        let settingsView = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/SettingsView.swift"),
            encoding: .utf8
        )
        let sessionController = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/ServiceSessionController.swift"),
            encoding: .utf8
        )
        let loginController = try String(
            contentsOf: rootURL.appendingPathComponent("Sources/TokenMonitorApp/ServiceLoginWindowController.swift"),
            encoding: .utf8
        )

        #expect(settingsView.contains("Switch account..."))
        #expect(settingsView.contains("Disconnect"))
        #expect(settingsView.contains("model.openLogin(accountID: status.accountID, replacingExistingSession: true)"))
        #expect(appModel.contains("func disconnect(_ service: ServiceKind)"))
        #expect(appModel.contains("replacingExistingSession: true"))
        #expect(sessionController.contains("websiteDataBelongsToService"))
        #expect(sessionController.contains("record.displayName"))
        #expect(sessionController.contains("cookie.domain"))
        #expect(sessionController.contains("serviceWebsiteHosts"))
        #expect(sessionController.contains("openai.com"))
        #expect(sessionController.contains("anthropic.com"))
        #expect(sessionController.contains("opencode.ai"))
        #expect(!sessionController.contains("google.com"))
        #expect(!sessionController.contains("removeData(ofTypes: dataTypes, modifiedSince:"))
        #expect(loginController.contains("forcesGoogleAccountSelection = true"))
        #expect(loginController.contains("prompt"))
        #expect(loginController.contains("select_account"))
        #expect(loginController.contains("login_hint"))
        #expect(loginController.contains("authuser"))
        #expect(loginController.contains("accounts.google.com"))
        #expect(settingsView.contains("model.disconnect(accountID: status.accountID)"))
        #expect(settingsView.contains("model.addAccount(for: service)"))
        #expect(settingsView.contains("model.openLogin(accountID: status.accountID)"))
        #expect(settingsView.contains("model.renameAccount(id, to: draftAccountName)"))
        #expect(!sessionController.contains("controller.onPageFinishedLoading"))
        #expect(!sessionController.contains("controller.onNavigationFailure"))
    }
}
