import Foundation

enum APIKeyValidator {
    /// Trims surrounding whitespace and rejects control characters left inside
    /// the key. An empty result is returned as-is so callers can keep their
    /// own empty-field behavior.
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
