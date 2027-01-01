import Darwin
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

    convenience init() {
        let bundle = Bundle.main
        let fallback: LaunchAgentLoginItemService?
        if let executableURL = bundle.executableURL,
           bundle.bundleURL.standardizedFileURL.path.hasPrefix("/Applications/") {
            let identifier = bundle.bundleIdentifier ?? InstanceIdentity.fallbackBundleIdentifier
            let plistURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
                .appendingPathComponent("\(identifier).plist")
            fallback = LaunchAgentLoginItemService(
                plistURL: plistURL,
                executableURL: executableURL,
                bundleIdentifier: identifier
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
            try? fallback?.unregister()
        }
    }

    func unregister() throws {
        let status = service.status
        try fallback?.unregister()
        guard status != .notFound, status != .notRegistered else {
            return
        }
        try service.unregister()
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

@MainActor
final class LaunchAgentLoginItemService: LoginItemServicing {
    private enum ExistingPlistState {
        case missing
        case owned([String: Any])
        case foreign
    }

    private static let maximumPlistBytes = 1_048_576

    private let plistURL: URL
    private let executableURL: URL
    private let bundleIdentifier: String

    init(
        plistURL: URL,
        executableURL: URL,
        bundleIdentifier: String
    ) {
        self.plistURL = plistURL
        self.executableURL = executableURL
        self.bundleIdentifier = bundleIdentifier
    }

    var status: LoginItemController.Status {
        guard case let .owned(plist) = inspectExistingPlist(),
              plist["ProgramArguments"] as? [String] == [executableURL.path],
              plist["RunAtLoad"] as? Bool == true
        else {
            return .disabled
        }
        return .enabled
    }

    private func inspectExistingPlist() -> ExistingPlistState {
        let data: Data
        switch OwnerOnlyFileIO.readRegularFile(
            at: plistURL,
            maximumBytes: Self.maximumPlistBytes
        ) {
        case let .loaded(loadedData):
            data = loadedData
        case .missing:
            return .missing
        case .failed:
            return .foreign
        }

        guard let plist = try? PropertyListSerialization.propertyList(
            from: data,
            format: nil
        ) as? [String: Any],
              plist["Label"] as? String == bundleIdentifier
        else {
            return .foreign
        }
        return .owned(plist)
    }

    func register() throws {
        if case .foreign = inspectExistingPlist() {
            throw LoginItemError.foreignLaunchAgent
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
        try FileManager.default.createDirectory(
            at: plistURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try OwnerOnlyFileIO.writeAtomically(data, to: plistURL)
    }

    func unregister() throws {
        guard case .owned = inspectExistingPlist() else {
            return
        }
        guard unlink(plistURL.path) == 0 || errno == ENOENT else {
            throw OwnerOnlyFileIO.posixError(errno)
        }
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

enum LoginItemError: LocalizedError, Equatable {
    case applicationMustBeInstalled
    case foreignLaunchAgent

    var errorDescription: String? {
        switch self {
        case .applicationMustBeInstalled:
            "Перемести Русификатор в папку «Программы» и открой его оттуда."
        case .foreignLaunchAgent:
            "Файл автозапуска уже принадлежит другому приложению."
        }
    }
}
