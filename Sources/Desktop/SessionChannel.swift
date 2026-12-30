import Darwin
import Foundation
import LabTerm
import os

// v1 events are H + pid, D + byte count + PTY bytes, E + exit status.
// Framing runs on a private read queue. Writes are ordered independently.
final class SessionChannel: @unchecked Sendable {
    private let stream: FileHandle
    private let writer = DispatchQueue(label: "art.nekyia.input", qos: .userInteractive)
    private let source: DispatchSourceRead
    private let thumbnail = OSAllocatedUnfairLock(initialState: false)
    var watching: Bool {
        get { thumbnail.withLock { $0 } }
        set { thumbnail.withLock { $0 = newValue } }
    }
    // Confined to the source's serial queue.
    private var storage = [UInt8](repeating: 0, count: 65536)
    private var pending = Data()
    private var sawHello = false
#if ICHOR
    // Assigned once before activating the read source.
    var display: IchorMailbox?
#endif

    init(_ stream: FileHandle) {
        self.stream = stream
        source = DispatchSource.makeReadSource(fileDescriptor: stream.fileDescriptor,
            queue: DispatchQueue(label: "art.nekyia.output", qos: .userInteractive))
    }

    func start(feed: TerminalFeedSender, redraw: @escaping @Sendable () -> Void,
               pid: @escaping @MainActor (Int32) -> Void, ended: @escaping @MainActor (Int32?) -> Void) {
        source.setEventHandler { [weak self] in
            guard let self, !self.source.isCancelled else { return }
            do {
                if let code = try self.read(feed: feed, redraw: redraw, pid: pid) {
                    self.source.cancel()
                    DispatchQueue.main.async { ended(code) }
                }
            } catch {
                self.source.cancel()
                DispatchQueue.main.async { ended(nil) }
            }
        }
        source.activate()
    }

    private func read(feed: TerminalFeedSender, redraw: () -> Void, pid: @escaping @MainActor (Int32) -> Void) throws -> Int32? {
        // One read per readiness event. FileHandle may wait to fill an
        // entire request on a socket and delay even a single keystroke.
        let n = storage.withUnsafeMutableBytes { Darwin.recv(stream.fileDescriptor, $0.baseAddress, $0.count, MSG_DONTWAIT) }
        if n < 0 && (errno == EAGAIN || errno == EINTR) { return nil }
        guard n > 0 else { throw SessionSocket.Issue.protocolError }
#if ICHOR
        // The common case is a single complete data frame. The mailbox
        // copies synchronously, so it can borrow the receive buffer directly.
        if sawHello, pending.isEmpty, n >= 5, storage[0] == 0x44, let display {
            let length = storage.withUnsafeBytes {
                Int(UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: 1, as: UInt32.self)))
            }
            if length == n - 5 {
                display.submit(storage[5..<n])
                if watching { redraw() }
                return nil
            }
        }
#endif
        pending.append(contentsOf: storage.prefix(n))
        while pending.count >= 5 {
            let tag = pending[pending.startIndex]
            let value = pending.dropFirst().prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            switch tag {
            case 0x48 where !sawHello && value > 1 && value <= Int32.max:
                sawHello = true
                DispatchQueue.main.async { pid(Int32(value)) }
            case 0x44 where sawHello && value <= (8 << 20):
                let end = Int(value) + 5
                guard pending.count >= end else { return nil }
                // Borrow the packet slice until submit has copied it into the
                // bounded mailbox. Only SwiftTerm needs a standalone array.
                let bytes = pending.dropFirst(5).prefix(Int(value))
#if ICHOR
                if let display { display.submit(bytes) }
                else { feed.feed(byteArray: Array(bytes)[...]) }
#else
                feed.feed(byteArray: Array(bytes)[...])
#endif
                if watching { redraw() }
                pending.removeFirst(end)
                continue
            case 0x45 where sawHello:
                return Int32(bitPattern: value)
            default: throw SessionSocket.Issue.protocolError
            }
            pending.removeFirst(5)
        }
        return nil
    }
    // A reader may already have seen EOF while its ended callback is still
    // waiting on the main queue. Do not read from or change the attachment.
    var mobileReady: Bool {
        guard !source.isCancelled else { return false }
        var fd = pollfd(fd: stream.fileDescriptor, events: Int16(POLLIN | POLLOUT), revents: 0)
        return poll(&fd, 1, 0) == 1 && fd.revents == POLLOUT && !source.isCancelled
    }

    private func write(_ packet: Data) {
        writer.async { [stream] in
            do { try stream.write(contentsOf: packet) }
            catch { Darwin.shutdown(stream.fileDescriptor, SHUT_RDWR) }
        }
    }
    func send(_ bytes: ArraySlice<UInt8>) {
        var rest = bytes
        while !rest.isEmpty {
            let n = min(rest.count, 32768)
            var packet = Data([0x49, UInt8(n >> 8), UInt8(truncatingIfNeeded: n)])
            packet.append(contentsOf: rest.prefix(n))
            write(packet)
            rest = rest.dropFirst(n)
        }
    }
    func resize(_ size: TerminalSize) { write(Data([0x52] + size.bytes)) }
    func detach() {
        source.cancel()
        writer.async { [stream] in Darwin.shutdown(stream.fileDescriptor, SHUT_RDWR) }
    }
    deinit { source.cancel() }
}
