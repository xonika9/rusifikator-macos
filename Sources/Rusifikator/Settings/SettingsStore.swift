import Foundation

final class SettingsStore {
    static let defaultProviderURLString = "https://liteapi.gotacat.dev/"
    static let defaultModel = "proxy/gpt-5.6-terra"

    private enum Key {
        static let providerURL = "dev.gotacat.Rusifikator.providerURL"
        static let partialPreview = "dev.gotacat.Rusifikator.partialPreview"
        static let model = "dev.gotacat.Rusifikator.model"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var providerURLString: String {
        get {
            defaults.string(forKey: Key.providerURL)
                ?? Self.defaultProviderURLString
        }
        set {
            defaults.set(newValue, forKey: Key.providerURL)
        }
    }

    var model: String {
        get {
            defaults.string(forKey: Key.model)
                ?? Self.defaultModel
        }
        set {
            defaults.set(newValue, forKey: Key.model)
        }
    }

    var partialPreviewEnabled: Bool {
        get { defaults.bool(forKey: Key.partialPreview) }
        set { defaults.set(newValue, forKey: Key.partialPreview) }
    }

    func reset() {
        defaults.removeObject(forKey: Key.partialPreview)
        defaults.removeObject(forKey: Key.providerURL)
        defaults.removeObject(forKey: Key.model)
    }
}
