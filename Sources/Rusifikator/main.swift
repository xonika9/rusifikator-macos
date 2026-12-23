import Darwin

switch SingleInstanceGate.shared.claimSession() {
case .secondary:
    exit(EXIT_SUCCESS)
case .failed:
    exit(EXIT_FAILURE)
case .primary:
    break
}

RusifikatorApp.main()
