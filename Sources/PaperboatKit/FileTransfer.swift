import Foundation

/// Takes in files whose list came as a `FileDrop` and whose bytes come in
/// `.file` frames: the host takes a client's dropped files, the client the
/// files copied on the host. Writes the bytes as they arrive into a folder of
/// its own next to the destination, and once every file is complete, moves
/// them into the destination under names not yet taken there.
///
/// All on its own queue: writing to the disk must not hold up input.
public final class FileIntake {
    private let queue: DispatchQueue
    private let destination: (FileDrop) -> URL
    private let finish: (URL) -> Void

    private struct Incoming {
        let drop: FileDrop
        let destination: URL
        let folder: URL
        var urls: [URL]
        var handles: [FileHandle?]
        var received: [Int]
        var lastBytes: Double
    }
    private var incoming: [UInt32: Incoming] = [:]
    private var sweeper: DispatchSourceTimer?

    /// A transfer that sends nothing for this long is given up.
    public static var stallTime = 60.0

    /// Called on the intake's queue: the files are in, at these places.
    public var onComplete: ((FileDrop, [URL]) -> Void)?
    /// Called on the intake's queue: the files were refused or broke off.
    public var onFailed: ((FileDrop) -> Void)?
    /// Called on the intake's queue, now and then: bytes in so far.
    public var onProgress: ((FileDrop, Int) -> Void)?

    /// `destination`: the folder the files of a transfer end up in.
    /// `finish`: what is done to each file once it is there.
    public init(label: String, destination: @escaping (FileDrop) -> URL, finish: @escaping (URL) -> Void = { _ in }) {
        queue = DispatchQueue(label: label, qos: .utility)
        self.destination = destination
        self.finish = finish
    }

    public func begin(_ drop: FileDrop) {
        queue.async { self.start(drop) }
    }

    public func receive(_ header: FileChunkHeader, _ bytes: Data) {
        queue.async { self.write(header, bytes) }
    }

    /// Whatever was coming in for `id` is thrown away, without `onFailed`.
    public func cancel(_ id: UInt32) {
        queue.async { self.discard(id) }
    }

