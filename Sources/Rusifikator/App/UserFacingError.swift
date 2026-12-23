import Foundation

enum UserFacingError {
    static func message(for error: any Error, fallback: String) -> String {
        if let apiError = error as? APIError,
           let description = apiError.errorDescription {
            return description
        }
        if let credentialError = error as? CredentialStoreError,
           let description = credentialError.errorDescription {
            return description
        }
        if let validationError = error as? SettingsValidationError,
           let description = validationError.errorDescription {
            return description
        }
        if let loginItemError = error as? LoginItemError,
           let description = loginItemError.errorDescription {
            return description
        }
        return fallback
    }
}
