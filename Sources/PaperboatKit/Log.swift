import Foundation

/// File + stderr logging. The host runs as a background app with no terminal,
/// so the file under ~/Library/Logs/Paperboat is the only place its output lands.
public enum Log {
    private static let queue = DispatchQueue(label: "paperboat.log")
    private static var handle: FileHandle?
    private static let start = Date()
    public static var echo = true

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    /// `~/Library/Logs/Paperboat` on a Mac; the same place inside the app's own
    /// folder on an iPhone or iPad.
    public static var directory: URL {
        PaperboatPaths.library.appendingPathComponent("Logs/Paperboat")
    }

    public static func configure(name: String) {
        let dir = directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(name).log")
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if size > 8_000_000 || !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        queue.sync {
            handle = try? FileHandle(forWritingTo: url)
            _ = try? handle?.seekToEnd()
        }
        info("---- \(name) started, pid \(ProcessInfo.processInfo.processIdentifier) ----")
    }

    public static func info(_ message: @autoclosure () -> String) {
        write(message())
    }

    public static func error(_ message: @autoclosure () -> String) {
        write("ERROR " + message())
    }

    private static func write(_ text: String) {
        let now = Date()
        queue.async {
            let line = "\(stamp.string(from: now)) \(text)\n"
            if let data = line.data(using: .utf8) {
                try? handle?.write(contentsOf: data)
                if echo { FileHandle.standardError.write(data) }
            }
        }
    }

    /// Blocks until everything logged so far is on disk. Call before exiting.
    public static func flush() {
        queue.sync { try? handle?.synchronize() }
    }
}

public enum PaperboatPaths {
    /// The user's Library folder; on iOS the app's own.
    static var library: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
    }

    public static var support: URL {
        let url = library.appendingPathComponent("Application Support/Paperboat")
        if movesFormerSupport { moveFormerSupport(to: url) }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Only the apps themselves take over Ferry's folder: Paperboat, Paperboat
    /// Host and the iPhone and iPad app, under their release identifiers. The
    /// mock host, the probe, tests and test copies run beside a real
    /// installation on the same Mac and must leave its data alone.
    static let movesFormerSupport: Bool = {
        let apps: Set<String> = ["com.whyeung.ferry", "com.whyeung.ferry.host", "com.whyeung.ferry.mobile"]
        return Bundle.main.bundleIdentifier.map(apps.contains) ?? false
    }()

    /// Paperboat was called Ferry until 0.5.0 and kept its identity and
    /// pairings in `Application Support/Ferry`. What is there and not yet in
    /// the new folder moves over, so the Macs and devices paired before stay
    /// paired; the old folder goes once it is empty. Item by item, because
    /// Scripts/deploy.sh may have made the new folder for its secret first,
    /// and a Ferry Host still running from before the update may write into
    /// the old one for a while.
    static func moveFormerSupport(to url: URL, fileManager: FileManager = .default) {
        let former = url.deletingLastPathComponent().appendingPathComponent("Ferry")
        guard fileManager.fileExists(atPath: former.path),
              (try? fileManager.createDirectory(at: url, withIntermediateDirectories: true)) != nil,
              let items = try? fileManager.contentsOfDirectory(atPath: former.path) else { return }
        for item in items where !fileManager.fileExists(atPath: url.appendingPathComponent(item).path) {
            try? fileManager.moveItem(at: former.appendingPathComponent(item), to: url.appendingPathComponent(item))
        }
        if (try? fileManager.contentsOfDirectory(atPath: former.path))?.isEmpty == true {
            try? fileManager.removeItem(at: former)
        }
    }

    #if PAPERBOAT_DEV_SECRET
    /// The development secret both Macs hold, written by Scripts/deploy.sh.
    /// See `PaperboatSecurity.developmentKey`. Only read, so it makes no
    /// folder: the mock host reads it beside a real installation, in the
    /// user's own home.
    static var secret: URL { library.appendingPathComponent("Application Support/Paperboat/secret") }
    #endif
}

/// Monotonic seconds since boot, the clock every Paperboat timestamp uses.
@inline(__always)
public func uptime() -> Double {
    Double(DispatchTime.now().uptimeNanoseconds) / 1e9
}
