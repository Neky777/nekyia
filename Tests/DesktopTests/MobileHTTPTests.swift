import Darwin
import Foundation
import Testing
@testable import Desktop

// A raw local fixture preserves malformed bytes and verifies EOF after a reply.
private func mobileExchange(_ port: UInt16, _ chunks: [String]) async throws -> String {
    try await Task.detached {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.ENOTSOCK) }
        defer { close(fd) }
        var one: Int32 = 1
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        let size = socklen_t(MemoryLayout.size(ofValue: timeout))
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, size) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, size) == 0 else { throw POSIXError(.EINVAL) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = port.bigEndian
        let connected = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { throw POSIXError(.ECONNREFUSED) }
        for (index, chunk) in chunks.enumerated() {
            if index > 0 { usleep(10_000) }
            try Data(chunk.utf8).withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let n = send(fd, bytes.baseAddress! + offset, bytes.count - offset, 0)
                    guard n > 0 else { throw POSIXError(.EIO) }
                    offset += n
                }
            }
        }
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while response.count < 32_768 {
            let n = recv(fd, &buffer, buffer.count, 0)
            guard n >= 0 else { throw POSIXError(.EIO) }
            if n == 0 { return String(decoding: response, as: UTF8.self) }
            response.append(contentsOf: buffer.prefix(n))
        }
        throw POSIXError(.EMSGSIZE)
    }.value
}

@MainActor @Test func mobileHTTPReadsOneRequestAndRestarts() async throws {
    let server = MobileHTTP()
    defer { server.stop() }
    var calls = 0
    let port = try await server.start { request in
        calls += 1
        #expect(request.method == "POST")
        #expect(request.path == "/send?q=one%20two&v=1")
        #expect(request.headers["host"] == "fixture.test:443")
        #expect(request.headers["x-fixture"] == "Mixed Case")
        #expect(request.body == Data("a🍏".utf8))
        return MobileResponse(status: 201, headers: ["X-Result": "yes", "connection": "keep-alive",
            "Content-Length": "99", "Transfer-Encoding": "chunked"], body: request.body)
    }
    #expect(port > 0)
    let response = try await mobileExchange(port, [
        "POST /send?q=one%20two&v=1 HTTP/1.1\r\nHoST: fixture.test:443\r\nx-Fixture: Mixed Case  \r\nContent-Length: 5\r\n\r",
        "\na", "🍏"
    ])
    #expect(response == "HTTP/1.1 201 Created\r\nConnection: close\r\nX-Result: yes\r\nContent-Length: 5\r\n\r\na🍏")
    #expect(calls == 1)
    server.stop()
    server.stop()
    let next = try await server.start { _ in MobileResponse(status: 200, headers: [:], body: Data("abc".utf8)) }
    let head = try await mobileExchange(next, ["HEAD / HTTP/1.0\r\nHost: localhost\r\n\r\n"])
    #expect(head == "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 3\r\n\r\n")
}

@MainActor @Test func mobileHTTPRejectsInvalidRequestsBeforePolicy() async throws {
    let server = MobileHTTP()
    defer { server.stop() }
    let port = try await server.start { _ in
        Issue.record("Unexpected dispatch of invalid request")
        return MobileResponse(status: 200, headers: [:], body: Data())
    }
    let start = "GET / HTTP/1.1\r\nHost: localhost\r\n"
    var invalid = [
        "GET / HTTP/1.1\r\n\r\n", "GET / HTTP/1.0\r\nHost:  \r\n\r\n",
        "GET / HTTP/2.0\r\nHost: localhost\r\n\r\n", "GET / HTTP/1.1\r\nHost: a,b\r\n\r\n",
        "GET / HTTP/1.1\nHost: localhost\r\n\r\n", start + "hOsT: localhost\r\n\r\n",
        start + "X: 1\r\nx: 2\r\n\r\n", start + "X: a\u{7f}b\r\n\r\n",
        start + "Bad Name: 1\r\n\r\n", start + " folded\r\n\r\n",
        start + "Content-Length: 0\r\nTransfer-Encoding: chunked\r\n\r\n",
        start + "Content-Length: 0\r\ncontent-LENGTH: 0\r\n\r\n",
        start + "Content-Length: +1\r\n\r\nx", start + "Content-Length: 2, 2\r\n\r\n",
        start + "Content-Length: 1\r\n\r\nxy"
    ]
    for target in ["//other", "http://other/", "/#x", "/bad%a", "/%0d", "/a/../b", "/%2e%2e/b", "/a\\b"] {
        invalid.append("GET \(target) HTTP/1.1\r\nHost: localhost\r\n\r\n")
    }
    for input in invalid {
        let response = try await mobileExchange(port, [input])
        #expect(response.hasPrefix("HTTP/1.1 400 "), "\(input)")
    }
    for (input, status) in [
        ("POST / HTTP/1.1\r\nHost: localhost\r\n\r\n", 411),
        (start + "Content-Length: 1048577\r\n\r\n", 413),
        (start + "Content-Length: 99999999999999999999999999\r\n\r\n", 413),
        (start + "X: " + String(repeating: "a", count: 16_384 - start.utf8.count - 3), 431)
    ] {
        let response = try await mobileExchange(port, [input])
        #expect(response.hasPrefix("HTTP/1.1 \(status) "))
    }
}

@MainActor @Test func mobileHTTPRejectsResponseHeaderInjection() async throws {
    let server = MobileHTTP()
    defer { server.stop() }
    let port = try await server.start { _ in
        MobileResponse(status: 200, headers: ["X-Fixture": "bad\r\nInjected: yes"], body: Data("hidden".utf8))
    }
    let response = try await mobileExchange(port, ["GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"])
    #expect(response == "HTTP/1.1 500 Internal Server Error\r\nConnection: close\r\nContent-Length: 0\r\n\r\n")
}
