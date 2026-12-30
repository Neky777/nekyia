import Foundation
import Network

struct MobileRequest: Sendable {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data
}

struct MobileResponse: Sendable {
    let status: Int
    let headers: [String: String]
    let body: Data
}

@MainActor
final class MobileHTTP {
    private var server: MobileListener?

    init() {}

    func start(_ handle: @escaping @MainActor @Sendable (MobileRequest) -> MobileResponse) async throws -> UInt16 {
        guard server == nil else { throw POSIXError(.EALREADY) }
        let current = try MobileListener()
        server = current
        do {
            let port = try await withTaskCancellationHandler {
                try await current.start { [weak self, weak current] request in
                    // Queued requests must not cross a disable or restart.
                    guard let current, self?.server === current else { return nil }
                    return handle(request)
                }
            } onCancel: { current.stop() }
            try Task.checkCancellation()
            guard server === current else { throw CancellationError() }
            return port
        } catch {
            if server === current { stop() }
            throw error
        }
    }

    func stop() {
        server?.stop()
        server = nil
    }

    deinit { server?.stop() }
}

// The serial network queue owns all mutable listener and client state.
private final class MobileListener: @unchecked Sendable {
    typealias Handler = @MainActor @Sendable (MobileRequest) -> MobileResponse?
    private let queue = DispatchQueue(label: "art.nekyia.mobile.http")
    private let listener: NWListener
    private var pending: CheckedContinuation<UInt16, Error>?
    private var clients: [ObjectIdentifier: Client] = [:]
    private var stopped = false

    init() throws {
        let tcp = NWParameters.tcp
        tcp.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        tcp.requiredInterfaceType = .loopback
        tcp.acceptLocalOnly = true
        listener = try NWListener(using: tcp)
    }

    func start(_ handle: @escaping Handler) async throws -> UInt16 {
        try await withCheckedThrowingContinuation { result in
            queue.async { [self] in
                guard !self.stopped else { return result.resume(throwing: CancellationError()) }
                self.pending = result
                self.listener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        guard let port = self.listener.port, port.rawValue > 0 else {
                            return self.close(POSIXError(.EADDRNOTAVAIL))
                        }
                        self.pending?.resume(returning: port.rawValue)
                        self.pending = nil
                    case .failed(let error), .waiting(let error): self.close(error)
                    case .cancelled: self.close(CancellationError())
                    default: break
                    }
                }
                self.listener.newConnectionHandler = { [weak self] connection in
                    guard let self, !self.stopped, self.clients.count < 16 else { return connection.cancel() }
                    let client = Client(connection, queue: self.queue)
                    self.clients[ObjectIdentifier(connection)] = client
                    client.timer.setEventHandler { [weak self, weak client] in
                        if let client { self?.finish(client) }
                    }
                    client.timer.schedule(deadline: client.deadline)
                    client.timer.activate()
                    connection.start(queue: self.queue)
                    self.read(client, handle)
                }
                self.listener.start(queue: self.queue)
                self.queue.asyncAfter(deadline: .now() + 5) { [weak self] in
                    if self?.pending != nil { self?.close(URLError(.timedOut)) }
                }
            }
        }
    }

    func stop() { queue.async { self.close(CancellationError()) } }

    private func close(_ error: Error) {
        guard !stopped else { return }
        stopped = true
        pending?.resume(throwing: error)
        pending = nil
        listener.cancel()
        for client in clients.values { finish(client) }
    }

    private func finish(_ client: Client, sent: Bool = false) {
        clients.removeValue(forKey: ObjectIdentifier(client.connection))
        client.timer.cancel()
        if sent { client.connection.cancel() } else { client.connection.forceCancel() }
    }

    // Retain the body only for the lifetime of its client, even when the
    // main actor is too busy to handle the request before the deadline.
    private final class Delivery: Sendable {
        let request: MobileRequest
        init(_ request: MobileRequest) { self.request = request }
    }

    private final class Client: @unchecked Sendable {
        let connection: NWConnection
        let timer: DispatchSourceTimer
        let deadline = DispatchTime.now() + 5
        var parser = MobileParser()
        var delivery: Delivery?

        init(_ connection: NWConnection, queue: DispatchQueue) {
            self.connection = connection
            timer = DispatchSource.makeTimerSource(queue: queue)
        }
    }

    private func read(_ client: Client, _ handle: @escaping Handler) {
        client.connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) {
            [weak self, weak client] bytes, _, ended, error in
            guard let self, let client else { return }
            guard error == nil, let bytes, !bytes.isEmpty else { return self.finish(client) }
            do throws(MobileParser.Failure) {
                guard let request = try client.parser.append(bytes) else {
                    if ended { self.finish(client) } else { self.read(client, handle) }
                    return
                }
                let delivery = Delivery(request)
                client.delivery = delivery
                client.parser = MobileParser()
                Task { @MainActor [weak self, weak client, weak delivery] in
                    guard let self, let client, let delivery, DispatchTime.now() < client.deadline,
                          let reply = handle(delivery.request) else { return }
                    let head = delivery.request.method == "HEAD"
                    self.queue.async { [weak client] in
                        if let client { self.write(reply, client, head: head) }
                    }
                }
            } catch {
                self.write(.empty(error.status), client)
            }
        }
    }

    private func write(_ reply: MobileResponse, _ client: Client, head: Bool = false) {
        guard clients[ObjectIdentifier(client.connection)] != nil else { return }
        client.delivery = nil
        client.timer.schedule(deadline: .now() + 5)
        let bytes = reply.encoded(head: head) ?? MobileResponse.empty(500).encoded(head: false)
        client.connection.send(content: bytes, completion: .contentProcessed { [weak self, weak client] error in
            if let client { self?.finish(client, sent: error == nil) }
        })
    }
}

