import Foundation

enum FixtureError: Error { case missing(String) }

/// Loads `Fixtures/<name>.json` from the test bundle.
func fixture(_ name: String) throws -> Data {
    guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures") else {
        throw FixtureError.missing(name)
    }
    return try Data(contentsOf: url)
}

func fixtureString(_ name: String) throws -> String {
    String(decoding: try fixture(name), as: UTF8.self)
}
