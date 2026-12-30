import CryptoKit
import Foundation
import Testing
@testable import Desktop

private final class PushBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
    func get() -> Value { withLock { $0 } }
}

private final class PushFixtureProtocol: URLProtocol, @unchecked Sendable {
    struct Record {
        let url: URL
        let method: String
        let headers: [String: String]
        let body: Data
        let cachePolicy: URLRequest.CachePolicy
        let timeout: TimeInterval

        func header(_ name: String) -> String? {
            headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
    }

    struct Reply {
        var status: Int
        var headers: [String: String] = [:]
        var body: Data = Data()
        var delay: TimeInterval = 0
    }

    private static let lock = NSLock()
    private static var handler: ((Record) -> Reply)?
    private static var records: [Record] = []
    private static var cancelledPending = 0

    private let stateLock = NSLock()
    private var stopped = false
    private var delivered = false
    private var pending: DispatchWorkItem?

    static func install(_ handler: @escaping (Record) -> Reply) {
        lock.lock()
        defer { lock.unlock() }
        self.handler = handler
        records = []
        cancelledPending = 0
    }

    static func snapshot() -> [Record] {
        lock.lock()
        defer { lock.unlock() }
        return records
    }

    static func cancelledBeforeReply() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return cancelledPending
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let record = Record(url: url, method: request.httpMethod ?? "",
                            headers: request.allHTTPHeaderFields ?? [:],
                            body: Self.body(of: request),
                            cachePolicy: request.cachePolicy, timeout: request.timeoutInterval)
        let reply: Reply
        Self.lock.lock()
        let handler = Self.handler
        Self.records.append(record)
        Self.lock.unlock()
        reply = handler?(record) ?? Reply(status: 500)
        if reply.delay > 0 {
            let item = DispatchWorkItem { [weak self] in self?.finish(reply, url: url) }
            stateLock.lock()
            if stopped {
                stateLock.unlock()
                return
            }
            pending = item
            stateLock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + reply.delay, execute: item)
        } else {
            finish(reply, url: url)
        }
    }

    override func stopLoading() {
        stateLock.lock()
        stopped = true
        let wasPending = !delivered
        pending?.cancel()
        pending = nil
        stateLock.unlock()
        if wasPending {
            Self.lock.lock()
            Self.cancelledPending += 1
            Self.lock.unlock()
        }
    }

    private func finish(_ reply: Reply, url: URL) {
        stateLock.lock()
        if stopped || delivered {
            stateLock.unlock()
            return
        }
        delivered = true
        stateLock.unlock()
        guard let response = HTTPURLResponse(url: url, statusCode: reply.status,
                                             httpVersion: "HTTP/1.1", headerFields: reply.headers) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty { client?.urlProtocol(self, didLoad: reply.body) }
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(contentsOf: buffer[0..<count])
        }
        return data
    }
}

private enum PushFixtureError: Error { case malformed }

private func b64url(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

private func b64urlDecode(_ value: String) -> Data? {
    var encoded = value.replacingOccurrences(of: "-", with: "+")
        .replacingOccurrences(of: "_", with: "/")
    encoded += String(repeating: "=", count: (4 - encoded.utf8.count % 4) % 4)
    return Data(base64Encoded: encoded)
}

private struct PushSubscriber {
    let key: P256.KeyAgreement.PrivateKey
    let auth: Data
    let endpoint: String

    init(token: String) {
        key = P256.KeyAgreement.PrivateKey()
        auth = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        endpoint = "https://web.push.apple.com/\(token)"
    }

    var p256dh: String { b64url(key.publicKey.x963Representation) }
    var authEncoded: String { b64url(auth) }
}

// Independent subscriber-side RFC 8291 decryption built from CryptoKit primitives.
private func decryptPushBody(_ body: Data, subscriber: PushSubscriber) throws -> Data {
    guard body.count > 86 else { throw PushFixtureError.malformed }
    let salt = body.subdata(in: 0..<16)
    let recordSize = body.subdata(in: 16..<20).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    guard recordSize == 4096, body[20] == 65 else { throw PushFixtureError.malformed }
    let asPublicData = body.subdata(in: 21..<86)
    let record = body.subdata(in: 86..<body.count)
    guard record.count >= 17 else { throw PushFixtureError.malformed }
    let asPublic = try P256.KeyAgreement.PublicKey(x963Representation: asPublicData)
    let shared = try subscriber.key.sharedSecretFromKeyAgreement(with: asPublic)
        .withUnsafeBytes { Data($0) }
    var keyInfo = Data("WebPush: info".utf8)
    keyInfo.append(0)
    keyInfo.append(subscriber.key.publicKey.x963Representation)
    keyInfo.append(asPublicData)
    let ikm = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: shared),
                                     salt: subscriber.auth, info: keyInfo, outputByteCount: 32)
    let cek = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt,
                                     info: Data("Content-Encoding: aes128gcm".utf8) + [0],
                                     outputByteCount: 16)
    let nonce = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt,
                                       info: Data("Content-Encoding: nonce".utf8) + [0],
                                       outputByteCount: 12)
        .withUnsafeBytes { Data($0) }
    let combined = nonce + record.prefix(record.count - 16) + record.suffix(16)
    let box = try AES.GCM.SealedBox(combined: combined)
    return try AES.GCM.open(box, using: cek)
}

