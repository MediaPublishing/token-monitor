import AppKit
import Combine
import SwiftUI
import TokenMonitorCore

private struct ProofAccounts: AccountPersisting {
    let accounts: [MonitoredAccount]
    func loadAccounts() throws -> [MonitoredAccount] { accounts }
    func saveAccounts(_ accounts: [MonitoredAccount]) throws { }
}

@main @MainActor struct MenuBarRenderingProof {
    static func checkCapacityNotices(model: AppModel, output: URL) throws {
        let now = Date()
        func row(_ service: ServiceKind, _ values: [(String, Double)]) -> ServiceStatus {
            let metrics = values.map { key, score in
                UsageMetric(key: key, title: key, valueText: "\(Int((score * 100).rounded()))% remaining",
                            subtitle: "Reset: Mon 11:00", progress: score, style: .progress)
            }
            let snapshot = ServiceSnapshot(service: service, capturedAt: now, pageTitle: "Synthetic", url: "",
                                           metrics: metrics, quotaAvailability: metrics.isEmpty ? .notReported : nil)
            return ServiceStatus(service: service, snapshot: snapshot, refreshState: .success(lastSuccess: now))
        }
        var empty = row(.claude, [("current-session", 1), ("weekly-all-models", 0)])
        empty.accountName = "Claude · Synthetic account with a deliberately long name"
        let low = row(.chatGPT, [("five-hour-limit", 0.07), ("weekly-limit", 0.81)])
        let unknown = row(.claude, [])
        let normal = row(.openCodeGo, [("weekly-usage", 0.25)])
        var cached = normal
        cached.refreshState = .stale(lastSuccess: now, message: "Refresh timed out")
        precondition(empty.capacityNotice == .exhausted(.weekly))
        precondition(low.capacityNotice == .low(.session))
        precondition(unknown.capacityNotice == .unavailable)
        precondition(empty.capacityNotice?.displayColor == .red && low.capacityNotice?.displayColor == .orange)
        precondition(unknown.capacityNotice?.displayColor == .secondary)
        precondition(normal.capacityNotice == nil && cached.capacityNotice == nil)
        precondition(row(.openCodeGo, [("monthly-usage", 0.249)]).capacityNotice == .low(.monthly))
        precondition(row(.claude, [("weekly-all-models", 0.7), ("weekly-fable", 0)]).capacityNotice == nil)
        precondition(row(.chatGPT, [("spark-weekly-limit", 0)]).capacityNotice == .unavailable)
        var retry = low
        retry.refreshState = .refreshing(trigger: .manual)
        precondition(retry.capacityNotice == nil)
        precondition(model.lastRefreshText(for: [empty, retry]) == "Updating ChatGPT…")
        let lastReading = "Last reading: \(now.formatted(date: .abbreviated, time: .shortened))"
        precondition(model.stateDescription(for: retry) == lastReading)
        var reconnect = retry
        reconnect.refreshState = .refreshing(trigger: .login)
        precondition(model.stateDescription(for: reconnect) == lastReading)
        reconnect.snapshot = nil
        precondition(model.stateDescription(for: reconnect) == "Waiting for sign-in…")
        var loading = unknown
        loading.refreshState = .refreshing(trigger: .background)
        precondition(model.lastRefreshText(for: [loading, retry]) == "Updating 2 accounts…")
        precondition(model.lastRefreshText(for: [empty, low]).hasPrefix("Last updated "))
        retry.refreshState = .stale(lastSuccess: now, message: "Retry")
        precondition(model.lastRefreshText(for: [empty, retry]) == "1 account out of date")
        precondition(retry.capacityNotice == nil)

        var state = DashboardState(services: [low, normal])
        DashboardReducer.reduce(&state, event: .service(.openCodeGo, .authRequired(message: "Please sign in")))
        for minute in [10, 5, 0] {
            let snapshot = ServiceSnapshot(service: .chatGPT, capturedAt: now.addingTimeInterval(-Double(minute * 60)),
                pageTitle: "", url: "", metrics: [
                    UsageMetric(key: "weekly-limit", title: "Weekly", valueText: "\(40 + minute)% remaining",
                                subtitle: "Reset: in 2d 3h", progress: Double(40 + minute) / 100, style: .progress)])
            DashboardReducer.reduce(&state, event: .service(.chatGPT, .refreshSucceeded(snapshot)))
        }
        precondition(state.service(.openCodeGo).needsLogin)
        precondition(state.service(.chatGPT).monitoring.warning(at: now) != nil)
        let rows = [state.service(.chatGPT), state.service(.openCodeGo), empty, low, unknown, normal, cached, loading]
        for (name, width, dark) in [("light", 488.0, false), ("dark", 400.0, true)] {
            let content = VStack(spacing: 0) {
                ForEach(rows.indices, id: \.self) { index in
                    ServiceSectionView(status: rows[index])
                }
            }.padding(10).environmentObject(model).frame(width: width)
                .fixedSize(horizontal: false, vertical: true).background(Color(nsColor: .windowBackgroundColor))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let view = NSHostingView(rootView: content)
            window.contentView = view
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            window.setContentSize(view.fittingSize)
            view.layoutSubtreeIfNeeded()
            precondition(abs(view.bounds.width - width) < 1 && view.bounds.height > 300)
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(
                to: output.appendingPathComponent("capacity-notices-\(name).png"))
        }
        print("PASS: capacity warning boundaries, scopes, missing limits, stale and retry states")
    }