private let headerLimit = 16 * 1024
private let tokenBytes = Set("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz!#$%&'*+-.^_`|~".utf8)

private func token(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.allSatisfy(tokenBytes.contains)
}

private func fieldValue(_ value: String) -> Bool {
    value.utf8.allSatisfy { (32...126).contains($0) }
}

// Keep the request target verbatim. Decode only to validate escapes and reject
// controls, ambiguous authority forms and traversal before policy sees it.
private struct MobileParser {
    struct Failure: Error {
        let status: Int
        init(_ status: Int = 400) { self.status = status }
    }

    private static let separator = Data("\r\n\r\n".utf8)
    private static let targetBytes = Set("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-._~!$&'()*+,;=:@/?%".utf8)
    private var buffer = Data()
    private var request: MobileRequest?
    private var length = 0

    mutating func append(_ bytes: Data) throws(Failure) -> MobileRequest? {
        let start = max(0, buffer.count - 3)
        buffer.append(bytes)
        if request == nil {
            guard let end = buffer.range(of: Self.separator, in: start..<buffer.count) else {
                guard buffer.count < headerLimit else { throw Failure(431) }
                return nil
            }
            guard end.upperBound <= headerLimit else { throw Failure(431) }
            request = try parseHead(String(decoding: buffer[..<end.lowerBound], as: UTF8.self))
            buffer = Data(buffer[end.upperBound...])
        }
        guard buffer.count <= length else { throw Failure() }
        guard let request, buffer.count == length else { return nil }
        return MobileRequest(method: request.method, path: request.path, headers: request.headers, body: buffer)
    }

