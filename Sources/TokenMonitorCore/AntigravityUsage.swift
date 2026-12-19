import Foundation

/// Antigravity has no usage web page. Its CLI prints the quota of the signed-in
/// account with `agy usage --json` without starting a session
/// (https://antigravity.google/docs/cli/commands/usage). Only enabled quota buckets
/// with a known window and a remaining fraction count; the text summary is ignored.
public struct AntigravityUsageParser: Sendable {
    let timeZone: TimeZone

    public init(timeZone: TimeZone = .current) {
        self.timeZone = timeZone
    }

    public func parse(_ data: Data, now: Date) throws -> ServiceSnapshot {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let output = try? decoder.decode(Output.self, from: data) else {
            if Self.mentionsSignIn(data) {
                throw UsageParseError.authRequired(ServiceKind.antigravity.loginRequiredMessage)
            }
            throw UsageParseError.unsupportedLayout("Could not read agy usage. Update the Antigravity CLI.")
        }
        guard output.status == "SUCCESS" else {
            if Self.mentionsSignIn(data) {
                throw UsageParseError.authRequired(ServiceKind.antigravity.loginRequiredMessage)
            }
            throw UsageParseError.unsupportedLayout("agy usage failed (\(output.status ?? "no status")).")
        }

        var primary: [UsageMetric] = []
        var others: [UsageMetric] = []
        for group in output.command?.data?.groups ?? [] {
            let groupName = (group.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            for bucket in group.buckets ?? [] {
                // agy marks the 5-hour bucket disabled while the weekly limit is used up; it does not apply then.
                guard bucket.disabled != true else { continue }
                guard let id = bucket.id, let fraction = bucket.remainingFraction, fraction.isFinite,
                      let window = Window(id: id, window: bucket.window) else { continue }
                let isPrimary = Self.isGeminiGroup(groupName, bucketID: id)
                let keyPrefix = isPrimary ? "" : Self.keyPrefix(bucketID: id, groupName: groupName)
                guard isPrimary || !keyPrefix.isEmpty else { continue }
                let label = Self.groupLabel(groupName, isPrimary: isPrimary)
                let remaining = min(max(fraction, 0), 1)
                let metric = UsageMetric(
                    key: keyPrefix.isEmpty ? window.key : "\(keyPrefix)-\(window.key)",
                    title: "\(label) \(window.title)",
                    valueText: "\(Int((remaining * 100).rounded(.down)))% remaining",
                    subtitle: resetText(bucket.resetTime, now: now),
                    progress: remaining,
                    style: .progress
                )
                if isPrimary {
                    if !primary.contains(where: { $0.key == metric.key }) { primary.append(metric) }
                } else if !others.contains(where: { $0.key == metric.key }) {
                    others.append(metric)
                }
            }
        }
        let metrics = Self.ordered(primary) + Self.ordered(others)
        guard !metrics.isEmpty else {
            throw UsageParseError.unsupportedLayout("agy usage reported no quota limits.")
        }
        return ServiceSnapshot(service: .antigravity, capturedAt: now, pageTitle: "agy usage",
                               url: ServiceKind.antigravity.usageURL.absoluteString, metrics: metrics)
    }

    /// "Resets Dec 25 08:32" in local time; `UsageMetric` turns it into an exact reset instant.
    func resetText(_ raw: String?, now: Date) -> String? {
        guard let raw else { return nil }
        let iso = ISO8601DateFormatter()
        var date = iso.date(from: raw)
        if date == nil {
            iso.formatOptions.insert(.withFractionalSeconds)
            date = iso.date(from: raw)
        }
        guard let date, date > now else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "MMM d HH:mm"
        return "Resets \(formatter.string(from: date))"
    }

    static func mentionsSignIn(_ data: Data) -> Bool {
        let text = String(decoding: data, as: UTF8.self).lowercased()
        return ["not signed in", "not logged in", "please sign in", "please log in", "login required",
                "sign in required", "unauthenticated", "run agy to sign in"].contains(where: text.contains)
    }

    private static func isGeminiGroup(_ groupName: String, bucketID: String) -> Bool {
        groupName.localizedCaseInsensitiveContains("gemini") || bucketID.lowercased().hasPrefix("gemini-")
    }

    private static func groupLabel(_ groupName: String, isPrimary: Bool) -> String {
        let label = groupName.replacingOccurrences(of: #"\s+models?$"#, with: "",
                                                   options: [.regularExpression, .caseInsensitive])
        if label.isEmpty { return isPrimary ? "Gemini" : "Other models" }
        return label
    }

    /// "3p-weekly" becomes "3p"; the group name is the fallback for an id without a prefix.
    private static func keyPrefix(bucketID: String, groupName: String) -> String {
        let lower = bucketID.lowercased()
        let base = lower.range(of: "-", options: .backwards).map { String(lower[..<$0.lowerBound]) } ?? ""
        let source = base.isEmpty ? groupName.lowercased() : base
        return source.replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    private static func ordered(_ metrics: [UsageMetric]) -> [UsageMetric] {
        metrics.filter { $0.key.hasSuffix(Window.fiveHour.key) } + metrics.filter { $0.key.hasSuffix(Window.weekly.key) }
    }

    enum Window {
        case fiveHour, weekly

        init?(id: String, window: String?) {
            let kind = (window ?? "").lowercased()
            let id = id.lowercased()
            if kind.contains("week") || id.hasSuffix("weekly") || id.hasSuffix("-week") {
                self = .weekly
            } else if kind.contains("hour") || kind.contains("5h") || id.hasSuffix("-5h") || id.contains("five") {
                self = .fiveHour
            } else {
                return nil
            }
        }

        var key: String { self == .fiveHour ? "five-hour-limit" : "weekly-limit" }
        var title: String { self == .fiveHour ? "5 hour" : "weekly" }
    }

    private struct Output: Decodable {
        let status: String?
        let command: Command?

        struct Command: Decodable { let data: Payload? }
        struct Payload: Decodable { let groups: [Group]? }
        struct Group: Decodable {
            let name: String?
            let buckets: [Bucket]?
        }
        struct Bucket: Decodable {
            let id: String?
            let window: String?
            let disabled: Bool?
            let remainingFraction: Double?
            let resetTime: String?
        }
    }
}

/// Runs `agy usage --json` with a minimal environment and a time limit. It never
/// starts a session, sends a prompt or passes API keys from the app's environment.
public final class AntigravityUsageReader: @unchecked Sendable {
    public static var defaultExecutableCandidates: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/opt/homebrew/bin/agy", "/usr/local/bin/agy", "\(home)/.local/bin/agy", "\(home)/bin/agy"]
    }

    public static let notInstalledMessage = "Install the Antigravity CLI (agy) to show its limits"

    let executableCandidates: [String]
    let timeout: TimeInterval
    let parser: AntigravityUsageParser
    private let current = RunningCommand()

    public init(executableCandidates: [String] = AntigravityUsageReader.defaultExecutableCandidates,
                timeout: TimeInterval = 30, parser: AntigravityUsageParser = AntigravityUsageParser()) {
        self.executableCandidates = executableCandidates
        self.timeout = timeout
        self.parser = parser
    }

    public var executablePath: String? {
        executableCandidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public func read(now: @Sendable () -> Date = { Date() }) async throws -> ServiceSnapshot {
        guard let path = executablePath else {
            throw UsageParseError.authRequired(Self.notInstalledMessage)
        }
        let result = try await run(path)
        try Task.checkCancellation()
        if result.timedOut {
            throw UsageParseError.unsupportedLayout("agy usage timed out after \(Int(timeout.rounded(.up))) s")
        }
        do {
            return try parser.parse(result.output, now: now())
        } catch UsageParseError.unsupportedLayout(let message) where result.exitCode != 0 {
            if AntigravityUsageParser.mentionsSignIn(result.output + result.errors) {
                throw UsageParseError.authRequired(ServiceKind.antigravity.loginRequiredMessage)
            }
            throw UsageParseError.unsupportedLayout(result.output.isEmpty
                ? "agy usage exited with code \(result.exitCode)" : message)
        }
    }

    /// Stops a running read; the pending `read` then ends with `CancellationError`.
    public func cancel() {
        current.terminate()
    }

    static func environment(from base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                           "LANG": "en_US.UTF-8"]
        for key in ["HOME", "USER", "LOGNAME", "TMPDIR"] {
            if let value = base[key] { environment[key] = value }
        }
        return environment
    }

    private struct Result: Sendable {
        let output: Data
        let errors: Data
        let exitCode: Int32
        let timedOut: Bool
    }

    private func run(_ path: String) async throws -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["usage", "--json"]
        process.environment = Self.environment()
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        let collected = CollectedOutput()
        let readers = DispatchGroup()
        let timeout = self.timeout
        let current = self.current
        current.begin()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Result, Error>) in
                readers.enter()
                readers.enter()
                process.terminationHandler = { finished in
                    let exitCode = finished.terminationStatus
                    DispatchQueue.global().async {
                        // A child process may keep a pipe open after agy ends; do not wait for it.
                        _ = readers.wait(timeout: .now() + 2)
                        current.clear()
                        if collected.cancelled {
                            continuation.resume(throwing: CancellationError())
                        } else {
                            continuation.resume(returning: Result(output: collected.output, errors: collected.errors,
                                                                  exitCode: exitCode, timedOut: collected.timedOut))
                        }
                    }
                }
                do {
                    try process.run()
                } catch {
                    readers.leave()
                    readers.leave()
                    current.clear()
                    continuation.resume(throwing: UsageParseError.unsupportedLayout("Could not start agy"))
                    return
                }
                current.set(process, collected: collected)
                DispatchQueue.global().async {
                    collected.setOutput(output.fileHandleForReading.readDataToEndOfFile())
                    readers.leave()
                }
                DispatchQueue.global().async {
                    collected.setErrors(errors.fileHandleForReading.readDataToEndOfFile())
                    readers.leave()
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    current.timeOut(process)
                }
            }
        } onCancel: {
            current.cancel()
        }
    }
}

