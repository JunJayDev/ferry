import Foundation

/// Paperboat's pages on GitHub (it has no website of its own), in the language of
/// the interface: the newest release to download, and the README's FAQ.
public enum PaperboatLinks {
    public static let download = URL(string: "https://github.com/JunJayDev/paperboat/releases/latest")!
    public static var support: URL {
        URL(string: L("https://github.com/JunJayDev/paperboat/blob/main/README.zh-CN.md#%E5%B8%B8%E8%A7%81%E9%97%AE%E9%A2%98",
                      "https://github.com/JunJayDev/paperboat#faq"))!
    }
}
