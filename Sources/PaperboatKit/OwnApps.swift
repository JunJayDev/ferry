/// Paperboat's own apps among those running on a Mac. Their windows are never
/// another device's to take: Paperboat's picker and settings, the windows of
/// other Macs it shows, its Dock tiles, Paperboat Host, and test copies of
/// them. Taking one would hand a device a window of the very app it is
/// using to reach this Mac.
public enum OwnApps {
    /// Every identifier of a Paperboat build starts with Paperboat's own (see
    /// Support/Release.conf): Paperboat Host's is `<Paperboat's>.host`, the Dock
    /// tiles' `<Paperboat's>.tile.<n>`, test copies `<Paperboat's>.test` and the like.
    public static let family = "com.whyeung.ferry"

    /// Whether `bundleID` is one of Paperboat's apps, for the families given:
    /// Paperboat's identifier and any other a build was made under. The probe
    /// (`<family>.probe`) is not: it is a test app whose windows exist to
    /// be taken.
    public static func contains(_ bundleID: String?, families: [String] = [family]) -> Bool {
        guard let id = bundleID else { return false }
        return families.contains { base in
            let probe = base + ".probe"
            guard id != probe, !id.hasPrefix(probe + ".") else { return false }
            return id == base || id.hasPrefix(base + ".")
        }
    }
}