/// Mutable state shared between the process callbacks; every access holds the lock.
private final class CollectedOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var outputData = Data()
    private var errorData = Data()
    private var didTimeOut = false
    private var didCancel = false

    var output: Data { lock.withLock { outputData } }
    var errors: Data { lock.withLock { errorData } }
    var timedOut: Bool { lock.withLock { didTimeOut } }
    var cancelled: Bool { lock.withLock { didCancel } }

    func setOutput(_ data: Data) { lock.withLock { outputData = data } }
    func setErrors(_ data: Data) { lock.withLock { errorData = data } }
    func markTimedOut() { lock.withLock { didTimeOut = true } }
    func markCancelled() { lock.withLock { didCancel = true } }
}

private final class RunningCommand: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var collected: CollectedOutput?
    private var active = false
    private var cancelRequested = false

    /// A cancel before the process starts applies to this read only, never to a later one.
    func begin() {
        lock.withLock {
            active = true
            cancelRequested = false
        }
    }

    func set(_ process: Process, collected: CollectedOutput) {
        let cancelNow: Bool = lock.withLock {
            self.process = process
            self.collected = collected
            let pending = cancelRequested
            cancelRequested = false
            return pending
        }
        if cancelNow {
            collected.markCancelled()
            process.terminate()
        }
    }

    func clear() {
        lock.withLock {
            process = nil
            collected = nil
            active = false
            cancelRequested = false
        }
    }

    func timeOut(_ expected: Process) {
        let target: (Process, CollectedOutput)? = lock.withLock {
            guard let process, process === expected, process.isRunning, let collected else { return nil }
            return (process, collected)
        }
        guard let (process, collected) = target else { return }
        collected.markTimedOut()
        process.terminate()
    }

    func cancel() {
        let target: (Process, CollectedOutput)? = lock.withLock {
            guard let process, let collected else {
                if active { cancelRequested = true }
                return nil
            }
            return (process, collected)
        }
        guard let (process, collected) = target else { return }
        collected.markCancelled()
        if process.isRunning { process.terminate() }
    }

    func terminate() {
        cancel()
    }
}
