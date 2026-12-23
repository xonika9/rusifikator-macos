import Foundation

enum AppStorageDirectory {
    static func url(fileManager: FileManager = .default) -> URL {
        let applicationSupport = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? fileManager.temporaryDirectory

        return applicationSupport.appendingPathComponent(
            "Rusifikator",
            isDirectory: true
        )
    }
}
