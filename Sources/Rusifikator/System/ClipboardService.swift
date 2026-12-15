import AppKit

@MainActor
protocol ClipboardService {
    @discardableResult
    func copy(_ string: String) -> Bool
}

@MainActor
struct SystemClipboardService: ClipboardService {
    @discardableResult
    func copy(_ string: String) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(string, forType: .string)
    }
}
