import AppKit
import Darwin
import os

switch SingleInstanceGate.shared.claimSession() {
case .secondary:
    exit(EXIT_SUCCESS)
case .failed:
    let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? InstanceIdentity.fallbackBundleIdentifier,
        category: "lifecycle"
    )
    logger.error("Failed to claim single-instance session lock.")
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.activate()
    let alert = NSAlert()
    alert.alertStyle = .critical
    alert.messageText = "Не удалось запустить Русификатор"
    alert.informativeText = "Нет доступа к папке с данными. Проверь права доступа и свободное место на диске, затем снова открой Русификатор."
    alert.runModal()
    exit(EXIT_FAILURE)
case .primary:
    break
}

RusifikatorApp.main()
