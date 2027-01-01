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
        let fileDescriptor = open(
            plistURL.path,
            O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
        )
        guard fileDescriptor >= 0 else {
            return errno == ENOENT ? .missing : .foreign
        }
        defer {
            _ = close(fileDescriptor)
        }

        var fileStatus = stat()
        guard fstat(fileDescriptor, &fileStatus) == 0,
              (fileStatus.st_mode & S_IFMT) == S_IFREG,
              fileStatus.st_size >= 0,
              fileStatus.st_size <= Self.maximumPlistBytes
        else {
            return .foreign
        }

        var data = Data()
        data.reserveCapacity(Int(fileStatus.st_size))
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let bytesRead = Darwin.read(fileDescriptor, &buffer, buffer.count)
            if bytesRead < 0 {
                if errno == EINTR {
                    continue
                }
                return .foreign
            }
            if bytesRead == 0 {
                break
            }
            if data.count + bytesRead > Self.maximumPlistBytes {
                return .foreign
            }
            data.append(buffer, count: bytesRead)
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
        try writeAtomicallyWithOwnerOnlyPermissions(data, to: plistURL)
    }

    func unregister() throws {
        guard case .owned = inspectExistingPlist() else {
            return
        }
        guard unlink(plistURL.path) == 0 || errno == ENOENT else {
            throw loginItemPOSIXError(errno)
        }
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private func writeAtomicallyWithOwnerOnlyPermissions(
        _ data: Data,
        to destinationURL: URL
    ) throws {
        let directoryURL = destinationURL.deletingLastPathComponent()
        let temporaryURL = directoryURL.appendingPathComponent(
            ".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp"
        )
        let fileDescriptor = open(
            temporaryURL.path,
            O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
            0o600
        )
        guard fileDescriptor >= 0 else {
            throw loginItemPOSIXError(errno)
        }
        var openDescriptor: Int32? = fileDescriptor
        var didReplace = false
        defer {
            if let openDescriptor {
                _ = close(openDescriptor)
            }
            if !didReplace {
                _ = unlink(temporaryURL.path)
            }
        }

        guard fchmod(fileDescriptor, 0o600) == 0 else {
            throw loginItemPOSIXError(errno)
        }
        try writeAll(data, to: fileDescriptor)
        guard close(fileDescriptor) == 0 else {
            let code = errno
            openDescriptor = nil
            throw loginItemPOSIXError(code)
        }
        openDescriptor = nil
        guard rename(temporaryURL.path, destinationURL.path) == 0 else {
            throw loginItemPOSIXError(errno)
        }
        didReplace = true
    }

    private func writeAll(_ data: Data, to fileDescriptor: Int32) throws {
        try data.withUnsafeBytes { buffer in
            guard let baseAddress = buffer.baseAddress else {
                return
            }
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(
                    fileDescriptor,
                    baseAddress.advanced(by: offset),
                    buffer.count - offset
                )
                if written < 0 {
                    if errno == EINTR {
                        continue
                    }
                    throw loginItemPOSIXError(errno)
                }
                if written == 0 {
                    throw loginItemPOSIXError(EIO)
                }
                offset += written
            }
        }
    }
}

private func loginItemPOSIXError(_ code: Int32) -> NSError {
    NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: nil)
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
