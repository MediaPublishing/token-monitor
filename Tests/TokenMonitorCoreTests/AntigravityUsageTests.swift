import Foundation
import Testing
@testable import TokenMonitorCore

struct AntigravityUsageParserTests {
    private let berlin = TimeZone(identifier: "Europe/Berlin")!

    private func date(_ iso: String) -> Date {
        ISO8601DateFormatter().date(from: iso)!
    }

    @Test func readsStarterQuotaWithOnlyAWeeklyGeminiLimit() throws {
        let data = try FixtureLoader.data(named: "antigravity-usage-starter", withExtension: "json")
        let now = date("2026-12-19T01:27:00Z")
        let snapshot = try AntigravityUsageParser(timeZone: berlin).parse(data, now: now)

        #expect(snapshot.service == .antigravity)
        #expect(snapshot.capturedAt == now)
        #expect(snapshot.url == "https://antigravity.google/docs/cli/commands/usage")
        #expect(snapshot.metrics.map(\.key) == ["weekly-limit"])
        let weekly = try #require(snapshot.metric(for: "weekly-limit"))
        #expect(weekly.title == "Gemini weekly")
        #expect(weekly.valueText == "72% remaining")
        #expect(abs((weekly.progress ?? 0) - 0.7246968150138855) < 0.000001)
        #expect(weekly.subtitle == "Resets Dec 25 08:32")
        #expect(weekly.resetLabel(capturedAt: now, timeZone: berlin) == "Reset: Fri 25 Dec 08:32")
        #expect(snapshot.statusMenuTotalScore == weekly.progress)
        #expect(snapshot.statusMenuSessionScore == nil)
    }

    /// Captured from an AI Ultra account whose Claude and GPT weekly limit was used up:
    /// agy then reports that group's 5-hour bucket as disabled, without a reset time.
    @Test func readsBothModelGroupsWithGeminiAsThePrimaryLimits() throws {
        let data = try FixtureLoader.data(named: "antigravity-usage-ultra", withExtension: "json")
        let snapshot = try AntigravityUsageParser(timeZone: berlin).parse(data, now: date("2026-12-19T03:29:00Z"))

        #expect(snapshot.metrics.map(\.key) == ["five-hour-limit", "weekly-limit", "3p-weekly-limit"])
        #expect(snapshot.metrics.map(\.title) == ["Gemini 5 hour", "Gemini weekly", "Claude and GPT weekly"])
        #expect(snapshot.metrics.map(\.valueText) == ["100% remaining", "98% remaining", "0% remaining"])
        #expect(snapshot.metric(for: "five-hour-limit")?.subtitle == "Resets Dec 19 09:29")
        #expect(snapshot.metric(for: "weekly-limit")?.subtitle == "Resets Dec 23 00:29")
        #expect(snapshot.metric(for: "3p-weekly-limit")?.subtitle == "Resets Dec 25 05:46")
        #expect(snapshot.metric(for: "3p-five-hour-limit") == nil)
        #expect(snapshot.statusMenuSessionScore == 1)
        #expect(abs((snapshot.statusMenuTotalScore ?? 0) - 0.9860697388648987) < 0.000001)
        #expect(abs((snapshot.capacityScore ?? 0) - 0.9860697388648987) < 0.000001)

        // A used-up Claude and GPT group does not mark the Gemini-driven account as exhausted.
        let status = ServiceStatus(service: .antigravity, snapshot: snapshot, refreshState: .success(lastSuccess: snapshot.capturedAt))
        #expect(status.capacityNotice == nil)
    }

    @Test func skipsDisabledBuckets() throws {
        let json = #"{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-5h","window":"5h","disabled":true,"remaining_fraction":1},{"id":"gemini-weekly","window":"weekly","disabled":false,"remaining_fraction":0}]}]}}}"#
        let snapshot = try AntigravityUsageParser(timeZone: berlin).parse(Data(json.utf8), now: .now)
        #expect(snapshot.metrics.map(\.key) == ["weekly-limit"])
        #expect(snapshot.metrics.first?.valueText == "0% remaining")
    }

    @Test func recognisesWindowsFromTheBucketIdWhenTheWindowFieldIsMissing() throws {
        let json = #"{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-5h","remaining_fraction":0.2},{"id":"gemini-weekly","remaining_fraction":0.5}]}]}}}"#
        let snapshot = try AntigravityUsageParser(timeZone: berlin).parse(Data(json.utf8), now: .now)
        #expect(snapshot.metrics.map(\.key) == ["five-hour-limit", "weekly-limit"])
        #expect(snapshot.metrics.allSatisfy { $0.subtitle == nil })

        let status = ServiceStatus(service: .antigravity, snapshot: snapshot, refreshState: .success(lastSuccess: .now))
        #expect(status.capacityNotice == .low(.session))
    }

    @Test func skipsUnknownWindowsAndPastResets() throws {
        let json = #"{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-daily","window":"daily","remaining_fraction":0.5},{"id":"gemini-weekly","window":"weekly","remaining_fraction":1.4,"reset_time":"2026-12-01T00:00:00Z"}]}]}}}"#
        let snapshot = try AntigravityUsageParser(timeZone: berlin).parse(Data(json.utf8), now: date("2026-12-19T00:00:00Z"))
        #expect(snapshot.metrics.map(\.key) == ["weekly-limit"])
        #expect(snapshot.metrics.first?.progress == 1)
        #expect(snapshot.metrics.first?.valueText == "100% remaining")
        #expect(snapshot.metrics.first?.subtitle == nil)
    }