    static func main() throws {
        guard let domain = Bundle.main.bundleIdentifier, domain.hasSuffix(".menu-bar-proof") else {
            fatalError("Only run inside the isolated menu-bar-proof bundle")
        }
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let defaults = UserDefaults.standard
        defaults.set([String: [String]](), forKey: "menuBarSelectionIDs")
        defaults.set([String](), forKey: "hiddenAccountIDs")
        defaults.set([String: String](), forKey: "menuBarAccountIDs")
        defaults.set(false, forKey: "openCodeGoEnabled")
        defaults.set(false, forKey: "projectAnalyticsEnabled")
        defaults.set(false, forKey: "statusMenuShowsPercentages")
        defaults.set(true, forKey: "statusMenuUsesColor")
        defaults.set("total", forKey: "statusMenuLimitDisplay")
        defaults.set("compact", forKey: "statusMenuAccountArrangement")
        defaults.set(false, forKey: "debugModeEnabled")
        // Keep AppModel's diagnostics directory inside this synthetic QA run.
        let proofStore = FileSnapshotStore(directoryURL: output.appendingPathComponent(UUID().uuidString))

        func snapshot(_ service: ServiceKind, session: Double, total: Double) -> ServiceSnapshot {
            let keys = service == .claude ? ["current-session", "weekly-all-models"] : ["five-hour-limit", "weekly-limit"]
            return ServiceSnapshot(service: service, capturedAt: .now, pageTitle: "Synthetic proof", url: service.usageURL.absoluteString,
                metrics: zip(keys, [session, total]).map { key, value in
                    UsageMetric(key: key, title: key, valueText: "\(Int(value * 100))% remaining", subtitle: nil,
                                progress: value, style: .progress)
                })
        }
        var primary = MonitoredAccount.primary(for: .claude)
        primary.snapshot = snapshot(.claude, session: 1, total: 0.07)
        var chatGPT = MonitoredAccount.primary(for: .chatGPT)
        chatGPT.snapshot = snapshot(.chatGPT, session: 1, total: 0.99)
        let second = MonitoredAccount(id: UUID(), service: .claude, name: "Claude Pat", isPrimary: false,
                                      snapshot: snapshot(.claude, session: 0.66, total: 0.47))
        let extras = (0..<6).map { index in
            MonitoredAccount(id: UUID(), service: .claude, name: "Synthetic Extra \(index)", isPrimary: false,
                             snapshot: snapshot(.claude, session: 0.4, total: 0.5))
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let analyticsDefaults = UserDefaults(suiteName: domain + ".analytics")!
        analyticsDefaults.set(false, forKey: "projectAnalyticsEnabled")
        let proofAccounts = ProofAccounts(accounts: [chatGPT, primary, second] + extras)
        let model = AppModel(snapshotStore: proofStore, accountStore: proofAccounts,
                             analytics: ProjectAnalyticsModel(defaults: analyticsDefaults, home: output))
        let renderer = AppDelegate(model: model)
        precondition(!model.canShowInDashboard(model.dashboardState.service(.grok)))
        precondition(!model.canShowInDashboard(model.dashboardState.service(.openCodeGo)))
        try checkCapacityNotices(model: model, output: output)
        precondition(!model.isRefreshing)
        precondition(model.statusMenuAccountArrangement == .compact)
        var records: [[String: Any]] = []
        var examples: [Int: NSImage] = [:]

        func render(_ name: String, dark: Bool = false) throws -> NSImage {
            let image = renderer.makeCapacityStatusImage(for: NSAppearance(named: dark ? .darkAqua : .aqua))!
            let bitmaps = image.representations.compactMap { $0 as? NSBitmapImageRep }
            precondition(bitmaps.map(\.pixelsWide).sorted() == [Int(image.size.width), Int(image.size.width) * 2])
            let layout = model.statusMenuAccountLayout
            let separatesLimits = model.statusMenuAccountArrangement == .byAccount && model.statusMenuLimitDisplay == .both
            let columnWidth: CGFloat = model.statusMenuShowsPercentages
                ? (model.statusMenuLimitDisplay == .both && !separatesLimits ? 74 : 56)
                : (model.statusMenuAccountArrangement == .compact && layout.columnCount > 1 ? 14 : 24)
            let gridWidth = columnWidth * CGFloat(layout.columnCount) + CGFloat(layout.columnCount - 1) * 4
            let barStart: CGFloat = model.statusMenuShowsPercentages ? (model.statusMenuLimitDisplay == .both && !separatesLimits ? 43 : 29) : 1
            for bitmap in bitmaps {
                let scale = CGFloat(bitmap.pixelsWide) / image.size.width
                for column in 0..<layout.columnCount {
                    let start = Int((CGFloat(column) * (columnWidth + 4) + barStart + 1) * scale)
                    let end = Int((CGFloat(column) * (columnWidth + 4) + columnWidth - 2) * scale)
                    let bands = barBandCount(in: bitmap, start: start, end: end)
                    let expected = model.statusMenuAccounts.indices.compactMap { layout.position(at: $0) }
                        .filter { $0.column == column }.count * (separatesLimits ? 2 : 1)
                    precondition(bands == expected, "\(name): column \(column) has \(bands) bars, expected \(expected)")
                }
                if layout.overflowCount == 0 {
                    precondition(image.size.width == gridWidth)
                } else {
                    precondition(image.size.width > gridWidth && image.size.width <= gridWidth + 32)
                    let start = Int((gridWidth + 3) * scale)
                    precondition((start..<bitmap.pixelsWide).contains { x in
                        (0..<bitmap.pixelsHigh).contains { y in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.05 }
                    })
                }
                precondition(image.size.height <= (model.statusMenuShowsPercentages ? 21 : 18))
                let suffix = scale == 1 ? "" : "-2x"
                try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name + suffix + ".png"))
            }
            records.append(["name": name, "accounts": model.statusMenuAccounts.count,
                            "arrangement": model.statusMenuAccountArrangement.rawValue,
                            "visible": layout.visibleCount, "overflow": layout.overflowCount,
                            "columns": layout.columnCount, "rows": layout.rowCount,
                            "separateLimitRows": separatesLimits,
                            "width": image.size.width, "height": image.size.height, "scales": [1, 2]])
            return image
        }

