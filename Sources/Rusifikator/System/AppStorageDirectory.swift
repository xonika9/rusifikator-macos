import Foundation

enum AppStorageDirectory {
    static let dataDirectoryEnvironmentKey = "RUSIFIKATOR_DATA_DIR"

    static func defaultURL(fileManager: FileManager = .default) -> URL {
        let applicationSupport = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? fileManager.temporaryDirectory

        return applicationSupport.appendingPathComponent(
            "Rusifikator",
            isDirectory: true
        )
    }

    /// Validates a `RUSIFIKATOR_DATA_DIR` override: it must be an absolute,
    /// non-root, NUL-free path.
    static func validatedOverrideDirectoryURL(from rawValue: String?) -> URL? {
        guard let rawValue, !rawValue.isEmpty, rawValue.hasPrefix("/") else {
            return nil
        }
        guard !rawValue.unicodeScalars.contains("\0") else {
            return nil
        }
        let standardized = URL(fileURLWithPath: rawValue, isDirectory: true).standardizedFileURL
        guard standardized.path != "/", standardized.path.hasPrefix("/") else {
            return nil
        }
        return standardized
    }

    static func url(
        fileManager: FileManager = .default,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override = validatedOverrideDirectoryURL(
            from: environment[dataDirectoryEnvironmentKey]
        ) {
            return override
        }
        return defaultURL(fileManager: fileManager)
    }
}
