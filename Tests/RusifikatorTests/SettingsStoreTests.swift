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
            "https://example.com:/v1"
        ]
        let validOrigin = try ProviderOrigin(
            url: XCTUnwrap(URL(string: "https://example.com/v1"))
        )

        for raw in invalidURLs {
            let url = try XCTUnwrap(URL(string: raw))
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
            "https://[2001:db8::1::2]/v1",
            "https://[fe80::1%25en0]/v1",
            "https://[fe80::1%en0]/v1",
            "https://[::1%25lo0]/v1",
            "https://[2001:db8::1%00foo]/v1"
        ]
        let validOrigin = try ProviderOrigin(
            url: XCTUnwrap(URL(string: "https://example.com/v1"))
        )

        for raw in invalidURLs {
            let url = try XCTUnwrap(URL(string: raw))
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

    func testProviderOriginCanonicalizesEquivalentIPv6Spellings() throws {
        let equivalentURLs = try [
            "https://[2001:0db8::1]/v1",
            "https://[2001:db8:0:0:0:0:0:1]/v1",
            "https://[2001:DB8::1]:443/v1",
            "https://[2001:DB8:0000:0000:0000:0000:0000:0001]:443/chat/completions"
        ].map { try XCTUnwrap(URL(string: $0)) }
        let origins = try equivalentURLs.map(ProviderOrigin.init(url:))

        for origin in origins {
            XCTAssertEqual(origin.host, "2001:db8::1")
            XCTAssertEqual(origin.canonicalString, "https://[2001:db8::1]")
            XCTAssertEqual(origin, origins[0])
            for url in equivalentURLs {
                XCTAssertTrue(origin.permits(url), url.absoluteString)
            }
        }

        let loopbackExpanded = try ProviderOrigin(
            url: XCTUnwrap(URL(string: "https://[0:0:0:0:0:0:0:1]/v1"))
        )
        let loopbackShort = try ProviderOrigin(
            url: XCTUnwrap(URL(string: "https://[::1]:443/v1"))
        )
        XCTAssertEqual(loopbackExpanded, loopbackShort)
        XCTAssertEqual(loopbackExpanded.canonicalString, "https://[::1]")

        let unspecified = try ProviderOrigin(
            url: XCTUnwrap(URL(string: "https://[0:0:0:0:0:0:0:0]/v1"))
        )
        XCTAssertEqual(unspecified.canonicalString, "https://[::]")

        XCTAssertEqual(
            try ProviderOrigin.canonicalString(
                for: XCTUnwrap(URL(string: "https://[2001:db8:0:1:1:1:1:1]/v1"))
            ),
            "https://[2001:db8:0:1:1:1:1:1]"
        )
        XCTAssertEqual(
            try ProviderOrigin.canonicalString(
                for: XCTUnwrap(URL(string: "https://[2001:db8:0:0:1:0:0:1]/v1"))
            ),
            "https://[2001:db8::1:0:0:1]"
        )
        XCTAssertEqual(
            try ProviderOrigin.canonicalString(
                for: XCTUnwrap(URL(string: "https://[2001:db8:0:0:1:0:0:0]/v1"))
            ),
            "https://[2001:db8:0:0:1::]"
        )

        let mappedDotted = try ProviderOrigin(
            url: XCTUnwrap(URL(string: "https://[::ffff:192.0.2.1]/v1"))
        )
        let mappedHex = try ProviderOrigin(
            url: XCTUnwrap(URL(string: "https://[::FFFF:c000:0201]/v1"))
        )
        let mappedExpanded = try ProviderOrigin(
            url: XCTUnwrap(URL(string: "https://[0:0:0:0:0:ffff:192.0.2.1]:443/v1"))
        )
        XCTAssertEqual(mappedDotted.canonicalString, "https://[::ffff:192.0.2.1]")
        XCTAssertEqual(mappedHex, mappedDotted)
        XCTAssertEqual(mappedExpanded, mappedDotted)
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

    @MainActor
    func testLaunchAgentRegisterWritesOwnerOnlyPermissionsAndLeavesNoTemporaryFiles() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plistURL = directory.appendingPathComponent("dev.gotacat.Rusifikator.plist")
        let executableURL = URL(fileURLWithPath: "/Applications/Rusifikator.app/Contents/MacOS/Rusifikator")
        let service = LaunchAgentLoginItemService(
            plistURL: plistURL,
            executableURL: executableURL,
            bundleIdentifier: "dev.gotacat.Rusifikator"
        )

        try service.register()

        XCTAssertEqual(posixPermissions(at: plistURL), 0o600)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path),
            [plistURL.lastPathComponent]
        )

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: plistURL.path
        )
        XCTAssertEqual(posixPermissions(at: plistURL), 0o644)

        try service.register()

        XCTAssertEqual(posixPermissions(at: plistURL), 0o600)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path),
            [plistURL.lastPathComponent]
        )
    }

    @MainActor
    func testLaunchAgentRejectsLiveSymlinkWithMatchingLabelWithoutTouchingSymlinkOrTarget() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let executableURL = URL(fileURLWithPath: "/Applications/Rusifikator.app/Contents/MacOS/Rusifikator")
        let targetURL = directory.appendingPathComponent("target.plist")
        let plistURL = directory.appendingPathComponent("dev.gotacat.Rusifikator.plist")
        let targetData = try PropertyListSerialization.data(
            fromPropertyList: [
                "Label": "dev.gotacat.Rusifikator",
                "ProgramArguments": [executableURL.path],
                "RunAtLoad": true
            ] as [String: Any],
            format: .xml,
            options: 0
        )
        try targetData.write(to: targetURL)
        try FileManager.default.createSymbolicLink(at: plistURL, withDestinationURL: targetURL)

        let service = LaunchAgentLoginItemService(
            plistURL: plistURL,
            executableURL: executableURL,
            bundleIdentifier: "dev.gotacat.Rusifikator"
        )

        XCTAssertEqual(service.status, .disabled)
        XCTAssertThrowsError(try service.register()) { error in
            XCTAssertEqual(error as? LoginItemError, .foreignLaunchAgent)
        }
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: plistURL.path),
            targetURL.path
        )
        XCTAssertEqual(try Data(contentsOf: targetURL), targetData)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(),
            [plistURL.lastPathComponent, targetURL.lastPathComponent].sorted()
        )

        try service.unregister()
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: plistURL.path),
            targetURL.path
        )
        XCTAssertEqual(try Data(contentsOf: targetURL), targetData)
    }

    @MainActor
    func testLaunchAgentRejectsDanglingSymlinkWithoutReplacingIt() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let missingTargetURL = directory.appendingPathComponent("missing.plist")
        let plistURL = directory.appendingPathComponent("dev.gotacat.Rusifikator.plist")
        try FileManager.default.createSymbolicLink(at: plistURL, withDestinationURL: missingTargetURL)

        let service = LaunchAgentLoginItemService(
            plistURL: plistURL,
            executableURL: URL(fileURLWithPath: "/Applications/Rusifikator.app/Contents/MacOS/Rusifikator"),
            bundleIdentifier: "dev.gotacat.Rusifikator"
        )

        XCTAssertEqual(service.status, .disabled)
        XCTAssertThrowsError(try service.register()) { error in
            XCTAssertEqual(error as? LoginItemError, .foreignLaunchAgent)
        }
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: plistURL.path),
            missingTargetURL.path
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingTargetURL.path))
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path),
            [plistURL.lastPathComponent]
        )

        try service.unregister()
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: plistURL.path),
            missingTargetURL.path
        )
    }

    @MainActor
    func testLaunchAgentRejectsNonRegularFileAtPlistPath() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plistURL = directory.appendingPathComponent("dev.gotacat.Rusifikator.plist")
        try FileManager.default.createDirectory(at: plistURL, withIntermediateDirectories: true)

        let service = LaunchAgentLoginItemService(
            plistURL: plistURL,
            executableURL: URL(fileURLWithPath: "/Applications/Rusifikator.app/Contents/MacOS/Rusifikator"),
            bundleIdentifier: "dev.gotacat.Rusifikator"
        )

        XCTAssertEqual(service.status, .disabled)
        XCTAssertThrowsError(try service.register()) { error in
            XCTAssertEqual(error as? LoginItemError, .foreignLaunchAgent)
        }
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: plistURL.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)

        try service.unregister()
        XCTAssertTrue(FileManager.default.fileExists(atPath: plistURL.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
    }

    @MainActor
    func testMainLoginItemRegisterCleansUpStaleOwnedFallbackAndPreservesForeignOrFailed() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let identifier = "dev.gotacat.Rusifikator"
        let stalePlistURL = directory.appendingPathComponent("stale.plist")
        let oldFallback = LaunchAgentLoginItemService(
            plistURL: stalePlistURL,
            executableURL: URL(fileURLWithPath: "/Applications/Old.app/Contents/MacOS/Rusifikator"),
            bundleIdentifier: identifier
        )
        let currentFallback = LaunchAgentLoginItemService(
            plistURL: stalePlistURL,
            executableURL: URL(fileURLWithPath: "/Applications/Rusifikator.app/Contents/MacOS/Rusifikator"),
            bundleIdentifier: identifier
        )

        try oldFallback.register()
        XCTAssertEqual(currentFallback.status, .disabled)

        let failingSystem = FakeSystemLoginItemService(status: .notRegistered)
        failingSystem.registerError = NSError(domain: "Test", code: 1)
        let failingController = LoginItemController(
            service: MainAppLoginItemService(service: failingSystem, fallback: currentFallback)
        )
        XCTAssertThrowsError(try failingController.setEnabled(true))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stalePlistURL.path))

        let system = FakeSystemLoginItemService(status: .notRegistered)
        let controller = LoginItemController(
            service: MainAppLoginItemService(service: system, fallback: currentFallback)
        )
        XCTAssertEqual(controller.status, .disabled)

        try controller.setEnabled(true)

        XCTAssertEqual(system.registerCallCount, 1)
        XCTAssertEqual(controller.status, .enabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stalePlistURL.path))

        let foreignPlistURL = directory.appendingPathComponent("foreign.plist")
        let foreignData = try PropertyListSerialization.data(
            fromPropertyList: [
                "Label": "com.example.Other",
                "ProgramArguments": ["/usr/bin/true"],
                "RunAtLoad": true
            ] as [String: Any],
            format: .xml,
            options: 0
        )
        try foreignData.write(to: foreignPlistURL)

        let foreignFallback = LaunchAgentLoginItemService(
            plistURL: foreignPlistURL,
            executableURL: URL(fileURLWithPath: "/Applications/Rusifikator.app/Contents/MacOS/Rusifikator"),
            bundleIdentifier: identifier
        )
        let foreignSystem = FakeSystemLoginItemService(status: .notRegistered)
        let foreignController = LoginItemController(
            service: MainAppLoginItemService(service: foreignSystem, fallback: foreignFallback)
        )

        try foreignController.setEnabled(true)

        XCTAssertEqual(foreignSystem.registerCallCount, 1)
        XCTAssertEqual(foreignController.status, .enabled)
        XCTAssertEqual(try Data(contentsOf: foreignPlistURL), foreignData)

        let targetURL = directory.appendingPathComponent("symlink-target.plist")
        let matchingData = try PropertyListSerialization.data(
            fromPropertyList: [
                "Label": identifier,
                "ProgramArguments": ["/Applications/Old.app/Contents/MacOS/Rusifikator"],
                "RunAtLoad": true
            ] as [String: Any],
            format: .xml,
            options: 0
        )
        try matchingData.write(to: targetURL)
        let symlinkPlistURL = directory.appendingPathComponent("symlink.plist")
        try FileManager.default.createSymbolicLink(at: symlinkPlistURL, withDestinationURL: targetURL)

        let symlinkFallback = LaunchAgentLoginItemService(
            plistURL: symlinkPlistURL,
            executableURL: URL(fileURLWithPath: "/Applications/Rusifikator.app/Contents/MacOS/Rusifikator"),
            bundleIdentifier: identifier
        )
        let symlinkSystem = FakeSystemLoginItemService(status: .notRegistered)
        let symlinkController = LoginItemController(
            service: MainAppLoginItemService(service: symlinkSystem, fallback: symlinkFallback)
        )

        try symlinkController.setEnabled(true)

        XCTAssertEqual(symlinkSystem.registerCallCount, 1)
        XCTAssertEqual(symlinkController.status, .enabled)
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: symlinkPlistURL.path),
            targetURL.path
        )
        XCTAssertEqual(try Data(contentsOf: targetURL), matchingData)
    }

    private func posixPermissions(at url: URL) -> Int? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        return (attributes[.posixPermissions] as? NSNumber)?.intValue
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
    var registerError: (any Error)?

    init(status: SMAppService.Status) {
        self.status = status
    }

    func register() throws {
        registerCallCount += 1
        if let registerError {
            throw registerError
        }
        status = .enabled
    }

    func unregister() throws {
        unregisterCallCount += 1
        status = .notRegistered
    }
}
