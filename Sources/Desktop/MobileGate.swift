import CryptoKit
import Foundation

/// One running share, one browser key. There is no cookie that another HTTPS
/// service on the same Tailscale name (on a different port) could receive.
@MainActor
final class MobileGate {
    typealias Object = [String:Any]
    private static let files = [
        "/":("index.html","text/html; charset=utf-8"),
        "/mobile.js":("mobile.js","text/javascript; charset=utf-8"),
        "/style.css":("style.css","text/css; charset=utf-8"),
        "/app.webmanifest":("app.webmanifest","application/manifest+json"),
        "/sw.js":("sw.js","text/javascript; charset=utf-8"),
        "/icon.png":("icon.png","image/png")
    ]
    private static let policy = [
        "Cache-Control":"no-store",
        "X-Content-Type-Options":"nosniff",
        "X-Frame-Options":"DENY",
        "Referrer-Policy":"no-referrer",
        "Cross-Origin-Resource-Policy":"same-origin",
        "Content-Security-Policy":"default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self'; manifest-src 'self'; worker-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'; object-src 'none'"
    ]
    private let files: [String:MobileResponse]
    private let authority:String
    private let origin:String
    private let deadline: Date
    private var key:P256.Signing.PublicKey?
    private var nonce=UUID().uuidString
    private var attempts=0
    private var revoked=false
    private var lastRequest=Date.distantPast
    private var lastRead=Date.distantPast
    private(set) var code:String?
    private(set) var link:URL?
    private(set) var pairingDeadline: Date
    var paired:Bool { key != nil && !revoked }
    var onChange:(() -> Void)?
    var perform:((Object)->Object)?
    var onStop:(() -> Void)?

    init(url: URL, resources:URL, now:Date=Date()) throws {
        guard let host=url.host, let port=url.port, url.path=="/",
              url.scheme=="https" || (url.scheme=="http" && host=="127.0.0.1") else { throw URLError(.badURL) }
        authority="\(host):\(port)"
        origin="\(url.scheme!)://\(authority)"
        deadline=now.addingTimeInterval(12*3600)
        pairingDeadline=now.addingTimeInterval(120)
        code=String(format:"%08d",Int.random(in:0..<100_000_000))
        link=URL(string:origin+"/#"+UUID().uuidString)
        var assets=[String:MobileResponse]()
        for (route,(file,type)) in Self.files {
            let data=try Data(contentsOf:resources.appendingPathComponent(file))
            guard !data.isEmpty else { throw URLError(.zeroByteResource) }
            assets[route]=Self.response(200,type,data)
        }
        files=assets
    }

    func revoke(){
        key=nil
        code=nil
        link=nil
        revoked=true
        perform=nil
    }

    func expired(_ now:Date=Date())->Bool {
        revoked || now >= deadline || (!paired && (attempts>=5 || now >= pairingDeadline))
    }

    private static func response(_ status:Int,_ type:String,_ body:Data)->MobileResponse {
        var headers=policy
        headers["Content-Type"]=type
        return MobileResponse(status:status,headers:headers,body:body)
    }
    static func reply(_ status:Int,_ data:Object=[:])->MobileResponse {
        guard let body=try? JSONSerialization.data(withJSONObject:data) else {
            return response(500,"application/json",Data("{}".utf8))
        }
        return response(status,"application/json",body)
    }

    func handle(_ request: MobileRequest, now:Date=Date())->MobileResponse {
        let headers=request.headers
        guard !expired(now),headers["host"]?.lowercased()==authority else { return Self.reply(403) }
        if request.method=="GET" {
            return files[request.path] ?? Self.reply(404)
        }
        // Only the origin served by this instance may issue even a pairing request.
        guard request.method=="POST",request.path=="/api",
              headers["origin"]==origin,headers["x-nekyia"]=="1",
              headers["content-type"]?.lowercased()=="application/json",
              request.body.count<=16_384,
              let message=(try? JSONSerialization.jsonObject(with:request.body)) as? Object,
              let action=message["action"] as? String else { return Self.reply(403) }
        if action=="challenge" {
            return Self.reply(200,["paired":paired,"nonce":nonce])
        }
        if !paired && action=="pair" {
            guard let ticket=message["ticket"] as? String,
                  let raw=message["key"] as? String,let data=Data(base64Encoded:raw),
                  let device=try? P256.Signing.PublicKey(x963Representation:data) else { return Self.reply(400) }
            guard !ticket.isEmpty,ticket==link?.fragment || ticket==code else {
                attempts+=1
                if expired(now) { onStop?() }
                return Self.reply(403)
            }
            key=device
            nonce=UUID().uuidString
            code=nil
            link=nil
            onChange?()
            return Self.reply(200,["nonce":nonce])
        }
        guard let key,let raw=headers["x-signature"],let signature=Data(base64Encoded:raw),
              let signed=try? P256.Signing.ECDSASignature(rawRepresentation:signature),
              key.isValidSignature(signed,for:request.body) else { return Self.reply(403) }
        // Rotate before entering any handler. A lost reply must not replay a write.
        guard message["nonce"] as? String == nonce else { return Self.reply(409) }
        nonce=UUID().uuidString
        if action=="disconnect" {
            revoke()
            onStop?()
            return Self.reply(200,["ok":true])
        }
        let read=action=="state"
        let elapsed=now.timeIntervalSince(read ? lastRead : lastRequest)
        var result:Object
        if elapsed>=0 && elapsed < (read ? 0.21 : 0.35) {
            result=["error":"slow"]
        } else {
            if read { lastRead=now } else { lastRequest=now }
            result=perform?(message) ?? ["error":"stopped"]
        }
        result["nonce"]=nonce
        return Self.reply(200,result)
    }
}