        let before = try render("two-before")
        examples[2] = before
        precondition(before.size.width == 24 && before.size.height == 16)
        var updatedImage: NSImage?
        let observation = model.$menuBarAccountSelection.receive(on: RunLoop.main).sink { _ in
            updatedImage = renderer.makeCapacityStatusImage(for: NSAppearance(named: .aqua))
        }
        model.setMenuBarAccount(second.id, for: .claude)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        precondition(model.menuBarAccountID(for: .claude) == second.id)
        precondition(updatedImage != nil && updatedImage?.tiffRepresentation != before.tiffRepresentation)
        precondition(!model.isRefreshing)
        _ = try render("two-switched-without-refresh")
        let selectionBeforeLayoutChange = model.menuBarAccountSelection
        let arrangementObservation = model.$statusMenuAccountArrangement.receive(on: RunLoop.main).sink { _ in
            updatedImage = renderer.makeCapacityStatusImage(for: NSAppearance(named: .aqua))
        }
        model.setStatusMenuAccountArrangement(.byProvider)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        precondition(updatedImage?.size.width == 52 && updatedImage?.size.height == 16)
        precondition(model.menuBarAccountSelection == selectionBeforeLayoutChange && !model.isRefreshing)
        _ = try render("two-by-provider-without-refresh")
        let restored = AppModel(snapshotStore: proofStore, accountStore: proofAccounts,
                                analytics: ProjectAnalyticsModel(defaults: analyticsDefaults, home: output))
        precondition(restored.statusMenuAccountArrangement == .byProvider)
        precondition(restored.statusMenuAccountLayout.columnCount == 2 && restored.statusMenuAccountLayout.rowCount == 1)
        defaults.set("unknown", forKey: "statusMenuAccountArrangement")
        let invalidPreference = AppModel(snapshotStore: proofStore, accountStore: proofAccounts,
                                         analytics: ProjectAnalyticsModel(defaults: analyticsDefaults, home: output))
        precondition(invalidPreference.statusMenuAccountArrangement == .compact)
        model.setStatusMenuAccountArrangement(.compact)
        model.showMenuBarAccountAlongside(primary.id, for: .claude)
        precondition(model.statusMenuAccounts.map(\.accountID) == [chatGPT.id, second.id, primary.id])
        precondition(model.statusMenuAccountLayout.columnCount == 1)
        precondition(model.statusMenuAccountLayout.rowCount == 3)
        _ = try render("three-no-provider-holes")

