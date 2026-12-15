import Foundation

/// File + stderr logging. The host runs as a background app with no terminal,
/// so the file under ~/Library/Logs/Ferry is the only place its output lands.
public enum Log {
    private static let queue = DispatchQueue(label: "ferry.log")
    private static var handle: FileHandle?
    private static let start = Date()
    public static var echo = true

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    /// `~/Library/Logs/Ferry` on a Mac; the same place inside the app's own
    /// folder on an iPhone or iPad.
    public static var directory: URL {
        FerryPaths.library.appendingPathComponent("Logs/Ferry")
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

public enum FerryPaths {
    /// The user's Library folder; on iOS the app's own.
    static var library: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
    }

    public static var support: URL {
        let url = library.appendingPathComponent("Application Support/Ferry")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    #if FERRY_DEV_SECRET
    /// The development secret both Macs hold, written by Scripts/deploy.sh.
    /// See `FerrySecurity.developmentKey`.
    static var secret: URL { support.appendingPathComponent("secret") }
    #endif
}

/// Monotonic seconds since boot, the clock every Ferry timestamp uses.
@inline(__always)
public func uptime() -> Double {
    Double(DispatchTime.now().uptimeNanoseconds) / 1e9
}
