import Foundation
import ServiceManagement

@MainActor
protocol LoginItemServicing: AnyObject {
    var status: LoginItemController.Status { get }
    func register() throws
    func unregister() throws
    func openSystemSettings()
}

@MainActor
final class LoginItemController {
    enum Status: Equatable {
        case disabled
        case enabled
        case requiresApproval
        case unavailable
    }

    private let service: any LoginItemServicing

    init(service: any LoginItemServicing = MainAppLoginItemService()) {
        self.service = service
    }

    var status: Status {
        service.status
    }

    var isEnabled: Bool {
        status == .enabled
    }

    var requiresApproval: Bool {
        status == .requiresApproval
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            guard status != .enabled else { return }
            try service.register()
        } else {
            guard status != .disabled else { return }
            try service.unregister()
        }
    }

    func openSystemSettings() {
        service.openSystemSettings()
    }
}

@MainActor
protocol SystemLoginItemServicing: AnyObject {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

@MainActor
private final class SystemLoginItemService: SystemLoginItemServicing {
    private let service = SMAppService.mainApp

    var status: SMAppService.Status {
        service.status
    }

    func register() throws {
        try service.register()
    }

    func unregister() throws {
        try service.unregister()
    }
}

@MainActor
final class MainAppLoginItemService: LoginItemServicing {
    private let service: any SystemLoginItemServicing
    private let fallback: LaunchAgentLoginItemService?

    convenience init(
        bundle: Bundle = .main,
        fileManager: FileManager = .default
    ) {
        let fallback: LaunchAgentLoginItemService?
        if let executableURL = bundle.executableURL,
           bundle.bundleURL.standardizedFileURL.path.hasPrefix("/Applications/") {
            let identifier = bundle.bundleIdentifier ?? "dev.gotacat.Rusifikator"
            let plistURL = fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
                .appendingPathComponent("\(identifier).plist")
            fallback = LaunchAgentLoginItemService(
                plistURL: plistURL,
                executableURL: executableURL,
                bundleIdentifier: identifier,
                fileManager: fileManager
            )
        } else {
            fallback = nil
        }
        self.init(service: SystemLoginItemService(), fallback: fallback)
    }

    init(
        service: any SystemLoginItemServicing,
        fallback: LaunchAgentLoginItemService?
    ) {
        self.service = service
        self.fallback = fallback
    }

    var status: LoginItemController.Status {
        switch service.status {
        case .notRegistered:
            fallback?.status == .enabled ? .enabled : .disabled
        case .enabled:
            .enabled
        case .requiresApproval:
            .requiresApproval
        case .notFound:
            fallback?.status ?? .unavailable
        @unknown default:
            .unavailable
        }
    }

    func register() throws {
        if service.status == .notFound {
            guard let fallback else {
                throw LoginItemError.applicationMustBeInstalled
            }
            try fallback.register()
        } else {
            try service.register()
        }
    }

    func unregister() throws {
        switch service.status {
        case .notFound, .notRegistered:
            try fallback?.unregister()
        case .enabled, .requiresApproval:
            try fallback?.unregister()
            try service.unregister()
        @unknown default:
            try fallback?.unregister()
            try service.unregister()
        }
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

@MainActor
final class LaunchAgentLoginItemService: LoginItemServicing {
    private let plistURL: URL
    private let executableURL: URL
    private let bundleIdentifier: String
    private let fileManager: FileManager

    init(
        plistURL: URL,
        executableURL: URL,
        bundleIdentifier: String,
        fileManager: FileManager = .default
    ) {
        self.plistURL = plistURL
        self.executableURL = executableURL
        self.bundleIdentifier = bundleIdentifier
        self.fileManager = fileManager
    }

    var status: LoginItemController.Status {
        guard let data = try? Data(contentsOf: plistURL),
              isOwnedPlist(data)
        else {
            return .disabled
        }
        return .enabled
    }

    private func isOwnedPlist(_ data: Data) -> Bool {
        guard let plist = try? PropertyListSerialization.propertyList(
            from: data,
            format: nil
        ) as? [String: Any] else {
            return false
        }
        return plist["Label"] as? String == bundleIdentifier
            && plist["ProgramArguments"] as? [String] == [executableURL.path]
            && plist["RunAtLoad"] as? Bool == true
    }

    func register() throws {
        if fileManager.fileExists(atPath: plistURL.path) {
            guard let data = try? Data(contentsOf: plistURL),
                  isOwnedPlist(data)
            else {
                throw LoginItemError.foreignLaunchAgent
            }
        }
        let definition: [String: Any] = [
            "Label": bundleIdentifier,
            "ProgramArguments": [executableURL.path],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua"
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: definition,
            format: .xml,
            options: 0
        )
        try fileManager.createDirectory(
            at: plistURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try data.write(to: plistURL, options: .atomic)
        try fileManager.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: plistURL.path
        )
    }

    func unregister() throws {
        guard let data = try? Data(contentsOf: plistURL),
              isOwnedPlist(data)
        else {
            return
        }
        do {
            try fileManager.removeItem(at: plistURL)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        }
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

private enum LoginItemError: LocalizedError {
    case applicationMustBeInstalled
    case foreignLaunchAgent

    var errorDescription: String? {
        switch self {
        case .applicationMustBeInstalled:
            "Перемести Русификатор в папку «Программы» и открой его оттуда."
        case .foreignLaunchAgent:
            "Файл автозапуска уже занят другим приложением."
        }
    }
}