        let primaryScores = model.statusMenuScores(for: primary.id)
        let secondScores = model.statusMenuScores(for: second.id)
        precondition(primaryScores.session == 1 && primaryScores.total == 0.07)
        precondition(secondScores.session == 0.66 && secondScores.total == 0.47)
        model.setMenuBarAccount(primary.id, for: .claude)
        let selectionBeforeLimitChange = model.menuBarAccountSelection
        var limitUpdatedImage: NSImage?
        let limitObservation = model.$statusMenuLimitDisplay.receive(on: RunLoop.main).sink { _ in
            limitUpdatedImage = renderer.makeCapacityStatusImage(for: NSAppearance(named: .aqua))
        }
        model.setStatusMenuAccountArrangement(.byProvider)
        model.setStatusMenuShowsPercentages(true)
        model.setStatusMenuUsesColor(false)
        model.setStatusMenuLimitDisplay(.total)
        let totalImage = try render("patrick-total", dark: true)
        model.setStatusMenuLimitDisplay(.both)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        precondition(limitUpdatedImage != nil && limitUpdatedImage?.size.width == 152)
        precondition(model.menuBarAccountSelection == selectionBeforeLimitChange && !model.isRefreshing)
        let bothImage = try render("patrick-both", dark: true)
        precondition(totalImage.tiffRepresentation != bothImage.tiffRepresentation)
        precondition(model.statusMenuScores(for: primary.id).total == 0.07)
        precondition(model.statusMenuScores(for: second.id).session == 0.66)
        model.setStatusMenuAccountArrangement(.byAccount)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        precondition(updatedImage?.size.width == 176)
        precondition(model.menuBarAccountSelection == selectionBeforeLimitChange && !model.isRefreshing)
        let accountImage = try render("patrick-by-account-both", dark: true)
        let restoredAccountLayout = AppModel(snapshotStore: proofStore, accountStore: proofAccounts,
                                            analytics: ProjectAnalyticsModel(defaults: analyticsDefaults, home: output))
        precondition(restoredAccountLayout.statusMenuAccountArrangement == .byAccount)
        precondition(restoredAccountLayout.statusMenuAccountLayout.columnCount == 3)
        precondition(model.menuBarPositionDescription(for: primary.id) == "Menu bar: column 2, Session above Total")
        for bitmap in accountImage.representations.compactMap({ $0 as? NSBitmapImageRep }) {
            let scale = CGFloat(bitmap.pixelsWide) / accountImage.size.width
            func isFilled(column: Int, fraction: CGFloat, row: Int) -> Bool {
                let x = Int((CGFloat(column) * 60 + 29 + 26 * fraction) * scale)
                let y = Int((row == 0 ? 4 : 12) * scale)
                return (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.8
            }
            precondition(isFilled(column: 1, fraction: 0.8, row: 0))
            precondition(!isFilled(column: 2, fraction: 0.8, row: 0))
            precondition(!isFilled(column: 1, fraction: 0.25, row: 1))
            precondition(isFilled(column: 2, fraction: 0.25, row: 1))
            precondition(isFilled(column: 2, fraction: 0.5, row: 0))
            precondition(!isFilled(column: 2, fraction: 0.5, row: 1))
        }
        try writeLimitComparison(total: totalImage, both: bothImage, byAccount: accountImage, output: output)
        model.setMenuBarAccount(second.id, for: .claude)

        for count in 3...9 {
            if count > 3 { model.showMenuBarAccountAlongside(extras[count - 4].id, for: .claude) }
            precondition(model.statusMenuAccounts.count == count)
            precondition(!model.isRefreshing)
            for arrangement in MenuBarAccountArrangement.allCases {
              model.setStatusMenuAccountArrangement(arrangement)
              for display in StatusMenuLimitDisplay.allCases {
                model.setStatusMenuLimitDisplay(display)
                for percentages in [false, true] {
                    model.setStatusMenuShowsPercentages(percentages)
                    for colored in [true, false] {
                        model.setStatusMenuUsesColor(colored)
                        for dark in [false, true] {
                            let prefix = arrangement == .compact ? "" : (arrangement == .byProvider ? "by-provider-" : "by-account-")
                            let image = try render("\(prefix)\(count)-\(display.rawValue)-\(percentages ? "percent" : "bars")-\(colored ? "color" : "mono")-\(dark ? "dark" : "light")", dark: dark)
                            if arrangement == .compact && display == .total && !percentages && colored && !dark && [3, 4, 6].contains(count) {
                                examples[count] = image
                            }
                        }
                    }
                }
              }
            }
        }
        model.setStatusMenuAccountArrangement(.compact)
        model.setMenuBarAccount(primary.id, for: .claude)
        precondition(model.menuBarAccounts(for: .claude).first?.id == primary.id)
        model.hideMenuBarAccount(second.id, for: .claude)
        precondition(model.statusMenuAccounts.count == 8)
        model.showMenuBarAccountAlongside(second.id, for: .claude)
        precondition(model.statusMenuAccounts.count == 9)
        precondition(model.menuBarPositionDescription(for: second.id).contains("Additional"))
        for account in extras { model.hideMenuBarAccount(account.id, for: .claude) }
        model.setStatusMenuShowsPercentages(false)
        _ = try render("three-after-hide")
        precondition(model.statusMenuAccounts.count == 3)

        defaults.set(true, forKey: "openCodeGoEnabled")
        let threeProviders = AppModel(snapshotStore: proofStore, accountStore: proofAccounts,
                                     analytics: ProjectAnalyticsModel(defaults: analyticsDefaults, home: output))
        precondition(threeProviders.statusMenuAccounts.count == 4)
        precondition(threeProviders.statusMenuAccountLayout.rowCount == 2)
        precondition(threeProviders.statusMenuAccounts.last?.connectionStatus == .authRequired)
        let threeProviderImage = AppDelegate(model: threeProviders).makeCapacityStatusImage(for: NSAppearance(named: .aqua))!
        precondition(threeProviderImage.size.width == 32 && threeProviderImage.size.height == 16)
        let threeProviderBitmap = NSBitmapImageRep(data: threeProviderImage.tiffRepresentation!)!
        try threeProviderBitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("three-providers.png"))
        threeProviders.setStatusMenuAccountArrangement(.byAccount)
        let unavailableImage = AppDelegate(model: threeProviders).makeCapacityStatusImage(for: NSAppearance(named: .aqua))!
        precondition(unavailableImage.size == NSSize(width: 108, height: 16))
        for bitmap in unavailableImage.representations.compactMap({ $0 as? NSBitmapImageRep }) {
            let scale = Int(CGFloat(bitmap.pixelsWide) / unavailableImage.size.width)
            for column in 0..<4 {
                precondition(barBandCount(in: bitmap, start: (column * 28 + 3) * scale,
                                          end: (column * 28 + 22) * scale) == 2,
                             "By account must keep both rows visible even with no authenticated snapshot")
            }
            try bitmap.representation(using: .png, properties: [:])!
                .write(to: output.appendingPathComponent("by-account-unavailable-provider-\(scale)x.png"))
        }
        records.append(["name": "by-account-unavailable-provider", "accounts": 4, "arrangement": "byAccount",
                        "visible": 4, "overflow": 0, "columns": 4, "rows": 1, "separateLimitRows": true,
                        "width": 108, "height": 16, "scales": [1, 2]])
        var partialChatGPT = chatGPT
        partialChatGPT.snapshot = ServiceSnapshot(service: .chatGPT, capturedAt: .now, pageTitle: "Synthetic partial limits",
            url: ServiceKind.chatGPT.usageURL.absoluteString, metrics: chatGPT.snapshot!.metrics.filter { $0.key == "weekly-limit" })
        let partialModel = AppModel(snapshotStore: proofStore, accountStore: ProofAccounts(accounts: [partialChatGPT, primary, second]),
                                    analytics: ProjectAnalyticsModel(defaults: analyticsDefaults, home: output))
        precondition(partialModel.statusMenuScores(for: chatGPT.id).session == nil)
        precondition(partialModel.statusMenuScores(for: chatGPT.id).total == 0.99)
        let partialImage = AppDelegate(model: partialModel).makeCapacityStatusImage(for: NSAppearance(named: .aqua))!
        for bitmap in partialImage.representations.compactMap({ $0 as? NSBitmapImageRep }) {
            let scale = Int(CGFloat(bitmap.pixelsWide) / partialImage.size.width)
            precondition(barBandCount(in: bitmap, start: 3 * scale, end: 22 * scale) == 1)
        }
        partialModel.setStatusMenuAccountArrangement(.compact)
        precondition(partialModel.statusMenuScores(for: chatGPT.id).session == nil)

