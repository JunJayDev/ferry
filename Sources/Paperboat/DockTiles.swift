import AppKit
import PaperboatKit

/// One remote app: the Mac it runs on (`MacLink.id`) and its process
/// there. Two Macs may each have a process of the same number.
struct TileKey: Hashable {
    var mac: Int
    var pid: Int32
}

/// A remote app that has a window here, as the Dock should show it.
struct RemoteApp: Equatable {
    /// The Mac it runs on (`MacLink.id`), and that Mac's name.
    var mac: Int
    var macName: String
    var pid: Int32
    var name: String
    /// Its ordinary windows here, front to back; those in the Dock last.
    var windows: [Window]

    var key: TileKey { TileKey(mac: mac, pid: pid) }

    struct Window: Equatable {
        var id: UInt32
        var title: String
    }
}

/// Gives every remote app that has a window here its own icon in this Mac's
/// Dock, with the app's name and the icon it has on the other Mac.
///
/// The Dock shows one icon per process, so each icon is a small process of
/// its own (`PaperboatDockTile`, carried in Paperboat's bundle). To have the app's
/// name under it, and in ⌘-Tab, it runs from an app bundle made for it on
/// the spot, under `~/Library/Caches/Paperboat/DockTiles`. The windows stay
/// Paperboat's: a tile only passes on what is done to it.
final class DockTiles {
    /// A click on a tile, or ⌘-Tab to it.
    var onActivate: ((TileKey) -> Void)?
    /// A window chosen in a tile's Dock menu: the app's, and the window's number.
    var onWindow: ((TileKey, UInt32) -> Void)?
    /// "Send back" or Quit in a tile's Dock menu.
    var onSendBack: ((TileKey) -> Void)?
    /// A tile wants its app's icon in a size fit for the Dock.
    var onNeedIcon: ((TileKey) -> Void)?

