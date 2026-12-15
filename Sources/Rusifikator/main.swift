import Darwin

// A second copy must give up before anything user-visible or long-lived exists:
// no status item, no popover, no observers, no network clients.
switch SingleInstanceGate.shared.claimSession() {
case .secondary:
    exit(EXIT_SUCCESS)
case .failed:
    exit(EXIT_FAILURE)
case .primary:
    break
}

RusifikatorApp.main()
