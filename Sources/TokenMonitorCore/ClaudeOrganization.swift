import Foundation

public struct ClaudeOrganization: Codable, Equatable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    public static func sanitized(_ organizations: [Self]) -> [Self] {
        organizations.lazy.filter { $0.id.count == 36 && UUID(uuidString: $0.id) != nil }
            .prefix(20).map { organization in
                let name = String(organization.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
                return Self(id: organization.id, name: name.isEmpty ? "Organization" : name)
            }
    }
}

public enum ClaudeOrganizationChoice: Equatable, Sendable {
    case automatic
    case chosen(ClaudeOrganization)
    case notFound

    public static func resolve(chosen: String?, available: [ClaudeOrganization]) -> Self {
        guard let chosen else { return .automatic }
        guard let organization = available.first(where: { $0.id.caseInsensitiveCompare(chosen) == .orderedSame }) else {
            return .notFound
        }
        return .chosen(organization)
    }
}
