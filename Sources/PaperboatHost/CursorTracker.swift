import AppKit
import CryptoKit
import PaperboatKit
import PaperboatPrivate

/// Watches the host's pointer image. The client draws its own pointer and
/// only needs to know which shape it should have (arrow, I-beam, resize…).
final class CursorTracker {
    private var timer: Timer?
    private var seed = Int32.min
    private var currentID: UInt32?
    private var known: [Data: UInt32] = [:]
    private var nextID: UInt32 = 1
    private var ticks = 0

    /// Main queue.
    var onNewShape: ((CursorShape) -> Void)?
    var onKnownShape: ((UInt32) -> Void)?
    /// Main queue. Whether the client is to hear of the pointer now; while
    /// it is not (another device moved the pointer last), nothing is
    /// checked, and the shape is told afresh once it is again.
    var watches: (() -> Bool)?

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            self?.tick()
        }
        timer?.tolerance = 0.002
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Forgets what the client has been told, so the next check resends.
    func reset() {
        known.removeAll()
        currentID = nil
        seed = Int32.min
    }

    private func tick() {
        guard watches?() ?? true else {
            seed = Int32.min
            currentID = nil
            return
        }
        ticks += 1
        let now = PaperboatCursorSeed()
        if now == -1 {
            // No change counter on this system: compare images, less often.
            guard ticks % 3 == 0 else { return }
        } else {
            guard now != seed else { return }
            seed = now
        }
        guard let cursor = NSCursor.currentSystem else { return }
        let image = cursor.image
        guard let rep = image.representations
            .compactMap({ $0 as? NSBitmapImageRep })
            .max(by: { $0.pixelsWide < $1.pixelsWide }) ?? Self.rasterize(image),
            let png = rep.representation(using: .png, properties: [:]) else { return }
        let hot = cursor.hotSpot
        var keyBytes = Data(SHA256.hash(data: png))
        withUnsafeBytes(of: hot.x) { keyBytes.append(contentsOf: $0) }
        withUnsafeBytes(of: hot.y) { keyBytes.append(contentsOf: $0) }

        if let id = known[keyBytes] {
            if id != currentID {
                currentID = id
                onKnownShape?(id)
            }
            return
        }
        let id = nextID
        nextID += 1
        known[keyBytes] = id
        currentID = id
        onNewShape?(CursorShape(id: id, png: png, width: image.size.width, height: image.size.height,
                                hotX: hot.x, hotY: hot.y))
    }

    private static func rasterize(_ image: NSImage) -> NSBitmapImageRep? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cg)
    }
}