@MainActor
private func makeFixturePush() -> MobilePush {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PushFixtureProtocol.self]
    return MobilePush(configuration: configuration)
}

@MainActor
private func eventually(_ timeout: TimeInterval = 2, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    } while Date() < deadline
    return condition()
}

@Suite(.serialized)
struct MobilePushTests {
    @MainActor @Test func keysAndSubscriptionValidation() throws {
        PushFixtureProtocol.install { _ in .init(status: 201) }
        let push = makeFixturePush()
        #expect(!push.enabled)
        let keyData = try #require(b64urlDecode(push.publicKey))
        #expect(keyData.count == 65 && keyData.first == 0x04)
        #expect(push.publicKey.count == 87)
        #expect(!push.publicKey.contains("=") && !push.publicKey.contains("+") && !push.publicKey.contains("/"))
        #expect(b64url(keyData) == push.publicKey)
        let signingKey = try P256.Signing.PublicKey(x963Representation: keyData)
        #expect(signingKey.x963Representation == keyData)
        #expect(push.publicKey == push.publicKey)

        let first = PushSubscriber(token: "fixture-token_01")
        #expect(push.subscribe(endpoint: first.endpoint, p256dh: first.p256dh, auth: first.authEncoded))
        #expect(push.enabled)
        #expect(push.subscribe(endpoint: first.endpoint, p256dh: first.p256dh, auth: first.authEncoded))

        let invalidEndpoints = [
            "http://web.push.apple.com/token",
            "https://web.push.apple.com.evil.test/token",
            "https://evil.test/token",
            "https://web.push.apple.com/",
            "https://web.push.apple.com",
            "https://web.push.apple.com/token/extra",
            "https://web.push.apple.com//token",
            "https://web.push.apple.com/token?x=1",
            "https://web.push.apple.com/token#frag",
            "https://web.push.apple.com/token%2Fextra",
            "https://user@web.push.apple.com/token",
            "https://web.push.apple.com:443/token",
            "https://WEB.PUSH.APPLE.COM/token",
            "https://web.push.apple.com/..",
            "https://web.push.apple.com/tök",
            "https://web.push.apple.com/tok en",
            "https://web.push.apple.com/tok\nen",
            " https://web.push.apple.com/token",
            "https://web.push.apple.com/" + String(repeating: "a", count: 1025)
        ]
        for endpoint in invalidEndpoints {
            #expect(!push.subscribe(endpoint: endpoint, p256dh: first.p256dh, auth: first.authEncoded))
        }

        let second = PushSubscriber(token: "second")
        let zeroPoint = Data([0x04] + [UInt8](repeating: 0, count: 64))
        #expect(!push.subscribe(endpoint: second.endpoint, p256dh: "not*base64", auth: second.authEncoded))
        #expect(!push.subscribe(endpoint: second.endpoint, p256dh: b64url(zeroPoint), auth: second.authEncoded))
        #expect(!push.subscribe(endpoint: second.endpoint, p256dh: b64url(first.key.publicKey.x963Representation.dropFirst()), auth: second.authEncoded))
        #expect(!push.subscribe(endpoint: second.endpoint, p256dh: second.p256dh, auth: b64url(Data(repeating: 1, count: 15))))
        #expect(!push.subscribe(endpoint: second.endpoint, p256dh: second.p256dh, auth: b64url(Data(repeating: 1, count: 17))))
        #expect(!push.subscribe(endpoint: second.endpoint, p256dh: second.p256dh, auth: "!!!!"))
        #expect(push.enabled)

        push.cancel()
        #expect(!push.enabled)
        push.cancel()
        #expect(!push.enabled)
        #expect(push.subscribe(endpoint: second.endpoint, p256dh: second.p256dh, auth: second.authEncoded))
        #expect(push.enabled)
    }

