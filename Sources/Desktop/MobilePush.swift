import CryptoKit
import Foundation

/// Opt-in Web Push sender for one paired iPhone. All state lives in memory for
/// the lifetime of the pairing: the VAPID key pair and the browser
/// subscriptions. Notifications carry only `{"v":1}`; the service worker owns
/// the visible text. Requests can only reach Apple's push endpoint.
@MainActor
final class MobilePush {
    private struct Subscription: Sendable {
        let id: UUID
        let endpoint: String
        let url: URL
        let p256dh: Data
        let auth: Data
    }

    private enum Issue: Error { case encryption }

    private static let endpointPrefix = "https://web.push.apple.com/"
    private static let payload = Data(#"{"v":1}"#.utf8)
    private static let recordSize: UInt32 = 4096
    private static let ttl = "3600"
    private static let timeout: TimeInterval = 8
    private static let vapidAudience = "https://web.push.apple.com"
    private static let vapidSubject = "https://github.com/Neky777"
    private static let vapidLifetime = 12 * 3600

    private let session: URLSession
    private let vapidKey: P256.Signing.PrivateKey
    private var subscriptions: [String: Subscription] = [:]
    private var generation: UInt64 = 0
    private var tasks: [UUID: Task<Void, Never>] = [:]

    init() {
        session = URLSession(configuration: Self.harden(.ephemeral),
                             delegate: PushSessionDelegate(), delegateQueue: nil)
        vapidKey = P256.Signing.PrivateKey()
    }

    // Fixture seam for local tests. Applies the same hardening and redirect
    // policy as init() without adding any production configuration path.
    init(configuration: URLSessionConfiguration) {
        session = URLSession(configuration: Self.harden(configuration),
                             delegate: PushSessionDelegate(), delegateQueue: nil)
        vapidKey = P256.Signing.PrivateKey()
    }

    deinit { session.invalidateAndCancel() }

    /// VAPID public key, uncompressed X9.63, base64url without padding.
    var publicKey: String { Self.encode(vapidKey.publicKey.x963Representation) }

    /// True while at least one validated subscription is active.
    var enabled: Bool { !subscriptions.isEmpty }

    /// Adds or replaces one browser subscription. Rejects anything except
    /// Apple's HTTPS push endpoint and a valid P-256 key with a 16-byte auth
    /// secret.
    func subscribe(endpoint: String, p256dh: String, auth: String) -> Bool {
        guard let url = Self.validEndpoint(endpoint),
              let key = Self.decodeBase64URL(p256dh), key.count == 65, key.first == 0x04,
              (try? P256.KeyAgreement.PublicKey(x963Representation: key)) != nil,
              let secret = Self.decodeBase64URL(auth), secret.count == 16 else { return false }
        subscriptions[endpoint] = Subscription(id: UUID(), endpoint: endpoint, url: url,
                                               p256dh: key, auth: secret)
        return true
    }

    /// Forgets every subscription and cancels pending or in-flight sends. A
    /// later subscription never receives anything queued before this call.
    func cancel() {
        generation &+= 1
        subscriptions.removeAll()
        let running = tasks.values
        tasks.removeAll()
        for task in running { task.cancel() }
    }

    /// Sends the generic payload to the current subscriptions. Callers own
    /// throttling and coalescing; each call starts one asynchronous batch.
    func notify() {
        guard !subscriptions.isEmpty else { return }
        let batch = Array(subscriptions.values)
        let issue = generation
        let id = UUID()
        tasks[id] = Task { @MainActor [weak self] in
            await withTaskGroup(of: Void.self) { group in
                for subscription in batch {
                    group.addTask { [weak self] in
                        await self?.deliver(subscription, issue: issue)
                    }
                }
            }
            self?.tasks[id] = nil
        }
    }

    private func deliver(_ subscription: Subscription, issue: UInt64) async {
        guard issue == generation, !Task.isCancelled,
              subscriptions[subscription.endpoint]?.id == subscription.id,
              let request = try? Self.request(subscription: subscription,
                                              signingKey: vapidKey,
                                              publicKey: publicKey) else { return }
        do {
            let (_, response) = try await session.data(for: request)
            guard issue == generation, !Task.isCancelled,
                  let status = (response as? HTTPURLResponse)?.statusCode,
                  status == 404 || status == 410 else { return }
            // Revoke only the exact subscription that failed, never a newer
            // subscription that reused the same endpoint while this was sent.
            if subscriptions[subscription.endpoint]?.id == subscription.id {
                subscriptions.removeValue(forKey: subscription.endpoint)
            }
        } catch {
            // Cancellation, timeout or transport failure: keep the
            // subscription and never retry or replay the notification.
        }
    }

    static func harden(_ configuration: URLSessionConfiguration) -> URLSessionConfiguration {
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        configuration.waitsForConnectivity = false
        return configuration
    }

    private static func validEndpoint(_ endpoint: String) -> URL? {
        guard endpoint.utf8.count <= endpointPrefix.utf8.count + 1024,
              endpoint.hasPrefix(endpointPrefix) else { return nil }
        let token = endpoint.utf8.dropFirst(endpointPrefix.utf8.count)
        guard !token.isEmpty, token.count <= 1024, token.allSatisfy({ byte in
            (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) ||
                (byte >= 97 && byte <= 122) || byte == 45 || byte == 95
        }) else { return nil }
        guard let url = URL(string: endpoint), url.scheme == "https",
              url.host == "web.push.apple.com", url.user == nil, url.password == nil,
              url.port == nil, url.query == nil, url.fragment == nil,
              url.path.utf8.count == 1 + token.count else { return nil }
        return url
    }

    private static func decodeBase64URL(_ value: String) -> Data? {
        guard !value.isEmpty, value.utf8.count <= 4096 else { return nil }
        var body = value
        var padding = 0
        while body.hasSuffix("="), padding < 2 {
            body.removeLast()
            padding += 1
        }
        guard !body.isEmpty, !body.contains("="), body.utf8.count % 4 != 1 else { return nil }
        guard body.utf8.allSatisfy({ byte in
            (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) ||
                byte == 45 || byte == 95
        }) else { return nil }
        if padding > 0, (body.utf8.count + padding) % 4 != 0 { return nil }
        var encoded = body.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.utf8.count % 4) % 4)
        return Data(base64Encoded: encoded)
    }

    private static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func request(subscription: Subscription,
                                signingKey: P256.Signing.PrivateKey,
                                publicKey: String) throws -> URLRequest {
        let body = try encryptedBody(p256dh: subscription.p256dh, auth: subscription.auth)
        let jwt = try vapidToken(signingKey: signingKey, now: Date())
        var request = URLRequest(url: subscription.url,
                                 cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                                 timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpBody = body
        request.httpShouldHandleCookies = false
        request.setValue("vapid t=\(jwt), k=\(publicKey)", forHTTPHeaderField: "Authorization")
        request.setValue(ttl, forHTTPHeaderField: "TTL")
        request.setValue("aes128gcm", forHTTPHeaderField: "Content-Encoding")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        return request
    }

    private static func encryptedBody(p256dh: Data, auth: Data) throws -> Data {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        return try encryptedBody(payload: payload, p256dh: p256dh, auth: auth,
                                 ephemeral: ephemeral, salt: salt)
    }

    // RFC 8291 content encryption for a single RFC 8188 aes128gcm record.
    // Internal so tests can replay the published RFC 8291 vector exactly.
    static func encryptedBody(payload: Data, p256dh: Data, auth: Data,
                              ephemeral: P256.KeyAgreement.PrivateKey,
                              salt: Data) throws -> Data {
        guard salt.count == 16, auth.count == 16, p256dh.count == 65,
              payload.count + 17 < Int(recordSize) else { throw Issue.encryption }
        let subscriber = try P256.KeyAgreement.PublicKey(x963Representation: p256dh)
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: subscriber)
        let ecdhSecret = shared.withUnsafeBytes { Data($0) }
        let ephemeralPublic = ephemeral.publicKey.x963Representation

        var keyInfo = Data("WebPush: info".utf8)
        keyInfo.append(0)
        keyInfo.append(p256dh)
        keyInfo.append(ephemeralPublic)
        let inputKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ecdhSecret),
                                              salt: auth, info: keyInfo, outputByteCount: 32)

        let aesKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: inputKey, salt: salt,
                                            info: Data("Content-Encoding: aes128gcm".utf8) + [0],
                                            outputByteCount: 16)
        let nonceData = HKDF<SHA256>.deriveKey(inputKeyMaterial: inputKey, salt: salt,
                                               info: Data("Content-Encoding: nonce".utf8) + [0],
                                               outputByteCount: 12)
            .withUnsafeBytes { Data($0) }
        let nonce = try AES.GCM.Nonce(data: nonceData)
        var record = payload
        record.append(0x02)
        let sealed = try AES.GCM.seal(record, using: aesKey, nonce: nonce)
        guard let combined = sealed.combined, combined.count > 12 else { throw Issue.encryption }

        var body = Data()
        body.append(salt)
        body.append(contentsOf: [UInt8(recordSize >> 24), UInt8((recordSize >> 16) & 0xff),
                                 UInt8((recordSize >> 8) & 0xff), UInt8(recordSize & 0xff)])
        body.append(UInt8(ephemeralPublic.count))
        body.append(ephemeralPublic)
        body.append(contentsOf: combined.dropFirst(12))
        return body
    }

    // RFC 8292 VAPID token: ES256 over the compact JWT signing input.
    private static func vapidToken(signingKey: P256.Signing.PrivateKey, now: Date) throws -> String {
        let header = encode(Data(#"{"typ":"JWT","alg":"ES256"}"#.utf8))
        let expiry = Int(now.timeIntervalSince1970) + vapidLifetime
        let claims = "{\"aud\":\"\(vapidAudience)\",\"exp\":\(expiry),\"sub\":\"\(vapidSubject)\"}"
        let signingInput = header + "." + encode(Data(claims.utf8))
        let signature = try signingKey.signature(for: Data(signingInput.utf8))
        return signingInput + "." + encode(signature.rawRepresentation)
    }
}

// URLSession asks the delegate before following a redirect. Returning nil
// hands the 3xx response back to the caller instead of contacting another URL.
private final class PushSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
