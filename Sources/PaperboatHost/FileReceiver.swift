import AppKit
import PaperboatKit

/// Takes in the files a client drops on a window: writes their bytes as they
/// arrive into a folder of its own next to Downloads, and once every file of
/// a drop is complete, moves them into Downloads under names not yet taken
/// there, marked as downloaded from elsewhere (so that Gatekeeper checks an
/// app among them, as it would one sent by AirDrop).
///
/// All on its own queue: writing to the disk must not hold up input.
final class FileReceiver {
    private let queue = DispatchQueue(label: "paperboat.files", qos: .utility)

    private struct Incoming {
        let drop: FileDrop
        let folder: URL
        var urls: [URL]
        var handles: [FileHandle?]
        var received: [Int]
        var lastBytes: Double
    }
    private var incoming: [UInt32: Incoming] = [:]
    private var sweeper: DispatchSourceTimer?

    /// A drop that sends nothing for this long is given up.
    private static let stallTime = 60.0

    /// Called on the receiver's queue: the drop is in, its files in Downloads.
    var onComplete: ((FileDrop, [URL]) -> Void)?
    /// Called on the receiver's queue: the drop was refused or broke off.
    var onFailed: ((FileDrop) -> Void)?

    var downloads: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    }

    func begin(_ drop: FileDrop) {
        queue.async { self.start(drop) }
    }

    func receive(_ header: FileChunkHeader, _ bytes: Data) {
        queue.async { self.write(header, bytes) }
    }

    /// The client is gone: whatever was coming in is dropped.
    func cancelAll() {
        queue.async {
            for id in Array(self.incoming.keys) { self.discard(id) }
            self.sweeper?.cancel()
            self.sweeper = nil
        }
    }

    // MARK: Queue

    private func start(_ drop: FileDrop) {
        guard incoming[drop.id] == nil else { return }
        guard !drop.files.isEmpty, drop.files.count <= FileDrop.maxFiles, drop.totalSize <= FileDrop.limit,
              drop.files.allSatisfy({ $0.size >= 0 }) else {
            Log.error("files: drop \(drop.id) refused: \(drop.files.count) files, \(drop.totalSize) bytes")
            return onFailed?(drop) ?? ()
        }
        let downloads = self.downloads
        let free = (try? downloads.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? Int64.max
        guard Int64(drop.totalSize) + (1 << 30) < free else {
            Log.error("files: drop \(drop.id) refused: \(drop.totalSize) bytes, \(free) free")
            return onFailed?(drop) ?? ()
        }
        do {
            try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
            // On the same volume as Downloads, so the move at the end is a rename.
            let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                     appropriateFor: downloads, create: true)
            var urls: [URL] = []
            var handles: [FileHandle?] = []
            for file in drop.files {
                let url = Self.unused(FileDrop.safeName(file.name), in: folder, also: urls)
                guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                urls.append(url)
                handles.append(file.size > 0 ? try FileHandle(forWritingTo: url) : nil)
            }
            incoming[drop.id] = Incoming(drop: drop, folder: folder, urls: urls, handles: handles,
                                         received: Array(repeating: 0, count: drop.files.count), lastBytes: uptime())
            Log.info("files: drop \(drop.id): \(drop.files.count) files, \(drop.totalSize) bytes coming")
            startSweeper()
            completeIfDone(drop.id)
        } catch {
            Log.error("files: drop \(drop.id): cannot make room: \(error)")
            onFailed?(drop)
        }
    }

    private func write(_ header: FileChunkHeader, _ bytes: Data) {
        guard var entry = incoming[header.drop] else { return }
        let index = Int(header.file)
        guard index < entry.drop.files.count, Int(header.offset) == entry.received[index],
              entry.received[index] + bytes.count <= entry.drop.files[index].size,
              let handle = entry.handles[index] else {
            Log.error("files: drop \(header.drop): unexpected bytes for file \(index) at \(header.offset)")
            return fail(header.drop)
        }
        do {
            try handle.write(contentsOf: bytes)
        } catch {
            Log.error("files: drop \(header.drop): cannot write: \(error)")
            return fail(header.drop)
        }
        entry.received[index] += bytes.count
        entry.lastBytes = uptime()
        if entry.received[index] == entry.drop.files[index].size {
            try? handle.close()
            entry.handles[index] = nil
        }
        incoming[header.drop] = entry
        completeIfDone(header.drop)
    }

    private func completeIfDone(_ id: UInt32) {
        guard let entry = incoming[id], entry.received == entry.drop.files.map(\.size) else { return }
        incoming[id] = nil
        let downloads = self.downloads
        var placed: [URL] = []
        for url in entry.urls {
            let target = Self.unused(url.lastPathComponent, in: downloads, also: placed)
            do {
                try FileManager.default.moveItem(at: url, to: target)
                Self.markDownloaded(target)
                placed.append(target)
            } catch {
                Log.error("files: drop \(id): cannot move \(url.lastPathComponent) to Downloads: \(error)")
            }
        }
        try? FileManager.default.removeItem(at: entry.folder)
        guard placed.count == entry.urls.count else {
            return onFailed?(entry.drop) ?? ()
        }
        Log.info("files: drop \(id): \(placed.count) files in Downloads")
        onComplete?(entry.drop, placed)
    }

    private func fail(_ id: UInt32) {
        guard let drop = incoming[id]?.drop else { return }
        discard(id)
        onFailed?(drop)
    }

    private func discard(_ id: UInt32) {
        guard let entry = incoming.removeValue(forKey: id) else { return }
        for handle in entry.handles { try? handle?.close() }
        try? FileManager.default.removeItem(at: entry.folder)
    }

    private func startSweeper() {
        guard sweeper == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 10, repeating: 10)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = uptime()
            for (id, entry) in self.incoming where now - entry.lastBytes > Self.stallTime {
                Log.error("files: drop \(id): nothing for \(Int(Self.stallTime)) s; given up")
                self.fail(id)
            }
            if self.incoming.isEmpty {
                self.sweeper?.cancel()
                self.sweeper = nil
            }
        }
        sweeper = timer
        timer.resume()
    }

    /// `name` in `folder`, or with " 2", " 3" and so on before its extension
    /// when that is taken there or among `also`, as Finder names a copy.
    static func unused(_ name: String, in folder: URL, also: [URL] = []) -> URL {
        let taken = Set(also.map { $0.lastPathComponent.lowercased() })
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var number = 1
        while true {
            let candidate = number == 1 ? name : "\(stem) \(number)" + (ext.isEmpty ? "" : ".\(ext)")
            let url = folder.appendingPathComponent(candidate)
            if !taken.contains(candidate.lowercased()), !FileManager.default.fileExists(atPath: url.path) {
                return url
            }
            number += 1
        }
    }

    private static func markDownloaded(_ url: URL) {
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineAgentNameKey as String: "Paperboat",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
        ]
        var url = url
        try? url.setResourceValues(values)
    }
}
