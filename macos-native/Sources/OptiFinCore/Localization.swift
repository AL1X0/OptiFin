import Foundation

/// Langue de l'appli : français si macOS est en français, anglais sinon.
/// La phrase française reste dans le code et sert de clé.
package enum L {
    package nonisolated(unsafe) static var isEnglish = false

    package static var locale: Locale { Locale(identifier: isEnglish ? "en_US" : "fr_FR") }

    package static func useSystemLanguage() {
        if let forced = ProcessInfo.processInfo.environment["OPTIFIN_LANGUAGE"], !forced.isEmpty {
            isEnglish = forced != "fr"
            return
        }
        let code = Locale.current.languageCode ?? "en"
        isEnglish = !code.hasPrefix("fr")
    }

    package static func t(_ french: String) -> String {
        if isEnglish, let text = English.texts[french] { return text }
        return french
    }

    package static func f(_ french: String, _ values: CVarArg...) -> String {
        var text = t(french)
        // Les phrases utilisent {0}, {1}… comme le reste d’OptiFin, pas le format printf.
        for index in values.indices.reversed() {
            text = text.replacingOccurrences(of: "{\(index)}", with: "\(values[index])")
        }
        return text
    }

    package static func count(_ n: Int, _ one: String, _ many: String) -> String {
        f(n > 1 || (n == 0 && isEnglish) ? many : one, n)
    }
}