    /// Whether remote apps get icons of their own. On until turned off.
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "dockTiles") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "dockTiles") }
    }

    /// The side, in pixels, of the icon asked of the host: what the Dock
    /// shows at its largest on a Retina screen.
    static let iconSide = 256

    private var tiles: [TileKey: Tile] = [:]
    private var apps: [RemoteApp] = []

    private static var helper: URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/PaperboatDockTile")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// This Paperboat's tiles: one folder per running Paperboat, so that a second
    /// one (a test) does not take the first one's away.
    private static var folder: URL {
        root.appendingPathComponent("\(ProcessInfo.processInfo.processIdentifier)")
    }

    private static var root: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Paperboat/DockTiles")
    }

    init() {
        // What a Paperboat that crashed left behind.
        let manager = FileManager.default
        for name in (try? manager.contentsOfDirectory(atPath: Self.root.path)) ?? [] {
            guard let pid = Int32(name), kill(pid, 0) != 0 else { continue }
            try? manager.removeItem(at: Self.root.appendingPathComponent(name))
        }
    }

    /// The apps of every Mac that have windows here now. `icons`: what is
    /// known of their icons so far (the small ones of the window list).
    func show(_ apps: [RemoteApp], icons: [TileKey: NSImage]) {
        let wanted = Self.enabled ? apps : []
        guard wanted != self.apps else { return }
        self.apps = wanted
        for (key, tile) in tiles where !wanted.contains(where: { $0.key == key }) {
            tile.close()
            tiles[key] = nil
        }
        for app in wanted {
            if let tile = tiles[app.key] {
                tile.update(app)
            } else if let tile = Tile(app: app, name: Self.name(of: app, among: wanted), icon: icons[app.key], owner: self) {
                tiles[app.key] = tile
                onNeedIcon?(app.key)
            }
        }
    }

    /// The tile's name: the app's, and the Mac's too when an app of that
    /// name from another Mac is here as well, so the two can be told apart.
    private static func name(of app: RemoteApp, among apps: [RemoteApp]) -> String {
        let name = app.name.isEmpty ? "App" : app.name
        guard apps.contains(where: { $0.mac != app.mac && $0.name == app.name }), !app.macName.isEmpty else { return name }
        return L("\(name)（\(app.macName)）", "\(name) (\(app.macName))")
    }

    /// The host sent an app's icon.
    func setIcon(_ png: Data, for key: TileKey) {
        tiles[key]?.setIcon(png)
    }

    func removeAll() {
        show([], icons: [:])
    }

    /// Paperboat is quitting: the tiles go, and what they were made of.
    func shutDown() {
        for tile in tiles.values { tile.close(cleanUp: false) }
        tiles = [:]
        apps = []
        try? FileManager.default.removeItem(at: Self.folder)
    }

    /// For tests: the tiles as they are.
    var summary: [[String: Any]] {
        tiles.values.sorted { ($0.app.mac, $0.app.pid) < ($1.app.mac, $1.app.pid) }.map {
            ["mac": $0.app.mac, "macName": $0.app.macName, "pid": $0.app.pid, "name": $0.app.name,
             "tileName": $0.name, "running": $0.isRunning, "process": $0.processID,
             "bundle": $0.bundle.path, "iconPixels": $0.iconPixels, "windows": $0.app.windows.map(\.title)]
        }
    }

    /// For tests: what a click on an app's tile does.
    func click(_ key: TileKey) { onActivate?(key) }

    /// One tile: its bundle on disk and its process.
    private final class Tile {
        private(set) var app: RemoteApp
        /// What the Dock calls it.
        let name: String
        let bundle: URL
        private let process = Process()
        private let input = Pipe()
        private weak var owner: DockTiles?
        private(set) var iconPixels = 0

        var isRunning: Bool { process.isRunning }
        var processID: Int32 { process.processIdentifier }

        init?(app: RemoteApp, name: String, icon: NSImage?, owner: DockTiles) {
            guard let helper = DockTiles.helper else {
                Log.error("dock: PaperboatDockTile is missing from Paperboat's bundle; no Dock icon for \(app.name)")
                return nil
            }
            self.app = app
            self.name = name
            self.owner = owner
            // A folder of its own per Mac and app: two apps of one name, on
            // one Mac or on two, are two tiles here.
            let file = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            bundle = DockTiles.folder.appendingPathComponent("\(app.mac)-\(app.pid)/\(file).app")
            let executable = bundle.appendingPathComponent("Contents/MacOS/PaperboatDockTile")
            let manager = FileManager.default
            do {
                try? manager.removeItem(at: bundle.deletingLastPathComponent())
                try manager.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.createDirectory(at: bundle.appendingPathComponent("Contents/Resources"),
                                            withIntermediateDirectories: true)
                try manager.copyItem(at: helper, to: executable)
                let info: [String: Any] = [
                    "CFBundleIdentifier": "\(Bundle.main.bundleIdentifier ?? "com.whyeung.ferry").tile.\(app.mac).\(app.pid)",
                    "CFBundleName": name,
                    "CFBundleDisplayName": name,
                    "CFBundleExecutable": "PaperboatDockTile",
                    "CFBundlePackageType": "APPL",
                    "CFBundleIconFile": "icon",
                    "NSHighResolutionCapable": true,
                    // The Dock's own items in the tile's menu speak Paperboat's language.
                    "CFBundleDevelopmentRegion": "en",
                    "CFBundleLocalizations": Language.localizations,
                    "LSMinimumSystemVersion": "15.0",
                    // What the tile opens when something other than Paperboat starts it.
                    "PaperboatApp": Bundle.main.bundlePath,
                ]
                try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                    .write(to: bundle.appendingPathComponent("Contents/Info.plist"))
            } catch {
                Log.error("dock: could not make the tile for \(app.name): \(error)")
                return nil
            }
            if let png = icon.flatMap(Self.png) { writeIcon(png) }

            process.executableURL = executable
            process.arguments = ["--paperboat", "\(ProcessInfo.processInfo.processIdentifier)",
                                 "-AppleLanguages", Language.chinese ? "(zh-Hans)" : "(en)"]
            process.standardInput = input
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            var pending = Data()
            output.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty else {
                    handle.readabilityHandler = nil
                    return
                }
                pending.append(data)
                while let end = pending.firstIndex(of: 0x0A) {
                    let line = pending.subdata(in: pending.startIndex..<end)
                    pending.removeSubrange(pending.startIndex...end)
                    guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                    DispatchQueue.main.async { self?.receive(message) }
                }
            }
            do {
                try process.run()
            } catch {
                Log.error("dock: could not start the tile for \(app.name): \(error)")
                return nil
            }
            Log.info("dock: tile for \(app.name) (\(app.pid) on \(app.macName)), process \(process.processIdentifier)")
            sendIcon()
            sendWindows()
        }

        func update(_ app: RemoteApp) {
            guard app != self.app else { return }
            self.app = app
            sendWindows()
        }

        func setIcon(_ png: Data) {
            writeIcon(png)
            sendIcon()
        }

        /// `cleanUp`: remove its bundle once it has gone. A tile's bundle
        /// left behind would be an icon among the Dock's recent apps that
        /// leads nowhere.
        func close(cleanUp: Bool = true) {
            send(["quit": true])
            // Should the tile miss the word: its input ends, and it quits.
            try? input.fileHandleForWriting.close()
            Log.info("dock: tile for \(app.name) (\(app.pid)) closed")
            guard cleanUp else { return }
            let folder = bundle.deletingLastPathComponent()
            let process = self.process
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                if process.isRunning { process.terminate() }
                try? FileManager.default.removeItem(at: folder)
            }
        }

        private func receive(_ message: [String: Any]) {
            switch message["event"] as? String {
            case "activate": owner?.onActivate?(app.key)
            case "window": if let id = message["id"] as? Int { owner?.onWindow?(app.key, UInt32(id)) }
            case "sendBack": owner?.onSendBack?(app.key)
            default: break
            }
        }

        private func send(_ message: [String: Any]) {
            guard process.isRunning, var data = try? JSONSerialization.data(withJSONObject: message) else { return }
            data.append(0x0A)
            try? input.fileHandleForWriting.write(contentsOf: data)
        }

        private func sendWindows() {
            send(["windows": app.windows.map { ["id": Int($0.id), "title": $0.title] }])
        }

        private var iconFile: URL { bundle.appendingPathComponent("Contents/Resources/icon.png") }

        private func sendIcon() {
            guard FileManager.default.fileExists(atPath: iconFile.path) else { return }
            send(["icon": iconFile.path])
        }

        /// The icon as the running tile loads it, and as the bundle's own
        /// icon, which the Dock shows before the tile has drawn anything.
        private func writeIcon(_ png: Data) {
            guard let rep = NSBitmapImageRep(data: png) else { return }
            iconPixels = rep.pixelsWide
            try? png.write(to: iconFile)
            try? Self.icns(png, pixels: rep.pixelsWide)?
                .write(to: bundle.appendingPathComponent("Contents/Resources/icon.icns"))
        }

        private static func png(_ image: NSImage) -> Data? {
            image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?.representation(using: .png, properties: [:])
        }

        /// An icon file holding one PNG. The format: "icns", the file's
        /// length, then for each picture its type, its length with these
        /// eight bytes, and the PNG.
        private static func icns(_ png: Data, pixels: Int) -> Data? {
            let types = [16: "icp4", 32: "icp5", 64: "icp6", 128: "ic07", 256: "ic08", 512: "ic09", 1024: "ic10"]
            guard let type = types[pixels] else { return nil }
            func number(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }
            var file = Data("icns".utf8)
            file.append(number(16 + png.count))
            file.append(Data(type.utf8))
            file.append(number(8 + png.count))
            file.append(png)
            return file
        }
    }
}