    private mutating func parseHead(_ text: String) throws(Failure) -> MobileRequest {
        let lines = text.components(separatedBy: "\r\n")
        guard lines.count <= 65 else { throw Failure(431) }
        let parts = lines[0].components(separatedBy: " ")
        guard parts.count == 3, token(parts[0]), Self.validTarget(parts[1]),
              parts[2] == "HTTP/1.1" || parts[2] == "HTTP/1.0" else { throw Failure() }

        var headers = [String: String]()
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { throw Failure() }
            let key = String(line[..<colon])
            let value = String(line[line.index(after: colon)...])
            guard token(key), fieldValue(value), headers[key.lowercased()] == nil else { throw Failure() }
            headers[key.lowercased()] = value.trimmingCharacters(in: .whitespaces)
        }
        guard let host = headers["host"], Self.validHost(host),
              headers["transfer-encoding"] == nil, headers["upgrade"] == nil else { throw Failure() }
        guard headers["expect"] == nil else { throw Failure(417) }
        if let raw = headers["content-length"] {
            guard !raw.isEmpty, raw.utf8.allSatisfy({ (48...57).contains($0) }) else { throw Failure() }
            guard let count = Int(raw), count <= 1024 * 1024 else { throw Failure(413) }
            length = count
        } else if ["POST", "PUT", "PATCH"].contains(parts[0]) {
            throw Failure(411)
        }
        return MobileRequest(method: parts[0], path: parts[1], headers: headers, body: Data())
    }

    private static func validTarget(_ target: String) -> Bool {
        guard target.hasPrefix("/"), target.utf8.allSatisfy(targetBytes.contains),
              let decoded = target.removingPercentEncoding,
              decoded.utf8.allSatisfy({ $0 >= 32 && $0 != 127 && $0 != 92 }),
              !decoded.hasPrefix("//") else { return false }
        let path = target.prefix { $0 != "?" }
        guard let plain = String(path).removingPercentEncoding else { return false }
        return !plain.split(separator: "/").contains { $0 == "." || $0 == ".." }
    }

    private static func validHost(_ host: String) -> Bool {
        let suffix: Substring
        if host.hasPrefix("[") {
            guard let end = host.firstIndex(of: "]"), IPv6Address(String(host.dropFirst()[..<end])) != nil else {
                return false
            }
            suffix = host[host.index(after: end)...]
        } else {
            let name = host.prefix { $0 != ":" }
            guard !name.isEmpty, name.count <= 253 else { return false }
            let labels = name.last == "." ? name.dropLast() : name
            for label in labels.split(separator: ".", omittingEmptySubsequences: false) {
                guard (1...63).contains(label.count), label.first != "-", label.last != "-",
                      label.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return false }
            }
            suffix = host.dropFirst(name.count)
        }
        if suffix.isEmpty { return true }
        let port = suffix.dropFirst()
        return suffix.first == ":" && port.allSatisfy(\.isNumber) && (UInt16(port) ?? 0) > 0
    }
}

private extension MobileResponse {
    static func empty(_ status: Int) -> MobileResponse {
        MobileResponse(status: status, headers: [:], body: Data())
    }

    func encoded(head: Bool) -> Data? {
        guard (200...599).contains(status), body.count <= 8 * 1024 * 1024, headers.count <= 64 else { return nil }
        let reason = [200: "OK", 201: "Created", 204: "No Content", 304: "Not Modified",
                      400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
                      405: "Method Not Allowed", 409: "Conflict", 411: "Length Required",
                      413: "Content Too Large", 417: "Expectation Failed", 429: "Too Many Requests",
                      431: "Request Header Fields Too Large", 500: "Internal Server Error", 503: "Service Unavailable"]
        var text = "HTTP/1.1 \(status) \(reason[status] ?? "")\r\nConnection: close\r\n"
        var seen = Set<String>()
        for (key, value) in headers {
            guard key.utf8.count + value.utf8.count <= headerLimit, token(key), fieldValue(value),
                  seen.insert(key.lowercased()).inserted else { return nil }
            if ["connection", "content-length", "transfer-encoding", "trailer", "upgrade", "keep-alive"].contains(key.lowercased()) {
                continue
            }
            text += "\(key): \(value)\r\n"
            guard text.utf8.count <= headerLimit else { return nil }
        }
        if status != 204 && status != 304 {
            text += "Content-Length: \(status == 205 ? 0 : body.count)\r\n"
        }
        text += "\r\n"
        guard text.utf8.count <= headerLimit else { return nil }
        var bytes = Data(text.utf8)
        if !head && ![204, 205, 304].contains(status) { bytes.append(body) }
        return bytes
    }
}
