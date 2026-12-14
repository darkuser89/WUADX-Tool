import Foundation

private final class ResourceAnchor: NSObject {}

enum AppLanguage: String, CaseIterable, Sendable {
    case system, de, ro, en

    static let preference = "interfaceLanguage"
    static var current: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: preference) ?? "") ?? .system
    }

    static func preferred(_ languages: [String]) -> Self {
        for identifier in languages {
            if let code = Locale(identifier: identifier).language.languageCode?.identifier,
               let choice = Self(rawValue: code), choice != .system { return choice }
        }
        return .en
    }

    var resolved: Self { self == .system ? Self.preferred(Locale.preferredLanguages) : self }

    var name: String {
        switch self {
        case .system: tr("Automatisch")
        case .de: "Deutsch"
        case .ro: "Română"
        case .en: "English"
        }
    }

    // The standalone command line tool does not ship a resource bundle.
    static let resources: [Self: Bundle] = {
        let source = Bundle(for: ResourceAnchor.self)
        var tables = [Self: Bundle]()
        for language in allCases where language != .system {
            if let url = source.url(forResource: language.rawValue, withExtension: "lproj"),
               let bundle = Bundle(url: url) {
                tables[language] = bundle
            }
        }
        return tables
    }()

    func text(_ key: String, values: [String] = []) -> String {
        let format = Self.resources[resolved]?.localizedString(forKey: key, value: key, table: nil) ?? key
        guard !values.isEmpty else { return format }
        // Substitute once. Paths and game titles may themselves contain percent signs.
        let pieces = format.components(separatedBy: "%@")
        guard pieces.count == values.count + 1 else { return format }
        return zip(values, pieces.dropFirst()).reduce(pieces[0]) { $0 + $1.0 + $1.1 }
    }
}

func tr(_ key: String, _ values: Any...) -> String {
    AppLanguage.current.text(key, values: values.map { String(describing: $0) })
}
