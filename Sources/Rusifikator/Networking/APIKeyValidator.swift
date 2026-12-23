import Foundation

enum APIKeyValidator {
    static func normalized(_ rawValue: String) throws -> String {
        let key = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            return key
        }
        guard !key.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0)
        }) else {
            throw APIError.invalidAPIKey
        }
        return key
    }
}
