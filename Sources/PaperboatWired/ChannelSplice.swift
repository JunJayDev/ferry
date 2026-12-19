import Darwin
import Foundation

/// Copies bytes both ways between two stream channels until either ends,
/// then closes both. In each direction the next read waits until what was
/// read is written, so a side that stops reading holds the other back
/// instead of piling bytes up here. Everything on `queue`.
final class ChannelSplice {
    private static let chunk = 1 << 16
    private let a: DispatchIO
    private let b: DispatchIO
    private let queue: DispatchQueue
    private var onEnd: ((ChannelSplice) -> Void)?
    private var ended = false

    init(_ a: DispatchIO, _ b: DispatchIO, queue: DispatchQueue, onEnd: @escaping (ChannelSplice) -> Void) {
        self.a = a
        self.b = b
        self.queue = queue
        self.onEnd = onEnd
        a.setLimit(lowWater: 1)
        b.setLimit(lowWater: 1)
        queue.async {
            self.pump(from: a, to: b)
            self.pump(from: b, to: a)
        }
    }

    /// Any queue.
    func end() {
        queue.async { self.finish() }
    }

    /// One read of up to `chunk` bytes, written as they come; the next read
    /// once all of it is written. A read that ends short is the end of the
    /// stream.
    private func pump(from: DispatchIO, to: DispatchIO) {
        guard !ended else { return }
        var count = 0
        var writing = 0
        var readOver = false
        var more = false
        func settle() {
            guard readOver, writing == 0, !ended else { return }
            if more { pump(from: from, to: to) } else { finish() }
        }
        from.read(offset: 0, length: Self.chunk, queue: queue) { [self] done, data, error in
            if let data, !data.isEmpty, !ended {
                count += data.count
                writing += 1
                to.write(offset: 0, data: data, queue: queue) { [self] written, _, error in
                    guard written else { return }
                    writing -= 1
                    if error != 0 { return finish() }
                    settle()
                }
            }
            guard done else { return }
            readOver = true
            more = error == 0 && count >= Self.chunk
            settle()
        }
    }

    private func finish() {
        guard !ended else { return }
        ended = true
        a.close(flags: .stop)
        b.close(flags: .stop)
        let onEnd = self.onEnd
        self.onEnd = nil
        onEnd?(self)
    }
}

enum LoopbackSocket {
    /// A TCP connection to `port` at an IPv4 address of this Mac, as a
    /// stream channel; nil when nothing listens there. Answers on the main
    /// queue.
    static func connect(_ address: String, port: UInt16, completion: @escaping (DispatchIO?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let channel = open(address, port: port)
            DispatchQueue.main.async { completion(channel) }
        }
    }

    private static func open(_ address: String, port: UInt16) -> DispatchIO? {
        var target = sockaddr_in()
        target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = port.bigEndian
        guard inet_pton(AF_INET, address, &target.sin_addr) == 1 else { return nil }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        // Touches and keys are small; they go at once.
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &target) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else {
            close(fd)
            return nil
        }
        return DispatchIO(type: .stream, fileDescriptor: fd, queue: .global(), cleanupHandler: { _ in close(fd) })
    }
}
