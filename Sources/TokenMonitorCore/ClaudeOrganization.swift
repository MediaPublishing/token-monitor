import Foundation

public struct ClaudeOrganization: Codable, Equatable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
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
