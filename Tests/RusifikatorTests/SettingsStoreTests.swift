import Foundation
import ServiceManagement
import XCTest
@testable import Rusifikator

final class SettingsStoreTests: XCTestCase {
    func testEmptyDefaultsUseProductDefaults() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults)

        XCTAssertEqual(store.providerURLString, "https://liteapi.gotacat.dev/")
        XCTAssertEqual(store.model, "proxy/gpt-5.6-terra")
        XCTAssertFalse(store.partialPreviewEnabled)
    }

    func testSettingsPersistAndResetWithoutTextFields() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(defaults: defaults)

        store.providerURLString = "https://example.com/api/"
        store.model = "example/model"
        store.partialPreviewEnabled = true

        let restored = SettingsStore(defaults: defaults)
        XCTAssertEqual(restored.providerURLString, "https://example.com/api/")
        XCTAssertEqual(restored.model, "example/model")
        XCTAssertTrue(restored.partialPreviewEnabled)
        XCTAssertNil(defaults.object(forKey: "sourceText"))
        XCTAssertNil(defaults.object(forKey: "resultText"))

        restored.reset()
        XCTAssertEqual(restored.providerURLString, "https://liteapi.gotacat.dev/")
        XCTAssertEqual(restored.model, "proxy/gpt-5.6-terra")
        XCTAssertFalse(restored.partialPreviewEnabled)
    }

    func testCanonicalHTTPSOriginDropsPathQueryAndDefaultPort() throws {
        let url = try XCTUnwrap(
            URL(string: "https://LITEAPI.GOTACAT.DEV:443/v1/?redirect=https://attacker.example")
        )

        XCTAssertEqual(
            try ProviderOrigin.canonicalString(for: url),
            "https://liteapi.gotacat.dev"
        )
    }

    func testCanonicalOriginRejectsNonHTTPSURL() throws {
        let url = try XCTUnwrap(URL(string: "http://liteapi.gotacat.dev/"))

        XCTAssertThrowsError(try ProviderOrigin.canonicalString(for: url)) { error in
            XCTAssertEqual(error as? ProviderOrigin.Error, .requiresHTTPS)
        }
    }

    func testProviderOriginValidatesPortsAndPreservesDefaultPortEquivalence() throws {
        let implicit = try ProviderOrigin(
            url: XCTUnwrap(URL(string: "https://example.com/v1"))
        )
        let explicit = try ProviderOrigin(
            url: XCTUnwrap(URL(string: "https://EXAMPLE.COM:443/v1/chat/completions"))
        )
        let portOne = try ProviderOrigin(
            url: XCTUnwrap(URL(string: "https://example.com:1/v1"))
        )
        let portMax = try ProviderOrigin(
            url: XCTUnwrap(URL(string: "https://example.com:65535/v1"))
        )

        XCTAssertEqual(implicit.canonicalString, "https://example.com")
        XCTAssertEqual(explicit, implicit)
        XCTAssertEqual(explicit.canonicalString, "https://example.com")
        XCTAssertEqual(portOne.canonicalString, "https://example.com:1")
        XCTAssertEqual(portMax.canonicalString, "https://example.com:65535")

        XCTAssertTrue(
            try implicit.permits(
                XCTUnwrap(URL(string: "https://example.com:443/v1"))
            )
        )
        XCTAssertTrue(
            try explicit.permits(
                XCTUnwrap(URL(string: "https://example.com/v1"))
            )
        )
        XCTAssertTrue(
            try portOne.permits(
                XCTUnwrap(URL(string: "https://example.com:1/chat/completions"))
            )
        )
        XCTAssertFalse(
            try portOne.permits(
                XCTUnwrap(URL(string: "https://example.com/v1"))
            )
        )
        XCTAssertFalse(
            try implicit.permits(
                XCTUnwrap(URL(string: "https://example.com:1/v1"))
            )
        )
        XCTAssertFalse(
            try portMax.permits(
                XCTUnwrap(URL(string: "https://example.com:443/v1"))
            )
        )

        let endpoint = try OpenAICompatibleClient.endpoint(
            for: XCTUnwrap(URL(string: "https://example.com:1/v1"))
        )
        XCTAssertEqual(
            endpoint.absoluteString,
            "https://example.com:1/v1/chat/completions"
        )
        XCTAssertTrue(portOne.permits(endpoint))
    }

    func testProviderOriginRejectsInvalidPorts() throws {
        let invalidURLs = [
            "https://example.com:0/v1",
            "https://example.com:65536/v1",
            "https://example.com:999999999999999999999/v1",
            "https://example.com:/v1",
            "https://example.com:abc/v1",
            "https://example.com:443a/v1"
        ]
        let validOrigin = try ProviderOrigin(
            url: XCTUnwrap(URL(string: "https://example.com/v1"))
        )

        for raw in invalidURLs {
            guard let url = URL(string: raw) else {
                XCTAssertNil(URL(string: raw), "\(raw) must not form a URL")
                continue
            }
            XCTAssertThrowsError(try ProviderOrigin(url: url), raw)
            XCTAssertThrowsError(try ProviderOrigin.canonicalString(for: url), raw)
            XCTAssertThrowsError(
                try OpenAICompatibleClient.endpoint(for: url),
                raw
            ) { error in
                XCTAssertEqual(error as? APIError, .invalidURL, raw)
            }
            XCTAssertFalse(validOrigin.permits(url), raw)
        }
    }

    func testProviderOriginRejectsUserInfoAndInvalidHostCharacters() throws {
        let invalidURLs = [
            "https://@example.com/v1",
            "https://:@example.com/v1",
            "https://user@example.com/v1",
            "https://user:password@example.com/v1",
            "https://example.com%00.evil/v1",
            "https://example.com%0a.evil/v1",
            "https://example.com%20.evil/v1",
            "https://example.com%2f.evil/v1",
            "https://example.com%5c.evil/v1",
            "https://example.com%40evil.com/v1",
            "https://example.com%3a443/v1",
            "https://[not-an-ip]/v1",
            "https://[::::]/v1",
            "https://exa\u{0000}mple.com/v1",
            "https://exa\nmple.com/v1"
        ]
        let validOrigin = try ProviderOrigin(
            url: XCTUnwrap(URL(string: "https://example.com/v1"))
        )

        for raw in invalidURLs {
            guard let url = URL(string: raw) else {
                XCTAssertNil(URL(string: raw), "\(raw) must not form a URL")
                continue
            }
            XCTAssertThrowsError(try ProviderOrigin(url: url), raw)
            XCTAssertThrowsError(
                try OpenAICompatibleClient.endpoint(for: url),
                raw
            ) { error in
                XCTAssertEqual(error as? APIError, .invalidURL, raw)
            }
            XCTAssertFalse(validOrigin.permits(url), raw)
        }
    }

    func testProviderOriginPreservesIPv6EquivalenceAndPortSeparation() throws {
        let implicit = try ProviderOrigin(
            url: XCTUnwrap(URL(string: "https://[2001:DB8::1]/v1"))
        )
        let explicit = try ProviderOrigin(
            url: XCTUnwrap(URL(string: "https://[2001:db8::1]:443/chat/completions"))
        )
        let customPort = try ProviderOrigin(
            url: XCTUnwrap(URL(string: "https://[2001:db8::1]:8443/v1"))
        )

        XCTAssertEqual(implicit.host, "2001:db8::1")
        XCTAssertEqual(implicit.canonicalString, "https://[2001:db8::1]")
        XCTAssertEqual(explicit, implicit)
        XCTAssertEqual(explicit.canonicalString, "https://[2001:db8::1]")
        XCTAssertEqual(customPort.canonicalString, "https://[2001:db8::1]:8443")
        XCTAssertTrue(
            try implicit.permits(
                XCTUnwrap(URL(string: "https://[2001:db8::1]:443/v1"))
            )
        )
        XCTAssertTrue(
            try customPort.permits(
                XCTUnwrap(URL(string: "https://[2001:DB8::1]:8443/v1/chat/completions"))
            )
        )
        XCTAssertFalse(
            try implicit.permits(
                XCTUnwrap(URL(string: "https://[2001:db8::1]:8443/v1"))
            )
        )
        XCTAssertFalse(
            try customPort.permits(
                XCTUnwrap(URL(string: "https://[2001:db8::2]:8443/v1"))
            )
        )

        let endpoint = try OpenAICompatibleClient.endpoint(
            for: XCTUnwrap(URL(string: "https://[2001:db8::1]:8443/v1"))
        )
        XCTAssertEqual(
            endpoint.absoluteString,
            "https://[2001:db8::1]:8443/v1/chat/completions"
        )
        XCTAssertTrue(customPort.permits(endpoint))
    }

    @MainActor
    func testLoginItemControllerExposesStatusesAndActions() throws {
        let service = FakeLoginItemService(status: .requiresApproval)
        let controller = LoginItemController(service: service)

        XCTAssertEqual(controller.status, .requiresApproval)

        try controller.setEnabled(true)
        XCTAssertEqual(service.registerCallCount, 1)

        try controller.setEnabled(false)
        XCTAssertEqual(service.unregisterCallCount, 1)

        controller.openSystemSettings()
        XCTAssertEqual(service.openSettingsCallCount, 1)

        service.status = .enabled
        XCTAssertEqual(controller.status, .enabled)

        try controller.setEnabled(true)
        XCTAssertEqual(service.registerCallCount, 1)

        service.status = .disabled
        try controller.setEnabled(false)
        XCTAssertEqual(service.unregisterCallCount, 1)
    }

    @MainActor
    func testLaunchAgentFallbackRegistersCurrentApplicationPath() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let plistURL = directory.appendingPathComponent("login-item.plist")
        let executableURL = URL(fileURLWithPath: "/Applications/Rusifikator.app/Contents/MacOS/Rusifikator")
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = LaunchAgentLoginItemService(
            plistURL: plistURL,
            executableURL: executableURL,
            bundleIdentifier: "dev.gotacat.Rusifikator"
        )

        XCTAssertEqual(service.status, .disabled)

        try service.register()

        XCTAssertEqual(service.status, .enabled)
        let data = try Data(contentsOf: plistURL)
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any]
        )
        XCTAssertEqual(plist["Label"] as? String, "dev.gotacat.Rusifikator")
        XCTAssertEqual(
            plist["ProgramArguments"] as? [String],
            [executableURL.path]
        )
        XCTAssertEqual(plist["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(plist["LimitLoadToSessionType"] as? String, "Aqua")

        try service.unregister()

        XCTAssertEqual(service.status, .disabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plistURL.path))
    }

    @MainActor
    func testMainLoginItemReconcilesFallbackWhenSystemBecomesAvailable() throws {
        let directory = makeTemporaryDirectory()
        let plistURL = directory.appendingPathComponent("dev.gotacat.Rusifikator.plist")
        let executableURL = URL(fileURLWithPath: "/Applications/Rusifikator.app/Contents/MacOS/Rusifikator")
        defer { try? FileManager.default.removeItem(at: directory) }

        let system = FakeSystemLoginItemService(status: .notFound)
        let fallback = LaunchAgentLoginItemService(
            plistURL: plistURL,
            executableURL: executableURL,
            bundleIdentifier: "dev.gotacat.Rusifikator"
        )
        let controller = LoginItemController(
            service: MainAppLoginItemService(service: system, fallback: fallback)
        )

        XCTAssertEqual(controller.status, .disabled)

        try controller.setEnabled(true)
        XCTAssertEqual(controller.status, .enabled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: plistURL.path))

        system.status = .notRegistered
        XCTAssertEqual(controller.status, .enabled)

        try controller.setEnabled(false)
        XCTAssertEqual(controller.status, .disabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plistURL.path))
        XCTAssertEqual(system.unregisterCallCount, 0)
    }

    @MainActor
    func testMainLoginItemUsesEnabledSystemServiceAndPreservesApproval() throws {
        let directory = makeTemporaryDirectory()
        let plistURL = directory.appendingPathComponent("dev.gotacat.Rusifikator.plist")
        let executableURL = URL(fileURLWithPath: "/Applications/Rusifikator.app/Contents/MacOS/Rusifikator")
        defer { try? FileManager.default.removeItem(at: directory) }

        let system = FakeSystemLoginItemService(status: .notRegistered)
        let fallback = LaunchAgentLoginItemService(
            plistURL: plistURL,
            executableURL: executableURL,
            bundleIdentifier: "dev.gotacat.Rusifikator"
        )
        let controller = LoginItemController(
            service: MainAppLoginItemService(service: system, fallback: fallback)
        )

        XCTAssertEqual(controller.status, .disabled)

        try controller.setEnabled(true)
        XCTAssertEqual(system.registerCallCount, 1)
        XCTAssertEqual(controller.status, .enabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plistURL.path))

        system.status = .requiresApproval
        XCTAssertEqual(controller.status, .requiresApproval)

        try controller.setEnabled(false)
        XCTAssertEqual(system.unregisterCallCount, 1)
        XCTAssertEqual(controller.status, .disabled)
    }

    @MainActor
    func testMainLoginItemWithoutFallbackReportsUnavailableAndRefusesRegistration() throws {
        let system = FakeSystemLoginItemService(status: .notFound)
        let service = MainAppLoginItemService(service: system, fallback: nil)

        XCTAssertEqual(service.status, .unavailable)
        XCTAssertThrowsError(try service.register()) { error in
            guard let loginItemError = error as? LoginItemError,
                  case .applicationMustBeInstalled = loginItemError
            else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertEqual(system.registerCallCount, 0)

        try service.unregister()
        XCTAssertEqual(system.unregisterCallCount, 0)
    }

    @MainActor
    func testLaunchAgentRepairsAndRemovesOwnedPlistWithStaleExecutable() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plistURL = directory.appendingPathComponent("login-item.plist")
        let identifier = "dev.gotacat.Rusifikator"
        let old = LaunchAgentLoginItemService(
            plistURL: plistURL,
            executableURL: URL(fileURLWithPath: "/Applications/Old.app/Contents/MacOS/Rusifikator"),
            bundleIdentifier: identifier
        )
        let current = LaunchAgentLoginItemService(
            plistURL: plistURL,
            executableURL: URL(fileURLWithPath: "/Applications/Rusifikator.app/Contents/MacOS/Rusifikator"),
            bundleIdentifier: identifier
        )

        try old.register()
        XCTAssertEqual(current.status, .disabled)
        try current.register()
        XCTAssertEqual(current.status, .enabled)
        XCTAssertEqual(old.status, .disabled)
        try current.unregister()
        XCTAssertFalse(FileManager.default.fileExists(atPath: plistURL.path))

        try old.register()
        try current.unregister()
        XCTAssertFalse(FileManager.default.fileExists(atPath: plistURL.path))
    }

    @MainActor
    func testMainLoginItemLeavesForeignPlistUntouched() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let plistURL = directory.appendingPathComponent("dev.gotacat.Rusifikator.plist")
        let foreignData = try PropertyListSerialization.data(
            fromPropertyList: [
                "Label": "com.example.Other",
                "ProgramArguments": ["/usr/bin/true"],
                "RunAtLoad": true
            ] as [String: Any],
            format: .xml,
            options: 0
        )
        try foreignData.write(to: plistURL)

        let executableURL = URL(fileURLWithPath: "/Applications/Rusifikator.app/Contents/MacOS/Rusifikator")
        let fallback = LaunchAgentLoginItemService(
            plistURL: plistURL,
            executableURL: executableURL,
            bundleIdentifier: "dev.gotacat.Rusifikator"
        )
        let system = FakeSystemLoginItemService(status: .notRegistered)
        let service = MainAppLoginItemService(service: system, fallback: fallback)

        XCTAssertEqual(fallback.status, .disabled)
        XCTAssertEqual(service.status, .disabled)

        XCTAssertThrowsError(try fallback.register())
        XCTAssertEqual(try Data(contentsOf: plistURL), foreignData)

        try service.unregister()
        XCTAssertEqual(try Data(contentsOf: plistURL), foreignData)

        system.status = .notFound
        try service.unregister()
        XCTAssertEqual(try Data(contentsOf: plistURL), foreignData)
    }

    private func makeTemporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func makeDefaults() -> (UserDefaults, String) {
        let suiteName = "dev.gotacat.Rusifikator.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }
}

@MainActor
private final class FakeLoginItemService: LoginItemServicing {
    var status: LoginItemController.Status
    var registerCallCount = 0
    var unregisterCallCount = 0
    var openSettingsCallCount = 0

    init(status: LoginItemController.Status) {
        self.status = status
    }

    func register() throws {
        registerCallCount += 1
    }

    func unregister() throws {
        unregisterCallCount += 1
    }

    func openSystemSettings() {
        openSettingsCallCount += 1
    }
}

@MainActor
private final class FakeSystemLoginItemService: SystemLoginItemServicing {
    var status: SMAppService.Status
    var registerCallCount = 0
    var unregisterCallCount = 0

    init(status: SMAppService.Status) {
        self.status = status
    }

    func register() throws {
        registerCallCount += 1
        status = .enabled
    }

    func unregister() throws {
        unregisterCallCount += 1
        status = .notRegistered
    }
}
