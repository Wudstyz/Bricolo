import Foundation

/// Langue de l'interface : français si le système est en français, anglais sinon.
public enum L {
    public static var isFrench: Bool = (Locale.preferredLanguages.first ?? "en").hasPrefix("fr")
    public static func t(_ fr: String, _ en: String) -> String { isFrench ? fr : en }
}
