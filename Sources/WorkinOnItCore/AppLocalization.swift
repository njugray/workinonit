import Foundation

public enum AppLanguage: String, Sendable, Equatable {
    case chinese = "zh-Hans"
    case english = "en"

    public static func resolve(preferredLanguages: [String] = Locale.preferredLanguages) -> AppLanguage {
        for raw in preferredLanguages {
            let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalized == "zh" || normalized.hasPrefix("zh-") || normalized.hasPrefix("zh_") {
                return .chinese
            }
            if normalized == "en" || normalized.hasPrefix("en-") || normalized.hasPrefix("en_") {
                return .english
            }
        }
        return .english
    }

    public static var current: AppLanguage {
        resolve()
    }
}

public enum AppLocalization {
    public static func text(zh: String, en: String, language: AppLanguage = .current) -> String {
        switch language {
        case .chinese:
            return zh
        case .english:
            return en
        }
    }
}