    @MainActor @Test func matchesRFC8291PublishedVector() throws {
        let uaPublic = try #require(b64urlDecode("BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4"))
        let auth = try #require(b64urlDecode("BTBZMqHH6r4Tts7J_aSIgg"))
        let salt = try #require(b64urlDecode("DGv6ra1nlYgDCS1FRnbzlw"))
        let senderKey = try P256.KeyAgreement.PrivateKey(
            rawRepresentation: try #require(b64urlDecode("yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw")))
        #expect(b64url(senderKey.publicKey.x963Representation) ==
            "BP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8")
        let expected = try #require(b64urlDecode(
            "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN"))
        let body = try MobilePush.encryptedBody(payload: Data("When I grow up, I want to be a watermelon".utf8),
                                                p256dh: uaPublic, auth: auth, ephemeral: senderKey, salt: salt)
        #expect(body.count == 144)
        #expect(body == expected)
    }

    @MainActor @Test func encryptsRFC8291RecordAndSignsVAPID() async throws {
        let first = PushSubscriber(token: "first-phone")
        let second = PushSubscriber(token: "second-phone")
        let captured = PushBox<[PushFixtureProtocol.Record]>([])
        PushFixtureProtocol.install { record in
            captured.withLock { $0.append(record) }
            return .init(status: 201)
        }
        let push = makeFixturePush()
        #expect(push.subscribe(endpoint: first.endpoint, p256dh: first.p256dh, auth: first.authEncoded))
        #expect(push.subscribe(endpoint: second.endpoint, p256dh: second.p256dh, auth: second.authEncoded))
        push.notify()
        #expect(await eventually { captured.get().count == 2 })

        let now = Int(Date().timeIntervalSince1970)
        let records = captured.get()
        let payload = Data(#"{"v":1}"#.utf8) + [0x02]
        for record in records {
            #expect(record.method == "POST")
            #expect(record.url.absoluteString.hasPrefix("https://web.push.apple.com/"))
            #expect(record.header("Content-Encoding") == "aes128gcm")
            #expect(record.header("Content-Type") == "application/octet-stream")
            #expect(record.header("TTL") == "3600")
            #expect(record.header("Cookie") == nil)
            #expect(record.cachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
            #expect(record.timeout > 0 && record.timeout <= 10)
            let authorization = try #require(record.header("Authorization"))
            #expect(authorization.hasPrefix("vapid t="))
            let rest = authorization.dropFirst("vapid t=".count)
            let separator = try #require(rest.range(of: ", k="))
            let jwt = String(rest[..<separator.lowerBound])
            let k = String(rest[separator.upperBound...])
            #expect(k == push.publicKey)
            let segments = jwt.split(separator: ".", omittingEmptySubsequences: false)
            #expect(segments.count == 3)
            let headerData = try #require(b64urlDecode(String(segments[0])))
            let header = try #require(try JSONSerialization.jsonObject(with: headerData) as? [String: Any])
            #expect(header["alg"] as? String == "ES256")
            #expect(header["typ"] as? String == "JWT")
            let claimsData = try #require(b64urlDecode(String(segments[1])))
            let claims = try #require(try JSONSerialization.jsonObject(with: claimsData) as? [String: Any])
            #expect(claims["aud"] as? String == "https://web.push.apple.com")
            #expect(claims["sub"] as? String == "https://github.com/Neky777")
            let expiry = try #require(claims["exp"] as? Int)
            #expect(expiry > now)
            #expect(expiry <= now + 86_400)
            let signature = try #require(b64urlDecode(String(segments[2])))
            #expect(signature.count == 64)
            let vapidKeyData = try #require(b64urlDecode(k))
            #expect(vapidKeyData.count == 65 && vapidKeyData.first == 0x04)
            let vapidPublic = try P256.Signing.PublicKey(x963Representation: vapidKeyData)
            let signingInput = Data((segments[0] + "." + segments[1]).utf8)
            let ecdsa = try P256.Signing.ECDSASignature(rawRepresentation: signature)
            #expect(vapidPublic.isValidSignature(ecdsa, for: signingInput))
            #expect(record.body.count == 86 + 8 + 16)
        }
        for subscriber in [first, second] {
            let record = try #require(records.first { $0.url.absoluteString == subscriber.endpoint })
            let plain = try decryptPushBody(record.body, subscriber: subscriber)
            #expect(plain == payload)
        }

        push.notify()
        #expect(await eventually { captured.get().count == 4 })
        let next = captured.get()
        for subscriber in [first, second] {
            let bodies = next.filter { $0.url.absoluteString == subscriber.endpoint }.map(\.body)
            #expect(bodies.count == 2)
            if bodies.count == 2 {
                #expect(bodies[0] != bodies[1])
                for body in bodies {
                    #expect(try decryptPushBody(body, subscriber: subscriber) == payload)
                }
            }
        }
    }

    @MainActor @Test func revokesGoneAndNotFoundOnly() async throws {
        let gone = PushSubscriber(token: "gone")
        let missing = PushSubscriber(token: "missing")
        let forbidden = PushSubscriber(token: "forbidden")
        let failing = PushSubscriber(token: "failing")
        let statuses = [gone.endpoint: 410, missing.endpoint: 404,
                        forbidden.endpoint: 403, failing.endpoint: 500]
        let captured = PushBox<[PushFixtureProtocol.Record]>([])
        PushFixtureProtocol.install { record in
            captured.withLock { $0.append(record) }
            return .init(status: statuses[record.url.absoluteString] ?? 500)
        }
        let push = makeFixturePush()
        #expect(push.subscribe(endpoint: gone.endpoint, p256dh: gone.p256dh, auth: gone.authEncoded))
        #expect(push.subscribe(endpoint: missing.endpoint, p256dh: missing.p256dh, auth: missing.authEncoded))
        push.notify()
        #expect(await eventually { !push.enabled })
        #expect(captured.get().count == 2)
        push.notify()
        try await Task.sleep(for: .milliseconds(100))
        #expect(captured.get().count == 2)

        let kept = makeFixturePush()
        #expect(kept.subscribe(endpoint: forbidden.endpoint, p256dh: forbidden.p256dh, auth: forbidden.authEncoded))
        #expect(kept.subscribe(endpoint: failing.endpoint, p256dh: failing.p256dh, auth: failing.authEncoded))
        kept.notify()
        #expect(await eventually { captured.get().count == 4 })
        kept.notify()
        #expect(await eventually { captured.get().count == 6 })
        try await Task.sleep(for: .milliseconds(100))
        #expect(captured.get().count == 6)
        #expect(kept.enabled)
        let counts = Dictionary(grouping: captured.get(), by: { $0.url.absoluteString }).mapValues(\.count)
        #expect(counts[forbidden.endpoint] == 2)
        #expect(counts[failing.endpoint] == 2)
    }

    @MainActor @Test func replacementIsNotRevokedByOldDelayedGone() async throws {
        let original = PushSubscriber(token: "replace-me")
        let replacement = PushSubscriber(token: "replace-me")
        let delay = PushBox<TimeInterval>(0)
        let captured = PushBox<[PushFixtureProtocol.Record]>([])
        PushFixtureProtocol.install { record in
            captured.withLock { $0.append(record) }
            return .init(status: 410, delay: delay.get())
        }
        let push = makeFixturePush()
        #expect(push.subscribe(endpoint: original.endpoint, p256dh: original.p256dh, auth: original.authEncoded))
        delay.withLock { $0 = 0.15 }
        push.notify()
        #expect(await eventually { captured.get().count == 1 })
        #expect(push.subscribe(endpoint: replacement.endpoint, p256dh: replacement.p256dh, auth: replacement.authEncoded))
        try await Task.sleep(for: .milliseconds(300))
        #expect(push.enabled)
        delay.withLock { $0 = 0 }
        push.notify()
        #expect(await eventually { captured.get().count == 2 })
        let records = captured.get()
        #expect(records.count == 2)
        // The first send used the original keys; the second uses the replacement.
        #expect(try decryptPushBody(records[0].body, subscriber: original) == Data(#"{"v":1}"#.utf8) + [0x02])
        #expect((try? decryptPushBody(records[1].body, subscriber: original)) == nil)
        #expect(try decryptPushBody(records[1].body, subscriber: replacement) == Data(#"{"v":1}"#.utf8) + [0x02])
    }

    @MainActor @Test func hardenedConfigurationAndNoRedirects() async throws {
        let configuration = MobilePush.harden(.ephemeral)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
        #expect(configuration.urlCache == nil)
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.httpShouldSetCookies == false)
        #expect(configuration.httpCookieAcceptPolicy == .never)
        #expect(configuration.timeoutIntervalForRequest > 0 && configuration.timeoutIntervalForRequest <= 10)
        #expect(configuration.timeoutIntervalForResource > 0 && configuration.timeoutIntervalForResource <= 15)
        #expect(configuration.waitsForConnectivity == false)

        let subscriber = PushSubscriber(token: "redirect-source")
        let captured = PushBox<[PushFixtureProtocol.Record]>([])
        PushFixtureProtocol.install { record in
            captured.withLock { $0.append(record) }
            return .init(status: 302, headers: [
                "Location": "https://web.push.apple.com/redirect-target",
                "Set-Cookie": "session=secret; Path=/"
            ])
        }
        let push = makeFixturePush()
        #expect(push.subscribe(endpoint: subscriber.endpoint, p256dh: subscriber.p256dh, auth: subscriber.authEncoded))
        push.notify()
        #expect(await eventually { captured.get().count >= 1 })
        try await Task.sleep(for: .milliseconds(150))
        let first = captured.get()
        #expect(first.count == 1)
        #expect(first.first?.url.absoluteString == subscriber.endpoint)
        #expect(push.enabled)
        push.notify()
        #expect(await eventually { captured.get().count == 2 })
        let records = captured.get()
        #expect(records.count == 2)
        #expect(records.allSatisfy { $0.header("Cookie") == nil })
        #expect(records.last?.url.absoluteString == subscriber.endpoint)
    }

    @MainActor @Test func cancelStopsQueuedAndInFlightSendsWithoutReplay() async throws {
        let old = PushSubscriber(token: "old-phone")
        let fresh = PushSubscriber(token: "fresh-phone")
        let delay = PushBox<TimeInterval>(0)
        let captured = PushBox<[PushFixtureProtocol.Record]>([])
        PushFixtureProtocol.install { record in
            captured.withLock { $0.append(record) }
            let pause = delay.get()
            return .init(status: pause > 0 ? 410 : 201, delay: pause)
        }
        let push = makeFixturePush()
        #expect(push.subscribe(endpoint: old.endpoint, p256dh: old.p256dh, auth: old.authEncoded))
        push.notify()
        push.cancel()
        #expect(!push.enabled)
        try await Task.sleep(for: .milliseconds(120))
        #expect(captured.get().isEmpty)

        #expect(push.subscribe(endpoint: fresh.endpoint, p256dh: fresh.p256dh, auth: fresh.authEncoded))
        try await Task.sleep(for: .milliseconds(120))
        #expect(captured.get().isEmpty)

        delay.withLock { $0 = 0.25 }
        push.notify()
        #expect(await eventually { captured.get().count == 1 })
        push.cancel()
        #expect(!push.enabled)
        #expect(await eventually { PushFixtureProtocol.cancelledBeforeReply() >= 1 })
        #expect(push.subscribe(endpoint: fresh.endpoint, p256dh: fresh.p256dh, auth: fresh.authEncoded))
        try await Task.sleep(for: .milliseconds(350))
        #expect(captured.get().count == 1)
        #expect(push.enabled)

        delay.withLock { $0 = 0 }
        push.notify()
        #expect(await eventually { captured.get().count == 2 })
        #expect(captured.get().last?.url.absoluteString == fresh.endpoint)
        #expect(push.enabled)
    }
}
