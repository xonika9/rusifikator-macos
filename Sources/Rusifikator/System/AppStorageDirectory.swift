import Foundation

enum AppStorageDirectory {
    static let dataDirectoryEnvironmentKey = "RUSIFIKATOR_DATA_DIR"

    static func defaultURL() -> URL {
        let fileManager = FileManager.default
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
    /// non-root, NUL-free path that does not resolve to the filesystem root.
    static func validatedOverrideDirectoryURL(from rawValue: String?) -> URL? {
        guard let rawValue, !rawValue.isEmpty, rawValue.hasPrefix("/") else {
            return nil
        }
        guard !rawValue.unicodeScalars.contains("\0") else {
            return nil
        }
        let rawURL = URL(fileURLWithPath: rawValue, isDirectory: true)
        let standardized = rawURL.standardizedFileURL
        guard standardized.path != "/", standardized.path.hasPrefix("/") else {
            return nil
        }
        let resolvedStandardized = standardized.resolvingSymlinksInPath()
        guard resolvedStandardized.path != "/", resolvedStandardized.path.hasPrefix("/") else {
            return nil
        }
        let resolvedRaw = rawURL.resolvingSymlinksInPath().standardizedFileURL
        guard resolvedRaw.path != "/", resolvedRaw.path.hasPrefix("/") else {
            return nil
        }
        return standardized
    }

    static func url(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override = validatedOverrideDirectoryURL(
            from: environment[dataDirectoryEnvironmentKey]
        ) {
            return override
        }
        return defaultURL()
    }
}
