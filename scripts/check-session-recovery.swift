import AppKit
import Foundation
import TokenMonitorCore
import WebKit

@MainActor final class FixtureWebView: WKWebView {
    var fixtureURL: URL
    var loadCount = 0
    var holdJavaScript = false
    var extractedWhileLoading = false
    var apiPayload: String?
    var apiReadCount = 0
    var apiArguments: [[String: Any]] = []
    var apiReadStartedAt: ContinuousClock.Instant?
    var holdAPI = false
    var apiCompletions: [CheckedContinuation<String, Error>] = []
    var completions: [@MainActor @Sendable (Any?, Error?) -> Void] = []

    init(configuration: WKWebViewConfiguration, url: URL) {
        fixtureURL = url
        super.init(frame: NSRect(x: 0, y: 0, width: 1440, height: 2200), configuration: configuration)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func load(_ request: URLRequest) -> WKNavigation? {
        loadCount += 1
        return super.load(URLRequest(url: fixtureURL, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData))
    }

    override func evaluateJavaScript(_ javaScriptString: String,
        completionHandler: (@MainActor @Sendable (Any?, Error?) -> Void)? = nil) {
        extractedWhileLoading = extractedWhileLoading || isLoading
        if holdJavaScript, let completionHandler { completions.append(completionHandler) }
        else { super.evaluateJavaScript(javaScriptString, completionHandler: completionHandler) }
    }

}

@MainActor final class ChatGPTFixtureView: WKWebView {
    var html = ""
    var requests: [URL] = []
    var policies: [URLRequest.CachePolicy] = []
    override func load(_ request: URLRequest) -> WKNavigation? {
        guard let url = request.url else { return nil }
        requests.append(url)
        policies.append(request.cachePolicy)
        return loadHTMLString("<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'\">" + html,
                              baseURL: URL(string: "https://chatgpt.com/settings/usage"))
    }
}

@MainActor final class GrokFixtureView: WKWebView {
    var requests: [URL] = []
    var repeatRedirect = true

    override func load(_ request: URLRequest) -> WKNavigation? {
        guard let url = request.url else { return nil }
        requests.append(url)
        guard url == ServiceKind.grok.usageURL else { return nil }
        if repeatRedirect { return feed() }
        return loadHTMLString("""
            <div><a href="/dashboard/usage" onclick="event.preventDefault();document.querySelector('#teaser').hidden=true;document.querySelector('#usage').hidden=false">Usage &amp; Billing</a></div>
            <div id="teaser"><div>Weekly included usage</div><p>Resets Dec 19, 2026 (UTC)</p></div>
            <div id="usage" hidden><h1>Usage &amp; Billing</h1>
              <div><div>Weekly included usage</div><button>Upgrade</button>
                <div><span>1</span><span>%</span><span>used</span></div>
                <div>Grok Bot 1%</div><div>Resets Dec 19, 2026 (UTC)</div></div>
              <div>Additional usage<br>$0.00 used this month<br>Resets Jan 1, 2027 (UTC)<br>Buy credits</div>
            </div>
            """, baseURL: url)
    }

    @discardableResult func feed() -> WKNavigation? {
        loadHTMLString("<main>Usage<br>Weekly<br>22% used</main>", baseURL: URL(string: "https://x.com/home"))
    }
}

@MainActor final class RecoveryProof: NSObject, NSApplicationDelegate {
    final class Fixtures {
        var views: [FixtureWebView] = []
        var path = "/hang"
    }
    let root: URL
    let output: URL
    var failures: [String] = []
    var checks = 0
    var results: [[String: Any]] = []

    init(root: URL, output: URL) { self.root = root; self.output = output }