        var ultra = second
        ultra.snapshot = ServiceSnapshot(service: .claude, capturedAt: .now, pageTitle: "Ultra weekly only",
            url: ServiceKind.claude.usageURL.absoluteString,
            metrics: second.snapshot!.metrics.filter { $0.key == "weekly-all-models" })
        defaults.set(false, forKey: "openCodeGoEnabled")
        let ultraModel = AppModel(snapshotStore: proofStore, accountStore: ProofAccounts(accounts: [chatGPT, primary, ultra]),
                                  analytics: ProjectAnalyticsModel(defaults: analyticsDefaults, home: output))
        ultraModel.hideMenuBarAccount(chatGPT.id, for: .chatGPT)
        ultraModel.setMenuBarAccount(primary.id, for: .claude)
        ultraModel.showMenuBarAccountAlongside(ultra.id, for: .claude)
        let ultraRenderer = AppDelegate(model: ultraModel)
        for arrangement in MenuBarAccountArrangement.allCases {
            ultraModel.setStatusMenuAccountArrangement(arrangement)
            for percentages in [false, true] {
                ultraModel.setStatusMenuShowsPercentages(percentages)
                ultraModel.setStatusMenuLimitDisplay(.both)
                precondition(ultraModel.statusMenuScores(for: ultra.id).session == nil)
                precondition(ultraModel.statusMenuScores(for: ultra.id).total == 0.47)
                let image = ultraRenderer.makeCapacityStatusImage(for: NSAppearance(named: .darkAqua))!
                for bitmap in image.representations.compactMap({ $0 as? NSBitmapImageRep }) {
                    let scale = Int(CGFloat(bitmap.pixelsWide) / image.size.width)
                    let width = percentages ? (arrangement == .byAccount ? 56 : 74) : 24
                    let offset = arrangement == .byAccount ? width + 4 : 0
                    let start = offset + (percentages ? (arrangement == .byAccount ? 30 : 44) : 3)
                    let bands = barBandCount(in: bitmap, start: start * scale, end: (offset + width - 2) * scale)
                    precondition(bands == (arrangement == .byAccount ? 1 : 2),
                        "Ultra \(arrangement) percentages=\(percentages) scale=\(scale): \(bands) bands, \(ultraModel.statusMenuAccounts.map(\.accountName))")
                    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(
                        "ultra-\(arrangement.rawValue)-\(percentages)-\(scale)x.png"))
                }
                ultraModel.setStatusMenuLimitDisplay(.session)
                precondition(ultraModel.statusMenuAccounts.map(\.accountID) == [primary.id])
                precondition(ultraModel.menuBarAccounts(for: .claude).contains { $0.id == ultra.id })
                ultraModel.setStatusMenuLimitDisplay(.total)
                precondition(ultraModel.statusMenuAccounts.count == 2)
            }
        }
        for account in extras { threeProviders.showMenuBarAccountAlongside(account.id, for: .claude) }
        threeProviders.setStatusMenuAccountArrangement(.byProvider)
        let grouped = threeProviders.statusMenuAccountLayout
        precondition(grouped.columnCount == 3 && grouped.rowCount == 3)
        precondition(grouped.visibleCount == 5 && grouped.overflowCount == 5)
        let lastIndex = threeProviders.statusMenuAccounts.count - 1
        precondition(grouped.position(at: lastIndex)?.column == 2)
        let reservedImage = AppDelegate(model: threeProviders).makeCapacityStatusImage(for: NSAppearance(named: .aqua))!
        precondition(reservedImage.size.width > 80 && reservedImage.size.width <= 112 && reservedImage.size.height == 18)
        for bitmap in reservedImage.representations.compactMap({ $0 as? NSBitmapImageRep }) {
            let scale = Int(CGFloat(bitmap.pixelsWide) / reservedImage.size.width)
            precondition((0..<bitmap.pixelsHigh).contains {
                (bitmap.colorAt(x: 66 * scale, y: $0)?.alphaComponent ?? 0) > 0.05
            }, "OpenCode must remain visible even when earlier providers overflow")
        }
        defaults.set([ServiceKind.chatGPT.rawValue: [],
                      ServiceKind.claude.rawValue: [primary.id.uuidString, second.id.uuidString]], forKey: "menuBarSelectionIDs")
        defaults.set(false, forKey: "openCodeGoEnabled")
        let claudeOnly = AppModel(snapshotStore: proofStore, accountStore: proofAccounts,
                                  analytics: ProjectAnalyticsModel(defaults: analyticsDefaults, home: output))
        claudeOnly.setStatusMenuAccountArrangement(.byAccount)
        claudeOnly.setStatusMenuLimitDisplay(.both)
        claudeOnly.setStatusMenuShowsPercentages(true)
        precondition(claudeOnly.statusMenuAccounts.map(\.accountID) == [primary.id, second.id])
        let claudeRenderer = AppDelegate(model: claudeOnly)
        let claudeImage = claudeRenderer.makeCapacityStatusImage(for: NSAppearance(named: .darkAqua))!
        precondition(claudeImage.size == NSSize(width: 116, height: 16))
        for bitmap in claudeImage.representations.compactMap({ $0 as? NSBitmapImageRep }) {
            let scale = Int(CGFloat(bitmap.pixelsWide) / claudeImage.size.width)
            for column in 0..<2 {
                precondition(barBandCount(in: bitmap, start: (column * 60 + 31) * scale,
                                          end: (column * 60 + 54) * scale) == 2)
            }
            try bitmap.representation(using: .png, properties: [:])!
                .write(to: output.appendingPathComponent("claude-only-two-accounts-\(scale)x.png"))
        }
        let selection = claudeOnly.menuBarAccountSelection
        let beforeHiding = claudeOnly.dashboardState
        claudeOnly.setAccountVisible(primary.id, false)
        precondition(claudeOnly.dashboardState == beforeHiding && !claudeOnly.isRefreshing)
        precondition(claudeOnly.statusMenuAccounts.map(\.accountID) == [second.id])
        precondition(claudeOnly.dashboardServices.allSatisfy { $0.accountID != primary.id })
        precondition(claudeOnly.providerSettingsServices(for: .claude).contains { $0.accountID == primary.id })
        precondition(claudeOnly.lastRefreshText == "8 accounts out of date")
        let relaunched = AppModel(snapshotStore: proofStore, accountStore: proofAccounts,
                                  analytics: ProjectAnalyticsModel(defaults: analyticsDefaults, home: output))
        precondition(relaunched.statusMenuAccounts.map(\.accountID) == [second.id])
        precondition(relaunched.menuBarAccountSelection == selection)
        relaunched.setAccountVisible(primary.id, true)
        precondition(relaunched.statusMenuAccounts.map(\.accountID) == [primary.id, second.id])
        claudeOnly.setAccountVisible(primary.id, true)
        precondition(claudeOnly.dashboardServices.count == 9 && claudeOnly.menuBarAccountSelection == selection)
        print("PASS: independent account visibility, retained data, stale count, saved order and relaunch")
        claudeOnly.hideMenuBarAccount(primary.id, for: .claude)
        claudeOnly.hideMenuBarAccount(second.id, for: .claude)
        precondition(claudeOnly.statusMenuAccounts.isEmpty)
        let emptyIcon = claudeRenderer.makeCapacityStatusImage(for: NSAppearance(named: .darkAqua))!
        precondition(emptyIcon.size == NSSize(width: 16, height: 16) && emptyIcon.isTemplate)
        precondition(emptyIcon.tiffRepresentation?.isEmpty == false)
        let hiddenRestored = AppModel(snapshotStore: proofStore, accountStore: proofAccounts,
                                     analytics: ProjectAnalyticsModel(defaults: analyticsDefaults, home: output))
        precondition(hiddenRestored.statusMenuAccounts.isEmpty)
        precondition(hiddenRestored.dashboardState.services.contains { $0.accountID == chatGPT.id })
        records.append(["name": "claude-only-two-accounts", "accounts": 2, "columns": 2,
                        "separateLimitRows": true, "width": 116, "height": 16, "scales": [1, 2]])
        try writeAccountGridExamples(examples, output: output)
        try writeArrangementExamples(model: model, renderer: renderer, output: output)
        try JSONSerialization.data(withJSONObject: records, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("records.json"))
        withExtendedLifetime(observation) { }
        withExtendedLifetime(arrangementObservation) { }
        withExtendedLifetime(limitObservation) { }
        print("PASS: \(records.count) native renders, independent Claude account limits (100/7 and 66/47), queued account/arrangement/limit changes without refresh, persisted layout, compact fallback for invalid preferences, exact bar-band counts in all three layouts, account-column limit endpoints at 1x/2x, all limits/percentages/colors/appearances, bounded +N overflow, nine selected accounts preserved, reorder/hide, unavailable provider, missing Session stays unknown in By account, exactly two Claude-only columns, all accounts hidden with visible fallback icon and connected dashboard preserved")
    }

    private static func barBandCount(in bitmap: NSBitmapImageRep, start: Int, end: Int) -> Int {
        var bands = 0
        var wasFilled = false
        for y in 0..<bitmap.pixelsHigh {
            let filled = (start..<end).contains { x in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.05 }
            if filled && !wasFilled { bands += 1 }
            wasFilled = filled
        }
        return bands
    }

    private static func writeLimitComparison(total: NSImage, both: NSImage, byAccount: NSImage, output: URL) throws {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 650, height: 372))
        view.appearance = NSAppearance(named: .darkAqua)
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(calibratedWhite: 0.16, alpha: 1).cgColor
        func label(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat = 12, bold: Bool = false) {
            let field = NSTextField(labelWithString: text)
            field.font = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            field.textColor = .white
            field.frame = NSRect(x: x, y: y, width: 610, height: 22)
            view.addSubview(field)
        }
        label("Session und Gesamtlimit je Konto", x: 20, y: 328, size: 18, bold: true)
        label("Original-Renderer · Beispielwerte · 2x vergrößert · ohne Farben", x: 20, y: 304, size: 11)
        for (index, entry) in [("By provider + Total", total), ("By provider + Both", both), ("By account + Both", byAccount)].enumerated() {
            let y = CGFloat(248 - index * 72)
            label(entry.0, x: 20, y: y, bold: true)
            let imageView = NSImageView(image: entry.1)
            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.frame = NSRect(x: 256, y: y - 8, width: entry.1.size.width * 2, height: entry.1.size.height * 2)
            view.addSubview(imageView)
        }
        label("By account: ChatGPT | Claude (100 / 7 %) | Claude Pat (66 / 47 %)", x: 20, y: 52, size: 11)
        label("Je Konto: Session oben, Gesamtlimit unten", x: 20, y: 30, size: 11)
        let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1300, pixelsHigh: 744,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!
            .write(to: output.appendingPathComponent("patrick-session-total.png"))
        window.close()
    }

    private static func writeAccountGridExamples(_ examples: [Int: NSImage], output: URL) throws {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 488, height: 320))
        view.appearance = NSAppearance(named: .aqua)
        view.wantsLayer = true
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
        func label(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat = 12, bold: Bool = false) {
            let field = NSTextField(labelWithString: text)
            field.font = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            field.textColor = .labelColor
            field.frame = NSRect(x: x, y: y, width: 488 - x - 16, height: 20)
            view.addSubview(field)
        }
        label("Compact menu-bar accounts", x: 20, y: 278, size: 16, bold: true)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        label("Example cached data · Version \(version)", x: 20, y: 256, size: 11)
        label("Accounts", x: 20, y: 224, bold: true)
        label("Native size", x: 170, y: 224, bold: true)
        label("2× detail", x: 300, y: 224, bold: true)
        for (row, count) in [2, 3, 4, 6].enumerated() {
            let image = examples[count]!
            let y = CGFloat(176 - row * 42)
            label("\(count) accounts", x: 20, y: y, bold: true)
            for (x, scale) in [(CGFloat(180), CGFloat(1)), (CGFloat(310), CGFloat(2))] {
                let imageView = NSImageView(image: image)
                imageView.imageScaling = .scaleProportionallyUpOrDown
                imageView.frame = NSRect(x: x, y: y + 10 - image.size.height * scale / 2,
                                         width: image.size.width * scale, height: image.size.height * scale)
                view.addSubview(imageView)
            }
        }
        label("One bar per account · Hover for names · Reset: Fri 12:00", x: 20, y: 18, size: 11)
        let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 976, pixelsHigh: 640,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!
            .write(to: output.appendingPathComponent("menu-bar-accounts.png"))
        window.close()
    }

    private static func writeArrangementExamples(model: AppModel, renderer: AppDelegate, output: URL) throws {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 732, height: 180))
        view.appearance = NSAppearance(named: .aqua)
        view.wantsLayer = true
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
        model.setStatusMenuLimitDisplay(.both)
        model.setStatusMenuShowsPercentages(false)
        model.setStatusMenuUsesColor(true)
        for (index, arrangement) in MenuBarAccountArrangement.allCases.enumerated() {
            let x = CGFloat(20 + index * 244)
            let title = NSTextField(labelWithString: arrangement.title + (arrangement == .compact ? " (Default)" : ""))
            title.font = .systemFont(ofSize: 14, weight: .semibold)
            title.textColor = .labelColor
            title.frame = NSRect(x: x, y: 135, width: 224, height: 24)
            view.addSubview(title)
            model.setStatusMenuAccountArrangement(arrangement)
            let image = renderer.makeCapacityStatusImage(for: NSAppearance(named: .aqua))!
            let imageView = NSImageView(image: image)
            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.frame = NSRect(x: x, y: 75, width: image.size.width * 2, height: image.size.height * 2)
            view.addSubview(imageView)
        }
        let note = NSTextField(labelWithString: "Three accounts · Two providers · Synthetic data")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .labelColor
        note.frame = NSRect(x: 20, y: 22, width: 448, height: 20)
        view.addSubview(note)
        let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1464, pixelsHigh: 360,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!
            .write(to: output.appendingPathComponent("menu-bar-layout-options.png"))
        window.close()
    }
}
