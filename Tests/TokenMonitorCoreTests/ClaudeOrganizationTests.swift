import Foundation
import Testing
@testable import TokenMonitorCore

struct ClaudeOrganizationTests {
    private let personal = ClaudeOrganization(id: "aaaaaaaa-0000-0000-0000-000000000001", name: "Personal")
    private let team = ClaudeOrganization(id: "aaaaaaaa-0000-0000-0000-000000000002", name: "Team")

    @Test func sanitizedOrganizationsRequireFullUUIDsAndPreserveOrder() {
        let invalid = ["", "not-a-uuid", String(repeating: "z", count: 36), personal.id + "\n",
                       personal.id.replacingOccurrences(of: "-", with: "")]
            .map { ClaudeOrganization(id: $0, name: "Invalid") }
        let uppercase = ClaudeOrganization(id: personal.id.uppercased(), name: "Personal")
        #expect(ClaudeOrganization.sanitized(invalid + [team, uppercase]) == [team, uppercase])
        #expect(ClaudeOrganization.sanitized([]).isEmpty)
    }

    @Test func sanitizedNamesAreTrimmedAndEmptyNamesHaveAFallback() {
        #expect(ClaudeOrganization.sanitized([
            .init(id: personal.id, name: " \n Personal \t "),
            .init(id: team.id, name: "\n\t "),
            .init(id: personal.id, name: "")
        ]) == [personal, .init(id: team.id, name: "Organization"),
               .init(id: personal.id, name: "Organization")])
    }

    @Test func sanitizedNamesAreCappedAtEightyCharacters() {
        for character in ["x", "🦊", "👩🏽‍💻"] {
            let name = String(repeating: character, count: 81)
            let result = ClaudeOrganization.sanitized([.init(id: personal.id, name: " \n" + name + "\t ")])
            #expect(result == [.init(id: personal.id, name: String(repeating: character, count: 80))])
        }
        let boundary = String(repeating: "x", count: 80)
        #expect(ClaudeOrganization.sanitized([.init(id: personal.id, name: boundary)]).first?.name == boundary)
    }

    @Test func sanitizedOrganizationsKeepTheFirstTwentyValidEntries() {
        let organizations = (0..<21).map { index in
            ClaudeOrganization(id: String(format: "aaaaaaaa-0000-0000-0000-%012d", index), name: "Organization \(index)")
        }
        let invalid = Array(repeating: ClaudeOrganization(id: "invalid", name: "Ignored"), count: 21)
        #expect(ClaudeOrganization.sanitized(invalid + organizations) == Array(organizations.prefix(20)))
        #expect(ClaudeOrganization.sanitized(Array(organizations.prefix(20))) == Array(organizations.prefix(20)))
    }

    @Test func automaticDoesNotPickAnOrganization() {
        #expect(ClaudeOrganizationChoice.resolve(chosen: nil, available: []) == .automatic)
        #expect(ClaudeOrganizationChoice.resolve(chosen: nil, available: [personal, team]) == .automatic)
    }

    @Test func explicitChoiceUsesOnlyTheAvailableList() {
        #expect(ClaudeOrganizationChoice.resolve(chosen: personal.id, available: [team, personal]) == .chosen(personal))
        #expect(ClaudeOrganizationChoice.resolve(chosen: team.id.uppercased(), available: [personal, team]) == .chosen(team))
        #expect(ClaudeOrganizationChoice.resolve(chosen: personal.id, available: [team]) == .notFound)
        #expect(ClaudeOrganizationChoice.resolve(chosen: personal.id, available: []) == .notFound)
        #expect(ClaudeOrganizationChoice.resolve(chosen: "", available: [personal, team]) == .notFound)
    }

    @Test func oldAccountsDecodeAndNilOrganizationKeysAreOmitted() throws {
        let json = #"[{"id":"00000000-0000-0000-0000-000000000001","service":"claude","name":"Claude","isPrimary":true}]"#
        let accounts = try JSONDecoder().decode([MonitoredAccount].self, from: Data(json.utf8))
        let account = try #require(accounts.first)
        #expect(account.claudeOrganizationID == nil)
        #expect(account.claudeOrganizations == nil)
        let data = try JSONEncoder().encode(account)
        let keys = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(!keys.keys.contains("claudeOrganizationID"))
        #expect(!keys.keys.contains("claudeOrganizations"))
        #expect(try JSONDecoder().decode(MonitoredAccount.self, from: data) == account)
    }

    @Test func organizationChoicesRoundTripInTheAccountStore() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileAccountStore(directoryURL: directory)
        var account = MonitoredAccount(id: UUID(), service: .claude, name: "Fixture", isPrimary: false,
            claudeOrganizationID: personal.id, claudeOrganizations: [personal, team])
        try store.saveAccounts([account])
        #expect(try store.loadAccounts() == [account])
        account.claudeOrganizationID = nil
        account.claudeOrganizations = []
        try store.saveAccounts([account])
        #expect(try store.loadAccounts() == [account])
        let keys = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store.accountsURL)) as? [[String: Any]])
        #expect(!keys[0].keys.contains("claudeOrganizationID"))
        #expect(keys[0]["claudeOrganizations"] as? [String] == [])
    }

    @Test func discoveryAndMissingChoiceDecodeWithoutBecomingCapacity() throws {
        let decoder = JSONDecoder()
        let discovery = try decoder.decode(ClaudeUsageResponse.self, from: Data(#"{"outcome":"available","stage":"organizations","httpStatus":200,"organizations":[{"id":"aaaaaaaa-0000-0000-0000-000000000001","name":"Personal"},{"id":"aaaaaaaa-0000-0000-0000-000000000002","name":"Team"}]}"#.utf8))
        #expect(discovery.organizations == [personal, team])
        #expect(throws: UsageParseError.self) { try discovery.snapshot(now: .now) }
        let missing = try decoder.decode(ClaudeUsageResponse.self, from: Data(#"{"outcome":"organizationNotFound","stage":"organizations","httpStatus":200,"organizations":[]}"#.utf8))
        #expect(missing.outcome == .organizationNotFound)
        #expect(missing.organizations == [])
        #expect(missing.failureMessage == "Selected Claude organization is no longer available. Choose another in Settings.")
        #expect(throws: UsageParseError.self) { try missing.snapshot(now: .now) }
    }

    @Test func chosenOrganizationCannotInheritAnotherOrganizationsBankedResets() {
        let inventory = BankedResetInventory(capturedAt: .distantPast,
            groups: [.init(title: "Full reset", expiresAt: .distantFuture, expiryText: "")])
        let old = ServiceSnapshot(service: .claude, capturedAt: .distantPast, pageTitle: "Usage", url: "",
            metrics: [], bankedResets: inventory)
        let fresh = ServiceSnapshot(service: .claude, capturedAt: .now, pageTitle: "Usage", url: "", metrics: [])
        var state = DashboardState.initial(lastSnapshots: [.claude: old])
        DashboardReducer.reduce(&state, event: .service(.claude, .refreshSucceeded(fresh)))
        #expect(state.service(.claude).snapshot?.bankedResets == inventory)
        DashboardReducer.reduce(&state, event: .service(.claude, .refreshSucceeded(fresh, preserveBankedResets: false)))
        #expect(state.service(.claude).snapshot?.bankedResets == nil)
        DashboardReducer.reduce(&state, event: .service(.claude, .refreshFailed(message: "Selected Claude organization is no longer available. Choose another in Settings.")))
        #expect(state.service(.claude).connectionStatus == .stale)
        #expect(!state.service(.claude).needsLogin)
    }
    @Test func restoringAccountsKeepsTheChosenOrganization() {
        var primary = MonitoredAccount.primary(for: .claude)
        primary.claudeOrganizations = [personal, team]
        primary.claudeOrganizationID = personal.id
        let extra = MonitoredAccount(id: UUID(), service: .claude, name: "Work", isPrimary: false,
                                     claudeOrganizationID: team.id, claudeOrganizations: [personal, team])
        let restored = AccountMigration.restoring([primary, extra], legacySnapshots: [:])
        #expect(restored.first(where: { $0.id == primary.id }) == primary)
        #expect(restored.first(where: { $0.id == extra.id }) == extra)
    }
}