    func check(_ condition: Bool, _ label: String) {
        checks += 1
        if !condition { failures.append(label) }
        results.append(["passed": condition, "check": label])
        print("\(condition ? "PASS" : "FAIL"): \(label)")
        fflush(stdout)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do { try await run() }
            catch { failures.append("Unexpected error: \(error)"); print("ERROR: \(error)") }
            print("RESULT: \(checks) checks, \(failures.count) failures")
            if let data = try? JSONSerialization.data(withJSONObject: ["checks": results, "failures": failures], options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: output.appendingPathComponent("result.json"))
            }
            fflush(stdout)
            exit(failures.isEmpty ? 0 : 1)
        }
    }

    func checkGrokConnection() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = GrokFixtureView(frame: NSRect(x: 0, y: 0, width: 900, height: 600), configuration: configuration)
        var connections = 0
        let login = ServiceLoginWindowController(service: .grok, dataStore: configuration.websiteDataStore,
            onAuthenticated: { connections += 1 }, webViewFactory: { _ in view })
        view.loadHTMLString("<p>Sign in</p>", baseURL: URL(string: "https://x.com/i/flow/login"))
        try await Task.sleep(for: .seconds(2))
        check(view.requests.isEmpty && connections == 0, "Grok leaves sign-in untouched")
        view.feed()
        try await Task.sleep(for: .seconds(4))
        check(view.requests == [ServiceKind.grok.usageURL] && connections == 0, "X feed returns once and never counts as usage")
        func findButton(_ root: NSView) -> NSButton? {
            if let button = root as? NSButton, button.title == "Open Grok dashboard" { return button }
            for child in root.subviews {
                if let button = findButton(child) { return button }
            }
            return nil
        }
        let button = findButton(login.window!.contentView!)
        check(button != nil, "X fallback offers an explicit return to Grok")
        login.window?.contentView?.layoutSubtreeIfNeeded()
        if let banner = button?.superview,
           let bitmap = banner.bitmapImageRepForCachingDisplay(in: banner.bounds) {
            banner.cacheDisplay(in: banner.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("grok-return.png"))
        }
        view.repeatRedirect = false
        button?.performClick(nil)
        for _ in 0..<60 where connections == 0 { try await Task.sleep(for: .milliseconds(100)) }
        check(view.requests.count == 2 && connections == 1, "Open Grok dashboard selects Usage and connects exactly once")
        let payload = try await login.evaluateJavaScript(extractionScript(for: .grok))
        let extract = try JSONDecoder().decode(ServicePageExtract.self, from: Data(payload.utf8))
        let snapshot = try? DashboardUsageParser(service: .grok).parse(extract: extract, now: .now)
        check(snapshot?.statusMenuTotalScore == 0.99, "Grok handoff reports 99% remaining, not feed percentages")
        check(snapshot?.metrics.first?.subtitle == "Resets Dec 19, 2026 (UTC)", "Grok keeps weekly reset past the product split")
        check(!extract.bodyText.contains("Jan 1") && !extract.bodyText.contains("Buy credits"), "monthly charges excluded from extraction")
        login.finishAuthenticationRead()
        login.prepareForAuthentication(onAuthenticated: { connections += 1 }, onDismissed: {})
        view.feed()
        try await Task.sleep(for: .milliseconds(500))
        _ = login.windowShouldClose(login.window!)
        try await Task.sleep(for: .seconds(2))
        check(view.requests.count == 2 && connections == 1, "closing cancels X return and pending usage checks")
    }

    func checkResetPages() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 900), configuration: configuration)
        func load(_ service: ServiceKind, _ html: String) async throws {
            view.loadHTMLString("<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; script-src 'unsafe-inline'\">" + html,
                                baseURL: service.usageURL)
            for _ in 0..<100 {
                try await Task.sleep(for: .milliseconds(30))
                if !view.isLoading { return }
            }
            throw URLError(.timedOut)
        }
        func read(_ service: ServiceKind) async throws -> ServicePageExtract {
            let payload = try await view.evaluateJavaScript(extractionScript(for: service)) as! String
            return try JSONDecoder().decode(ServicePageExtract.self, from: Data(payload.utf8))
        }
        for service in [ServiceKind.gemini, .grok] {
            try await load(service, "<main><user-query>Usage limits<br>Weekly<br>99% used</user-query></main>")
            check(try await read(service).bodyText.isEmpty, "\(service) ignores chat content")
            try await load(service, "<main><section><h1>Usage limits</h1><h2>Weekly</h2><p>20% used</p><p>Resets Fri 5:00 AM</p></section></main>")
            let extract = try await read(service)
            let snapshot = try? DashboardUsageParser(service: service).parse(extract: extract, now: .now)
            check(snapshot?.statusMenuTotalScore == 0.8, "\(service) renders only the weekly reading")
            check(snapshot?.metrics.first?.displaySubtitle == "Reset: Fri 05:00", "\(service) extracts refill time")
        }
        try await load(.grok, "<div><span>Weekly included usage</span><p>1% used</p><p>30% used</p></div>")
        check(try await read(.grok).bodyText.isEmpty, "ambiguous Grok card is not a valid quota")
        try await load(.grok, "<div><span>Weekly included usage</span><p>Grok Bot 1%</p></div><div>Additional usage<br>33% used</div>")
        check(try await read(.grok).bodyText.isEmpty, "no borrowing the product or monthly value")
        for service in [ServiceKind.chatGPT, .claude] {
            let claude = service == .claude
            let heading = claude ? "Limit resets" : "Usage limit resets"
            let title = claude ? "Weekly reset" : "Full reset"
            let action = claude ? "Reset for free" : "Use reset"
            let expiry = "Expires " + Date().addingTimeInterval(240).ISO8601Format()
            let usage = claude ? "<p>All models</p><p>Resets Fri 4:00 AM</p><p>90% used</p>" : "<p>Weekly limit</p><p>10% left</p>"
            let html = """
            <main>\(usage)<h2>\(heading)</h2>
            <section><p>\(title)</p><p>\(expiry)</p>
            <button onclick="document.getElementById('confirm').showModal()">\(action)</button></section></main>
            <dialog id="confirm"><p>\(title)</p><button onclick="document.body.textContent='confirmed'">\(action)</button></dialog>
            """
            try await load(service, html)
            let extract = try await read(service)
            let parser: any UsageParsing = claude ? ClaudeUsageParser() : ChatGPTUsageParser()
            let snapshot = try parser.parse(extract: extract, now: .now)
            check(ResetRedemption.candidate(snapshot, now: .now) != nil, "\(service) extracts the free offer")
            let defaults = UserDefaults.standard
            let automation = ResetAutomation(defaults: defaults)
            let id = UUID()
            automation.setEnabled(false)
            await automation.check(snapshot, id: id, webView: view)
            check(try await view.evaluateJavaScript("document.querySelector('dialog').open") as? Bool == false, "disabled: no click")
            automation.setEnabled(true)
            for bad in [html.replacingOccurrences(of: title, with: "Other reset"),
                        html.replacingOccurrences(of: expiry, with: "Expires tomorrow"),
                        html.replacingOccurrences(of: action, with: "Buy instant reset"),
                        html.replacingOccurrences(of: "<section>", with: "<section>$10"),
                        html.replacingOccurrences(of: "<button ", with: "<button disabled ")] {
                try await load(service, bad)
                await automation.check(snapshot, id: id, webView: view)
                check(try await view.evaluateJavaScript("document.querySelector('dialog')?.open") as? Bool == false,
                      "\(service) refuses mismatched, paid or disabled reset")
            }
            for contents in ["10 USD<p>\(title)</p>", "Expires tomorrow<p>\(title)</p>",
                             "<p>Fable reset</p><p>\(expiry)</p>", "<p>\(title)</p><p>Fable reset</p>",
                             "<p>Not a \(title)</p>", "<p>\(title)</p><p>\(expiry)</p><p>Expires tomorrow</p>"] {
                let dialog = "<dialog id=\"confirm\">"
                try await load(service, html.replacingOccurrences(of: dialog + "<p>\(title)</p>", with: dialog + contents))
                let another = ResetAutomation(defaults: defaults)
                await another.check(snapshot, id: UUID(), webView: view)
                check(try await view.evaluateJavaScript("document.querySelector('dialog')?.open") as? Bool == true,
                      "\(service) refuses a changed or paid confirmation")
            }
            try await load(service, html)
            await automation.check(snapshot, id: id, webView: view)
            check(try await view.evaluateJavaScript("document.body.innerText") as? String == "confirmed",
                  "\(service) opens and confirms exact free reset in local fixture")
            check(automation.needsVerification(id), "requests new inventory")
            await automation.check(snapshot, id: id, webView: view)
            check(automation.messages[id]?.contains("not confirmed") == true, "unchanged inventory never reports success")
            try await load(service, html)
            await ResetAutomation(defaults: defaults).check(snapshot, id: id, webView: view)
            check(try await view.evaluateJavaScript("document.querySelector('dialog').open") as? Bool == false, "no second click after restart")
            let forgottenID = UUID()
            await automation.check(snapshot, id: forgottenID, webView: view)
            check(automation.messages[forgottenID] != nil, "reset attempt has a message before organization switch")
            automation.forget(forgottenID)
            check(automation.messages[forgottenID] == nil && !automation.needsVerification(forgottenID),
                  "organization switch clears reset message and verification")
            let noOffer = ServiceSnapshot(service: service, capturedAt: .now, pageTitle: "Usage", url: "", metrics: [])
            await automation.check(noOffer, id: forgottenID, webView: view)
            check(automation.messages[forgottenID] == nil, "organization switch forgets the pending reset")
            check(defaults.double(forKey: "lastFreeResetAttempt." + forgottenID.uuidString) > 0,
                  "forgetting an organization preserves the reset attempt guard")
            automation.setEnabled(false)
        }
    }

    func checkChatGPTRecovery() async throws {
        let store = WKWebsiteDataStore.nonPersistent()
        let weekly = "<dialog open><h2>Weekly limit</h2><p>Resets in 6d 7h</p><p>37% left</p></dialog>"
        let partial = "<dialog open><section><h2>Weekly limit</h2><p>Loading</p></section>"
            + "<section><h2>Code review weekly limit</h2><p>93% remaining</p></section><p>62,500 credits remaining</p></dialog>"
        var views: [ChatGPTFixtureView] = []
        let controller = ServiceSessionController(service: .chatGPT, diagnosticsStore: DiagnosticsStore(baseDirectory: output),
            dataStore: store, isolatedAccount: true, backgroundWebViewFactory: { configuration in
                let view = ChatGPTFixtureView(frame: NSRect(x: 0, y: 0, width: 900, height: 900), configuration: configuration)
                view.html = views.count == 1 ? weekly : partial
                views.append(view)
                return view
            })
        let first = try? await controller.refresh()
        check(first?.statusMenuTotalScore == 0.37 && first?.statusMenuSessionScore == nil
              && first?.metrics.first?.subtitle == "Resets in 6d 7h", "ChatGPT recovers a weekly-only dialog after a stuck page")
        check(views.count == 2 && views.allSatisfy { $0.requests.count == 1 && $0.configuration.websiteDataStore === store },
              "ChatGPT retries once with a fresh view and the identical account store")
        check(views.flatMap(\.policies) == [.useProtocolCachePolicy, .reloadIgnoringLocalAndRemoteCacheData],
              "ChatGPT respects HTTP caching on the initial navigation and forces revalidation on recovery")
        views.last?.html = "<main hidden><div>Weekly limit<br>100% left</div></main>" + weekly
        let next = try? await controller.refresh()
        check(next?.statusMenuTotalScore == 0.37 && views.count == 2, "manual ChatGPT refresh ignores hidden old limits without retrying")
        check(views.last?.policies.last == .useProtocolCachePolicy, "the next manual refresh starts with normal HTTP caching")
        let slowView = views.last!
        let previousLoads = slowView.requests.count
        slowView.html = "<title>Usage</title><body></body>"
        let delayed = Task { try await controller.refresh() }
        try await Task.sleep(for: .seconds(23))
        _ = try await slowView.evaluateJavaScript("document.body.innerHTML = '<h2>Weekly limit</h2><p>62% left</p>'")
        let slowResult = try? await delayed.value
        check(slowResult?.statusMenuTotalScore == 0.62 && views.count == 2 && slowView.requests.count == previousLoads + 1,
              "ChatGPT reads a document rendered after 23 seconds without discarding it or reloading")
        slowView.html = partial
        let incomplete = Task { try await controller.refresh() }
        try await Task.sleep(for: .seconds(15))
        _ = try await slowView.evaluateJavaScript("document.body.innerHTML = '<h2>Weekly limit</h2><p>58% left</p>'")
        let filled = try? await incomplete.value
        check(filled?.statusMenuTotalScore == 0.58 && views.count == 2 && slowView.requests.count == previousLoads + 2,
              "ChatGPT waits for a 15-second placeholder even alongside unrelated percentages and credits")
        slowView.html = "<title>Usage</title><body></body>"
        let cancelled = Task { try await controller.refresh() }
        try await Task.sleep(for: .milliseconds(500))
        controller.cancelRefresh()
        do { _ = try await cancelled.value; check(false, "cancelled readiness returned data") }
        catch is CancellationError { check(views.count == 2, "cancelling ChatGPT readiness stops the pending read") }
        let beforeLogin = views.count
        views.last?.html = "<h1>Log in</h1>"
        do { _ = try await controller.refresh(); check(false, "ChatGPT needs login") }
        catch UsageParseError.authRequired { check(views.count == beforeLogin, "ChatGPT never retries a sign-in screen") }
        let beforeFailure = views.count
        views.last?.html = partial
        do { _ = try await controller.refresh(); check(false, "ChatGPT rejects missing usage") }
        catch UsageParseError.unsupportedLayout {
            check(views.count == beforeFailure + 1 && views.last?.requests.count == 1, "a second unreadable ChatGPT page fails without looping")
        }
    }

    func checkClaudeOrganizationReads() async throws {
        let diagnostics = DiagnosticsStore(baseDirectory: output, isEnabled: true)
        let firstID = "aaaaaaaa-0000-0000-0000-000000000001"
        let secondID = "aaaaaaaa-0000-0000-0000-000000000002"
        let usage = #"{"outcome":"available","stage":"usage","httpStatus":200,"windows":[{"scope":"session","used":12},{"scope":"weekly","used":77}]}"#
        let discovery = """
        {"outcome":"available","stage":"organizations","httpStatus":200,"organizations":[
          {"id":"\(secondID)","name":"Synthetic team"},{"id":"\(firstID)","name":"Synthetic personal"}]}
        """
        func controller(_ payload: String, holdAPI: Bool = false,
                        discoveryTimeout: Duration = .seconds(10)) -> (ServiceSessionController, Fixtures) {
            let fixtures = Fixtures()
            let controller = ServiceSessionController(service: .claude, diagnosticsStore: diagnostics,
                dataStore: .nonPersistent(), isolatedAccount: true, accountID: UUID(),
                refreshTimeout: .seconds(8), claudeOrganizationDiscoveryTimeout: discoveryTimeout,
                backgroundWebViewFactory: { configuration in
                    let view = FixtureWebView(configuration: configuration,
                        url: URL(string: "/usage?organization-fixture=1", relativeTo: self.root)!)
                    view.apiPayload = payload
                    view.holdAPI = holdAPI
                    fixtures.views.append(view)
                    return view
                }, claudeUsageReader: { view, arguments in
                    let fixture = view as! FixtureWebView
                    fixture.apiReadCount += 1
                    fixture.apiArguments.append(arguments)
                    fixture.apiReadStartedAt = .now
                    if fixture.holdAPI {
                        return try await withCheckedThrowingContinuation { fixture.apiCompletions.append($0) }
                    }
                    return fixture.apiPayload!
                })
            return (controller, fixtures)
        }
        func checkPageSnapshot(_ snapshot: ServiceSnapshot, _ label: String) {
            check(snapshot.metrics.count == 3 && snapshot.metric(for: "current-session")?.progress == 1
                && snapshot.metric(for: "weekly-all-models")?.progress == 1
                && snapshot.metric(for: "weekly-sonnet")?.progress == 0.35
                && snapshot.bankedResets != nil && snapshot.pageTitle == "Synthetic Claude usage"
                && snapshot.url.contains("/usage?organization-fixture=1"), label)
        }
        func heldView(_ fixtures: Fixtures) async throws -> FixtureWebView {
            for _ in 0..<250 {
                if let view = fixtures.views.first, !view.apiCompletions.isEmpty { return view }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw URLError(.timedOut)
        }

        do {
            let (chosen, fixtures) = controller(usage)
            chosen.setClaudeOrganizationID(firstID)
            let snapshot = try await chosen.refresh()
            let expected = try JSONDecoder().decode(ClaudeUsageResponse.self, from: Data(usage.utf8)).snapshot(now: .now)
            check(snapshot.metrics == expected.metrics, "chosen organization uses only API windows despite a readable page")
            check(snapshot.metric(for: "weekly-sonnet") == nil && snapshot.bankedResets == nil,
                  "chosen organization excludes page-only metrics and banked resets")
            let arguments = fixtures.views[0].apiArguments
            check(arguments.count == 1 && arguments[0]["chosenOrganizationID"] as? String == firstID
                && arguments[0]["discoveryOnly"] as? Bool == false,
                  "chosen organization reaches the reader with discovery disabled")
        }

        do {
            let (missing, _) = controller(#"{"outcome":"organizationNotFound","stage":"organizations","httpStatus":200,"organizations":[]}"#)
            missing.setClaudeOrganizationID(firstID)
            do {
                _ = try await missing.refresh()
                check(false, "missing chosen organization is a refresh failure")
            } catch {
                check((error as? UsageParseError) == .unsupportedLayout(
                    "Selected Claude organization is no longer available. Choose another in Settings."),
                    "missing chosen organization is unsupported layout, not login required")
            }
        }

        do {
            let stale = """
            {"outcome":"available","stage":"usage","httpStatus":200,"windows":[{"scope":"session","used":99}],
             "organizations":[{"id":"\(firstID)","name":"Stale organization"}]}
            """
            let (switching, fixtures) = controller(stale, holdAPI: true)
            var discoveries: [[ClaudeOrganization]] = []
            switching.onClaudeOrganizationsDiscovered = { discoveries.append($0) }
            switching.setClaudeOrganizationID(firstID)
            let firstRead = Task { try await switching.refresh() }
            let view = try await heldView(fixtures)
            check(view.apiCompletions.count == 1, "chosen organization API read can be held during a switch")
            switching.setClaudeOrganizationID(secondID)
            do {
                _ = try await firstRead.value
                check(false, "switching organization cancels the held refresh")
            } catch {
                check(error is CancellationError, "switching organization cancels the held refresh")
            }
            view.holdAPI = false
            view.apiPayload = usage
            let nextRead = Task { try await switching.refresh() }
            view.apiCompletions.forEach { $0.resume(returning: stale) }
            view.apiCompletions.removeAll()
            let expected = try JSONDecoder().decode(ClaudeUsageResponse.self, from: Data(usage.utf8)).snapshot(now: .now)
            check(try await nextRead.value.metrics == expected.metrics,
                  "late completion from the old organization cannot replace the next refresh")
            check(try await switching.refresh().metrics == expected.metrics && discoveries.isEmpty,
                  "later refreshes and discovery callbacks contain nothing from the held payload")
            check(view.apiArguments.count == 3 && view.apiArguments[0]["chosenOrganizationID"] as? String == firstID
                && view.apiArguments.dropFirst().allSatisfy { $0["chosenOrganizationID"] as? String == secondID },
                  "refreshes after a switch request only the new organization")
        }

        do {
            let (automatic, fixtures) = controller(usage)
            checkPageSnapshot(try await automatic.refresh(), "Automatic keeps the parsed page snapshot")
            let view = fixtures.views[0]
            let discoveryCalls = view.apiReadCount
            check(discoveryCalls == 1 && view.apiArguments.allSatisfy {
                $0["discoveryOnly"] as? Bool == true && $0["chosenOrganizationID"] is NSNull
            }, "Automatic requests only discovery with no chosen organization")
            checkPageSnapshot(try await automatic.refresh(), "Automatic keeps page values on a second refresh")
            check(view.apiReadCount == discoveryCalls, "Automatic does not rediscover organizations within the hour")
        }

        do {
            let (automatic, fixtures) = controller(discovery, holdAPI: true, discoveryTimeout: .milliseconds(100))
            checkPageSnapshot(try await automatic.refresh(), "held discovery cannot time out a valid Automatic page reading")
            let view = fixtures.views[0]
            let heldFor = view.apiReadStartedAt?.duration(to: .now) ?? .zero
            check(view.apiCompletions.count == 1 && heldFor >= .milliseconds(100),
                  "Automatic returned after the discovery bound with the API read still held")
            checkPageSnapshot(try await automatic.refresh(), "Automatic can refresh while the old discovery remains held")
            check(view.apiReadCount == 1 && view.apiCompletions.count == 1,
                  "held discovery is never resumed or repeated within the hour")
        }

        do {
            let (automatic, _) = controller(discovery)
            var discoveries: [[ClaudeOrganization]] = []
            automatic.onClaudeOrganizationsDiscovered = { discoveries.append($0) }
            checkPageSnapshot(try await automatic.refresh(), "organization discovery preserves the valid page snapshot")
            check(discoveries == [[.init(id: secondID, name: "Synthetic team"),
                                   .init(id: firstID, name: "Synthetic personal")]],
                  "Automatic discovery delivers both organizations once and in response order")
        }
    }

    func run() async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try await checkChatGPTRecovery()
        if CommandLine.arguments.contains("--chatgpt-only") { return }
        try await checkGrokConnection()
        try await checkResetPages()
        if CommandLine.arguments.contains("--dashboards-only") { return }
        try await checkClaudeOrganizationReads()
        let diagnostics = DiagnosticsStore(baseDirectory: output, isEnabled: true)
        let store = WKWebsiteDataStore.nonPersistent()
        let fixtures = Fixtures()
        let controller = ServiceSessionController(service: .claude, diagnosticsStore: diagnostics, dataStore: store,
            refreshTimeout: .seconds(2), backgroundWebViewFactory: { configuration in
                let view = FixtureWebView(configuration: configuration, url: URL(string: fixtures.path, relativeTo: self.root)!)
                fixtures.views.append(view)
                return view
            })
        let canary = HTTPCookie(properties: [.domain: "127.0.0.1", .path: "/", .name: "synthetic-session", .value: "fixture"])!
        await store.httpCookieStore.setCookie(canary)
        do { _ = try await controller.refresh(); check(false, "stalled main resource times out") }
        catch { check(error.localizedDescription == SessionControllerError.refreshTimedOut.localizedDescription,
                      "stalled main resource times out") }
        check(fixtures.views.count == 2, "timeout replaces the failed background WebView")
        check(fixtures.views.allSatisfy { $0.configuration.websiteDataStore === store }, "replacement keeps the identical account data store")
        check(await store.httpCookieStore.allCookies().contains { $0.name == "synthetic-session" }, "timeout retains the synthetic sign-in cookie")

        fixtures.path = "/usage?used=100"
        fixtures.views.last!.fixtureURL = URL(string: fixtures.path, relativeTo: root)!
        do {
            let exhausted = try await controller.refresh()
            check(exhausted.metrics.first { $0.key == "weekly-all-models" }?.progress == 0, "exhausted weekly quota remains 0 remaining")
        } catch { check(false, "exhausted quota refresh succeeds: \(error)") }

        fixtures.path = "/hang"
        fixtures.views.last!.fixtureURL = URL(string: fixtures.path, relativeTo: root)!
        let terminatedView = fixtures.views.last!
        let interrupted = Task { try await controller.refresh() }
        try await Task.sleep(for: .milliseconds(100))
        (controller as WKNavigationDelegate).webViewWebContentProcessDidTerminate?(terminatedView)
        do { _ = try await interrupted.value; check(false, "process termination ends the pending refresh") }
        catch {
            let failure = error as NSError
            check(failure.domain == WKError.errorDomain && failure.code == WKError.webContentProcessTerminated.rawValue,
                  "process termination is reported immediately as a WebKit failure")
        }
        check(fixtures.views.count == 3, "process termination replaces only the failed WebView")

        fixtures.path = "/usage?used=0&blocked-image=1"
        fixtures.views.last!.fixtureURL = URL(string: fixtures.path, relativeTo: root)!
        do {
            let reset = try await controller.refresh()
            check(reset.metrics.first { $0.key == "weekly-all-models" }?.progress == 1, "new weekly quota is read despite a stalled image")
            check(fixtures.views.last!.extractedWhileLoading, "snapshot is read before the stalled subresource finishes")
        } catch { check(false, "new weekly quota is read despite a stalled image: \(error)") }
        check(await store.httpCookieStore.allCookies().contains { $0.name == "synthetic-session" }, "recovery never clears the account cookie")

        let late = Fixtures()
        late.path = "/usage?used=100"
        let lateController = ServiceSessionController(service: .claude, diagnosticsStore: diagnostics, dataStore: store,
            refreshTimeout: .seconds(3), backgroundWebViewFactory: { configuration in
                let view = FixtureWebView(configuration: configuration, url: URL(string: late.path, relativeTo: self.root)!)
                view.holdJavaScript = true
                late.views.append(view)
                return view
            })
        let oldRequest = Task { try await lateController.refresh() }
        for _ in 0..<75 {
            if late.views.first?.completions.count == 1 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let lateView = late.views[0]
        check(lateView.completions.count == 1, "a pending JavaScript evaluation is reproduced")
        lateController.cancelRefresh()
        do { _ = try await oldRequest.value; check(false, "cancellation ends the old refresh") }
        catch { check(error is CancellationError, "cancellation ends the old refresh") }
        lateView.fixtureURL = URL(string: "/usage?used=0", relativeTo: root)!
        let newRequest = Task { try await lateController.refresh() }
        for _ in 0..<75 {
            if lateView.completions.count == 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        check(lateView.completions.count == 2, "the next refresh can begin while the old callback is outstanding")
        func payload(used: Int) throws -> String {
            let extract = ServicePageExtract(service: .claude, pageTitle: "Synthetic usage", url: root.absoluteString,
                bodyText: "Current session\nResets at 12:00 PM\n0% used\nAll models\nResets Friday at 5:00 AM\n\(used)% used", segments: [])
            return String(decoding: try JSONEncoder().encode(extract), as: UTF8.self)
        }
        if lateView.completions.count == 2 {
            lateView.completions[0](try payload(used: 100), nil)
            lateView.completions[1](try payload(used: 0), nil)
            let fresh = try await newRequest.value
            check(fresh.metric(for: "weekly-all-models")?.progress == 1, "a late pre-reset callback cannot complete the post-reset refresh")
        } else { lateController.cancelRefresh(); _ = try? await newRequest.value }

        fixtures.views.last!.fixtureURL = URL(string: "/login?background-work=1", relativeTo: root)!
        let countBeforeLogin = fixtures.views.count
        do { _ = try await controller.refresh(); check(false, "a genuine login page is not reported as fresh usage") }
        catch let error as UsageParseError {
            if case .authRequired = error { check(true, "a genuine login page remains authRequired") }
            else { check(false, "a genuine login page remains authRequired") }
        }
        check(fixtures.views.count == countBeforeLogin, "login errors do not trigger a reload loop")

        fixtures.path = "/hang"
        fixtures.views.last!.fixtureURL = URL(string: fixtures.path, relativeTo: root)!
        let networkTimeout = Task { try await controller.refresh() }
        try await Task.sleep(for: .milliseconds(100))
        controller.webView(fixtures.views.last!, didFailProvisionalNavigation: nil,
            withError: NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut))
        _ = try? await networkTimeout.value
        check(fixtures.views.count == countBeforeLogin + 1, "a URL-loading timeout also replaces the failed reader")
        check(fixtures.views.last!.configuration.websiteDataStore === store, "URL-loading recovery retains the same account store")

        fixtures.path = "/usage?used=0&background-work=1"
        fixtures.views.last!.fixtureURL = URL(string: fixtures.path, relativeTo: root)!
        _ = try await controller.refresh()
        func pulseCount() async throws -> Int {
            let (data, _) = try await URLSession.shared.data(from: URL(string: "/work-count", relativeTo: root)!)
            return Int(String(decoding: data, as: UTF8.self)) ?? -1
        }
        try await Task.sleep(for: .milliseconds(500))
        let pulsesBeforeIdle = try await pulseCount()
        try await Task.sleep(for: .seconds(2))
        let pulsesAfterIdle = try await pulseCount()
        print("IDLE WORK: pulses before=\(pulsesBeforeIdle), after=\(pulsesAfterIdle), delta=\(pulsesAfterIdle - pulsesBeforeIdle)")
        check(pulsesAfterIdle == pulsesBeforeIdle, "completed background reads stop the page worker between refreshes")
        check(await store.httpCookieStore.allCookies().contains { $0.name == "synthetic-session" }, "idling the document retains sign-in cookies")
        fixtures.views.last!.fixtureURL = URL(string: "/usage?used=100", relativeTo: root)!
        let afterIdle = try await controller.refresh()
        check(afterIdle.metric(for: "weekly-all-models")?.progress == 0, "the next refresh reads new values after document idling")

        let canceledView = fixtures.views.last!
        canceledView.fixtureURL = URL(string: "/usage?background-work=1", relativeTo: root)!
        canceledView.holdJavaScript = true
        let canceledRead = Task { try await controller.refresh() }
        for _ in 0..<75 {
            if !canceledView.completions.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        controller.cancelRefresh()
        _ = try? await canceledRead.value
        try await Task.sleep(for: .milliseconds(500))
        let canceledWork = try await pulseCount()
        try await Task.sleep(for: .seconds(2))
        check(try await pulseCount() == canceledWork, "canceling a read stops its page worker")
        for completion in canceledView.completions { completion(nil, CancellationError()) }
        canceledView.completions.removeAll()
        canceledView.holdJavaScript = false

        canceledView.fixtureURL = URL(string: "/login?background-work=1", relativeTo: root)!
        _ = try? await controller.refresh()
        try await Task.sleep(for: .milliseconds(500))
        let failedWork = try await pulseCount()
        try await Task.sleep(for: .seconds(2))
        check(try await pulseCount() == failedWork, "a failed authentication read stops its page worker")

        let redirect = ServiceSessionController(service: .claude, diagnosticsStore: diagnostics, dataStore: store,
            refreshTimeout: .seconds(5), backgroundWebViewFactory: { configuration in
                FixtureWebView(configuration: configuration, url: URL(string: "/redirect-usage", relativeTo: self.root)!)
            })
        let redirected = try await redirect.refresh()
        check(redirected.metric(for: "weekly-all-models")?.progress == 1, "client-side navigation still reaches fresh usage")

        let loginView = FixtureWebView(configuration: {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = store
            return configuration
        }(), url: URL(string: "/usage?used=0&background-work=1", relativeTo: root)!)
        let login = ServiceLoginWindowController(service: .claude, dataStore: store,
            webViewFactory: { _ in loginView })
        login.showWindowAndActivate()
        try await Task.sleep(for: .seconds(1))
        let loginWork = try await pulseCount()
        check(loginWork > pulsesAfterIdle, "the login fixture performs real background work")
        _ = login.windowShouldClose(login.window!)
        try await Task.sleep(for: .milliseconds(500))
        let closedWork = try await pulseCount()
        try await Task.sleep(for: .seconds(2))
        check(try await pulseCount() == closedWork, "closing the login window stops its page worker")

        login.showWindowAndActivate()
        try await Task.sleep(for: .seconds(1))
        login.beginAuthenticationRead()
        _ = login.windowShouldClose(login.window!)
        let retainedText = try await login.evaluateJavaScript("document.body.innerText")
        check(retainedText.contains("Plan usage limits"), "closing during authentication handoff preserves the document until read")
        login.finishAuthenticationRead()
        try await Task.sleep(for: .milliseconds(500))
        let completedLoginWork = try await pulseCount()
        try await Task.sleep(for: .seconds(2))
        check(try await pulseCount() == completedLoginWork, "finishing authentication handoff unloads the hidden document")
        check(await store.httpCookieStore.allCookies().contains { $0.name == "synthetic-session" }, "closing and reopening login retains the same session cookie")

        check(fixtures.views.allSatisfy { $0.apiReadCount == 0 }, "successful DOM reads never request the structured fallback")
        func apiController(_ payload: String) -> (ServiceSessionController, Fixtures, WKWebsiteDataStore) {
            let isolated = WKWebsiteDataStore.nonPersistent()
            let apiFixtures = Fixtures()
            let controller = ServiceSessionController(service: .claude, diagnosticsStore: diagnostics,
                dataStore: isolated, isolatedAccount: true, accountID: UUID(),
                backgroundWebViewFactory: { configuration in
                    let view = FixtureWebView(configuration: configuration, url: URL(string: "/unreadable", relativeTo: self.root)!)
                    view.apiPayload = payload
                    apiFixtures.views.append(view)
                    return view
                }, claudeUsageReader: { view, _ in
                    let fixture = view as! FixtureWebView
                    fixture.apiReadCount += 1
                    if fixture.holdAPI {
                        return try await withCheckedThrowingContinuation { fixture.apiCompletions.append($0) }
                    }
                    return fixture.apiPayload!
                })
            return (controller, apiFixtures, isolated)
        }
        let (firstAPI, firstViews, firstStore) = apiController(#"{"outcome":"available","stage":"usage","httpStatus":200,"windows":[{"scope":"session","used":12}]}"#)
        let (secondAPI, secondViews, secondStore) = apiController(#"{"outcome":"available","stage":"usage","httpStatus":200,"windows":[{"scope":"weekly","used":77}]}"#)
        let (noQuota, noQuotaViews, _) = apiController(#"{"outcome":"notReported","stage":"usage","httpStatus":200,"confirmedEmpty":true,"windows":[]}"#)
        async let firstResult = firstAPI.refresh()
        async let secondResult = secondAPI.refresh()
        async let noQuotaResult = noQuota.refresh()
        let nativeBridge = ServiceSessionController(service: .claude, diagnosticsStore: diagnostics,
            dataStore: .nonPersistent(), isolatedAccount: true, accountID: UUID(),
            backgroundWebViewFactory: { configuration in
                FixtureWebView(configuration: configuration, url: URL(string: "/unreadable", relativeTo: self.root)!)
            })
        let nativeBridgeResult = Task { try await nativeBridge.refresh() }
        let (firstSnapshot, secondSnapshot, emptySnapshot) = try await (firstResult, secondResult, noQuotaResult)
        check(firstSnapshot.statusMenuSessionScore == 0.88 && firstSnapshot.statusMenuTotalScore == nil,
            "real controller recovers session-only capacity after DOM failure")
        check(abs((secondSnapshot.statusMenuTotalScore ?? -1) - 0.23) < 0.0001 && secondSnapshot.statusMenuSessionScore == nil,
            "second account recovers its own weekly capacity without mixing session values")
        check(firstStore !== secondStore && firstViews.views[0].configuration.websiteDataStore === firstStore
            && secondViews.views[0].configuration.websiteDataStore === secondStore, "structured recovery uses each account's original isolated store")
        check(emptySnapshot.quotaAvailability == .notReported && emptySnapshot.metrics.isEmpty
            && emptySnapshot.capacityScore == nil, "confirmed no-quota response succeeds without stale or invented bars")
        check([firstViews, secondViews, noQuotaViews].allSatisfy { $0.views[0].apiReadCount == 1 }, "at most one API attempt per failed DOM refresh")
        do { _ = try await nativeBridgeResult.value; check(false, "actual isolated-world JavaScript rejects the non-provider fixture origin") }
        catch let error as UsageParseError {
            check(error == .unsupportedLayout("Claude usage page did not reach a trusted origin"),
                "actual isolated-world JavaScript executes and rejects the non-provider fixture origin")
        }

        let (cancelAPI, cancelViews, _) = apiController(#"{"outcome":"available","stage":"usage","httpStatus":200,"windows":[{"scope":"session","used":99}]}"#)
        let canceledAPIRequest = Task { try await cancelAPI.refresh() }
        while cancelViews.views.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let apiView = cancelViews.views[0]
        apiView.holdAPI = true
        for _ in 0..<1500 {
            if !apiView.apiCompletions.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        check(apiView.apiCompletions.count == 1, "a pending structured API evaluation is reproduced")
        cancelAPI.cancelRefresh()
        do { _ = try await canceledAPIRequest.value; check(false, "API cancellation returns cancellation") }
        catch { check(error is CancellationError, "API cancellation returns cancellation") }
        apiView.fixtureURL = URL(string: "/usage?used=0", relativeTo: root)!
        let afterCancel = Task { try await cancelAPI.refresh() }
        apiView.apiCompletions.forEach { $0.resume(returning: apiView.apiPayload!) }
        apiView.apiCompletions.removeAll()
        check(try await afterCancel.value.statusMenuTotalScore == 1, "late API completion cannot overwrite a later DOM refresh")

        let jsView = FixtureWebView(configuration: {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = WKWebsiteDataStore.nonPersistent()
            return configuration
        }(), url: URL(string: "/usage", relativeTo: root)!)
        _ = jsView.load(URLRequest(url: root))
        try await Task.sleep(for: .milliseconds(500))
        let mockTransport = """
        const location = {origin: 'https://claude.ai'};
        const fetch = async (url) => new Response(JSON.stringify(url.endsWith('/usage')
          ? {five_hour:{utilization:31},seven_day:null,private:'PRIVATE_NATIVE_CANARY'}
          : [{uuid:'00000000-0000-0000-0000-000000000001',capabilities:['chat'],name:'PRIVATE_ORG'}]),
          {status:200,headers:{'content-type':'application/json'}});
        """
        let projected: String = try await withCheckedThrowingContinuation { continuation in
            jsView.callAsyncJavaScript(mockTransport + ClaudeUsageAPI.script, arguments: [:], in: nil, in: .defaultClient) { result in
                switch result {
                case let .success(value):
                    if let value = value as? String { continuation.resume(returning: value) }
                    else { continuation.resume(throwing: SessionControllerError.invalidPayload) }
                case let .failure(error): continuation.resume(throwing: error)
                }
            }
        }
        let nativeResponse = try JSONDecoder().decode(ClaudeUsageResponse.self, from: Data(projected.utf8))
        let nativeSnapshot = try nativeResponse.snapshot(now: .now)
        check(nativeSnapshot.statusMenuSessionScore == 0.69 && nativeSnapshot.statusMenuTotalScore == nil,
            "actual WebKit executes the structured JSON projection with synthetic transport")
        check(!projected.contains("PRIVATE") && !projected.contains("00000000-"),
            "actual WebKit projection never returns raw organization or response fields")
    }
}

@main @MainActor struct SessionRecoveryMain {
    static func main() {
        precondition(Bundle.main.bundleIdentifier == "com.mediapublishing.tokenmonitor.session-recovery-proof")
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let delegate = RecoveryProof(root: URL(string: CommandLine.arguments[1])!, output: URL(fileURLWithPath: CommandLine.arguments[2]))
        app.delegate = delegate
        app.run()
    }
}