    @Test(arguments: [
        (#"{"status":"SUCCESS","command":{"data":{"groups":[]}}}"#, UsageParseError.unsupportedLayout("agy usage reported no quota limits.")),
        (#"{"status":"ERROR"}"#, UsageParseError.unsupportedLayout("agy usage failed (ERROR).")),
        (#"{"status":"ERROR","response":"Not signed in. Run agy to sign in."}"#, UsageParseError.authRequired("Sign in with agy in Terminal")),
        ("agy: unknown command", UsageParseError.unsupportedLayout("Could not read agy usage. Update the Antigravity CLI."))
    ])
    func reportsOutputWithoutQuota(output: String, expected: UsageParseError) {
        #expect(throws: expected) {
            try AntigravityUsageParser().parse(Data(output.utf8), now: .now)
        }
    }
}

struct AntigravityUsageReaderTests {
    private func fakeAgy(_ body: String) throws -> String {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("token-monitor-agy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("agy")
        try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    private func fixturePath() throws -> String {
        try #require(Bundle.module.url(forResource: "antigravity-usage-starter", withExtension: "json",
                                       subdirectory: "Fixtures")).path
    }

    @Test func runsOnlyUsageJSONWithoutTheAppEnvironment() async throws {
        let agy = try fakeAgy("""
        [ "$#" -eq 2 ] && [ "$1" = "usage" ] && [ "$2" = "--json" ] || { echo "unexpected arguments" >&2; exit 3; }
        [ -z "$GEMINI_API_KEY" ] || exit 4
        cat '\(try fixturePath())'
        """)
        let reader = AntigravityUsageReader(executableCandidates: ["/nonexistent/agy", agy], timeout: 10)
        #expect(reader.executablePath == agy)
        let snapshot = try await reader.read()
        #expect(snapshot.service == .antigravity)
        #expect(snapshot.metrics.map(\.key) == ["weekly-limit"])
    }

    @Test func keepsOnlyNeutralVariablesInTheEnvironment() {
        let environment = AntigravityUsageReader.environment(from: [
            "HOME": "/Users/example", "USER": "example", "TMPDIR": "/tmp/example/",
            "PATH": "/tmp/untrusted", "GEMINI_API_KEY": "not-for-agy", "ANTHROPIC_API_KEY": "not-for-agy"
        ])
        #expect(environment == [
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8",
            "HOME": "/Users/example", "USER": "example", "TMPDIR": "/tmp/example/"
        ])
    }

    @Test func asksToInstallTheCLIWhenItIsMissing() async {
        let reader = AntigravityUsageReader(executableCandidates: ["/nonexistent/agy"])
        await #expect(throws: UsageParseError.authRequired(AntigravityUsageReader.notInstalledMessage)) {
            try await reader.read()
        }
    }

    @Test func mapsAFailedSignInToLoginRequired() async throws {
        let reader = AntigravityUsageReader(executableCandidates: [try fakeAgy("echo 'Error: not signed in' >&2; exit 1")])
        await #expect(throws: UsageParseError.authRequired(ServiceKind.antigravity.loginRequiredMessage)) {
            try await reader.read()
        }
    }

    @Test func reportsTheExitCodeOfAnUnexplainedFailure() async throws {
        let reader = AntigravityUsageReader(executableCandidates: [try fakeAgy("exit 2")])
        await #expect(throws: UsageParseError.unsupportedLayout("agy usage exited with code 2")) {
            try await reader.read()
        }
    }

    @Test func stopsAHangingCommandAfterTheTimeout() async throws {
        let reader = AntigravityUsageReader(executableCandidates: [try fakeAgy("exec sleep 20")], timeout: 1)
        let started = Date()
        await #expect(throws: UsageParseError.unsupportedLayout("agy usage timed out after 1 s")) {
            try await reader.read()
        }
        #expect(Date().timeIntervalSince(started) < 8)
    }

    @Test func cancellingTheTaskStopsTheCommand() async throws {
        let reader = AntigravityUsageReader(executableCandidates: [try fakeAgy("exec sleep 20")], timeout: 30)
        let started = Date()
        let task = Task { try await reader.read() }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(Date().timeIntervalSince(started) < 8)
    }

    @Test func aCancelWhileIdleDoesNotStopTheNextRead() async throws {
        let reader = AntigravityUsageReader(executableCandidates: [try fakeAgy("cat '\(try fixturePath())'")])
        reader.cancel()
        let snapshot = try await reader.read()
        #expect(snapshot.metrics.count == 1)
    }

    @Test func cancelStopsARunningRead() async throws {
        let reader = AntigravityUsageReader(executableCandidates: [try fakeAgy("exec sleep 20")], timeout: 30)
        let task = Task { try await reader.read() }
        try await Task.sleep(nanoseconds: 300_000_000)
        reader.cancel()
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }
}
