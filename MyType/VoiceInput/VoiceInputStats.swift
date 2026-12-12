// Abstract:
// Language keys and typing speeds, for the statistics' "time saved".

import Foundation

/// Canonical language identity. Folds `zh-CN`, `zh-Hans`, etc. into `zh`.
struct LanguageKey: Hashable {
    let raw: String

    init(locale: String) {
        let primary = locale.split(separator: "-").first.map(String.init) ?? locale
        self.raw = primary.lowercased()
    }

    var displayName: String {
        switch raw {
        case "zh": return "中文"
        case "en": return "英文"
        case "ja": return "日文"
        case "":   return "Unknown"
        default:
            let locale = Locale(identifier: raw)
            return locale.localizedString(forLanguageCode: raw)?.capitalized ?? raw
        }
    }
}

/// The user's typing speed per language (chars per minute), for estimating
/// the time dictation saved. Japanese was counted at the English rate before.
enum TypingSpeed {
    static let languages = ["zh", "en", "ja"]

    static func key(_ language: String) -> String { "typingSpeed.\(language)" }

    static func defaultValue(_ language: String) -> Double {
        switch language {
        case "zh", "ja": 60
        default: 200
        }
    }

    static func charsPerMinute(for language: String) -> Double {
        let stored = UserDefaults.standard.double(forKey: key(language))
        return stored > 0 ? stored : defaultValue(language)
    }
}