    /// The other end is gone: whatever was coming in is thrown away.
    public func cancelAll() {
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
            Log.error("files: \(drop.id) refused: \(drop.files.count) files, \(drop.totalSize) bytes")
            return onFailed?(drop) ?? ()
        }
        let destination = self.destination(drop)
        let free = (try? destination.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? Int64.max
        guard Int64(drop.totalSize) + (1 << 30) < free else {
            Log.error("files: \(drop.id) refused: \(drop.totalSize) bytes, \(free) free")
            return onFailed?(drop) ?? ()
        }
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            // On the same volume as the destination, so the move at the end
            // is a rename.
            let folder = (try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                       appropriateFor: destination, create: true))
                ?? FileManager.default.temporaryDirectory.appendingPathComponent("Incoming-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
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
            incoming[drop.id] = Incoming(drop: drop, destination: destination, folder: folder, urls: urls,
                                         handles: handles, received: Array(repeating: 0, count: drop.files.count),
                                         lastBytes: uptime())
            Log.info("files: \(drop.id): \(drop.files.count) files, \(drop.totalSize) bytes coming")
            startSweeper()
            completeIfDone(drop.id)
        } catch {
            Log.error("files: \(drop.id): cannot make room: \(error)")
            onFailed?(drop)
        }
    }

    private func write(_ header: FileChunkHeader, _ bytes: Data) {
        guard var entry = incoming[header.drop] else { return }
        let index = Int(header.file)
        guard index < entry.drop.files.count, Int(header.offset) == entry.received[index],
              entry.received[index] + bytes.count <= entry.drop.files[index].size,
              let handle = entry.handles[index] else {
            Log.error("files: \(header.drop): unexpected bytes for file \(index) at \(header.offset)")
            return fail(header.drop)
        }
        do {
            try handle.write(contentsOf: bytes)
        } catch {
            Log.error("files: \(header.drop): cannot write: \(error)")
            return fail(header.drop)
        }
        entry.received[index] += bytes.count
        let now = uptime()
        if now - entry.lastBytes > 0.1 || entry.received[index] == entry.drop.files[index].size {
            onProgress?(entry.drop, entry.received.reduce(0, +))
        }
        entry.lastBytes = now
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
        var placed: [URL] = []
        for url in entry.urls {
            let target = Self.unused(url.lastPathComponent, in: entry.destination, also: placed)
            do {
                try FileManager.default.moveItem(at: url, to: target)
                finish(target)
                placed.append(target)
            } catch {
                Log.error("files: \(id): cannot move \(url.lastPathComponent) to \(entry.destination.lastPathComponent): \(error)")
            }
        }
        try? FileManager.default.removeItem(at: entry.folder)
        guard placed.count == entry.urls.count else {
            return onFailed?(entry.drop) ?? ()
        }
        Log.info("files: \(id): \(placed.count) files in \(entry.destination.lastPathComponent)")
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
                Log.error("files: \(id): nothing for \(Int(Self.stallTime)) s; given up")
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
    public static func unused(_ name: String, in folder: URL, also: [URL] = []) -> URL {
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
}

/// Sends the bytes of files whose list went out as a `FileDrop`, in `.file`
/// frames, each piece only once what was sent before has left, so that
/// touches, keys and pictures are never stuck behind a large file.
public enum FileSender {
    private static let queue = DispatchQueue(label: "paperboat.files.out", qos: .utility)

    /// `urls` in the order of `drop.files`, each sent at the size the list
    /// says, even if the file has changed since. `progress` (0 to 1) and
    /// `sent` are called on `callbacks`; `sent` is false when a file could
    /// not be read or the connection ended.
    public static func send(_ urls: [URL], as drop: FileDrop, over connection: PaperboatConnection,
                            callbacks: DispatchQueue = .main,
                            progress: @escaping (Double) -> Void = { _ in },
                            sent: @escaping (Bool) -> Void = { _ in }) {
        let total = max(drop.totalSize, 1)
        queue.async {
            // Two pieces at most on their way: what is sent next waits for
            // the one before the last to leave.
            // (Made empty and filled: one made with a count may not go away
            // below that count, as it would if the link ended mid-file.)
            let window = DispatchSemaphore(value: 0)
            window.signal()
            window.signal()
            var done = 0
            var lastReport = 0.0
            func finish(_ ok: Bool) { callbacks.async { sent(ok) } }
            // An empty file needs no bytes: the other end has it from the list.
            for (index, url) in urls.enumerated() where index < drop.files.count && drop.files[index].size > 0 {
                guard let handle = try? FileHandle(forReadingFrom: url) else { return finish(false) }
                defer { try? handle.close() }
                let size = drop.files[index].size
                var offset = 0
                while offset < size {
                    while window.wait(timeout: .now() + 0.5) == .timedOut {
                        if connection.isClosed { return finish(false) }
                    }
                    if connection.isClosed { return finish(false) }
                    guard let bytes = try? handle.read(upToCount: min(FileChunkHeader.chunk, size - offset)),
                          !bytes.isEmpty else { return finish(false) }
                    let header = FileChunkHeader(drop: drop.id, file: UInt16(index), offset: UInt64(offset))
                    connection.send(.file, header.encoded(with: bytes)) { window.signal() }
                    offset += bytes.count
                    done += bytes.count
                    let now = uptime()
                    if now - lastReport > 0.1 {
                        lastReport = now
                        let share = Double(done) / Double(total)
                        callbacks.async { progress(share) }
                    }
                }
            }
            callbacks.async { progress(1) }
            finish(true)
        }
    }

    /// The files' names and sizes as they are now; nil when one cannot be
    /// read or is not a file.
    public static func list(_ urls: [URL]) -> [FileDrop.File]? {
        var files: [FileDrop.File] = []
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true, let size = values.fileSize else { return nil }
            files.append(FileDrop.File(name: FileDrop.safeName(url.lastPathComponent), size: size))
        }
        return files
    }
}
