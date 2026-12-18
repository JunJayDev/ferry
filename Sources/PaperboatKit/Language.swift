import Foundation

/// The language of the interface. Paperboat speaks Chinese and English: Chinese
/// to anyone whose preferred languages reach a Chinese one before English
/// (simplified or traditional, which both get the simplified texts),
/// English to everyone else.
///
/// The choice is the one macOS makes for a bundle localized into
/// `localizations`, so the apps' own texts, their Info.plist texts
/// (`InfoPlist.strings`) and Sparkle's windows agree. `-AppleLanguages
/// "(en)"` on the command line picks a language for one run.
public enum Language {
    /// What the app bundles carry (`.lproj` folders, `CFBundleLocalizations`).
    public static let localizations = ["en", "zh-Hans", "zh-Hant"]

    public static let chinese: Bool = isChinese(Locale.preferredLanguages)

    /// "zh" or "en": what a client tells the host in its hello.
    public static var code: String { chinese ? "zh" : "en" }

    /// Whether these preferred languages, most wanted first, get Chinese.
    public static func isChinese(_ preferred: [String]) -> Bool {
        let pick = Bundle.preferredLocalizations(from: localizations, forPreferences: preferred).first ?? "en"
        return pick.hasPrefix("zh")
    }
}

/// One text of the interface, in Chinese and in English: the one for
/// `Language.chinese`. Every text the Mac apps show is written this way,
/// in place of the literal: `Text(L("重新检查", "Check Again"))`,
/// `L("正在连接 \(name)…", "Connecting to \(name)…")`. A text in an
/// Info.plist goes in `Support/Localization/<Client|Host>/<language>.lproj/
/// InfoPlist.strings` instead.
public func L(_ zh: String, _ en: String) -> String {
    Language.chinese ? zh : en
}
