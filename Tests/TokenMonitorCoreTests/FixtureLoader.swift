import Foundation
import Testing

enum FixtureLoader {
    static func text(named name: String) throws -> String {
        let url = Bundle.module.url(forResource: name, withExtension: "txt", subdirectory: "Fixtures")
        return try String(contentsOf: #require(url), encoding: .utf8)
    }

    static func data(named name: String, withExtension fileExtension: String) throws -> Data {
        let url = Bundle.module.url(forResource: name, withExtension: fileExtension, subdirectory: "Fixtures")
        return try Data(contentsOf: #require(url))
    }
}
