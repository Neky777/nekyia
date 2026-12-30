import CryptoKit
import Foundation
import Testing
@testable import Desktop

@MainActor
private struct Pocket {
    let start = Date()
    let key = P256.Signing.PrivateKey()
    let gate:MobileGate
    let base = "https://mac.test.ts.net:9443"
    init() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:dir) }
        for file in ["index.html","mobile.js","style.css","app.webmanifest","sw.js","icon.png"] {
            try Data(file.utf8).write(to:dir.appendingPathComponent(file))
        }
        gate = try MobileGate(url:URL(string:base + "/")!, resources:dir, now:start)
    }

    func api(_ values:MobileGate.Object,sign:P256.Signing.PrivateKey? = nil,origin:String? = nil) throws -> MobileRequest {
        let body = try JSONSerialization.data(withJSONObject:values)
        var headers = ["host":"mac.test.ts.net:9443","origin":origin ?? base,"x-nekyia":"1","content-type":"application/json"]
        if let sign { headers["x-signature"] = try sign.signature(for:body).rawRepresentation.base64EncodedString() }
        return MobileRequest(method:"POST",path:"/api",headers:headers,body:body)
    }

    func pair(_ value:String,origin:String? = nil) throws -> MobileRequest {
        try api(["action":"pair","ticket":value,"key":key.publicKey.x963Representation.base64EncodedString()],origin:origin)
    }
}

@MainActor @Test func mobileGateBindsOriginAndRevokesImmediately() throws {
    let fixture = try Pocket()
    let gate = fixture.gate
    let code = try #require(gate.code)
    let token = try #require(gate.link?.fragment)
    #expect(code.count == 8)
    let cross = try fixture.pair(code, origin:"https://mac.test.ts.net")
    #expect(gate.handle(cross).status == 403)
    let unsigned = try fixture.api(["action":"state"])
    #expect(gate.handle(unsigned).status == 403)
    let attempt = try fixture.pair(token)
    let response = gate.handle(attempt)
    #expect(response.status == 200)
    #expect(gate.paired && gate.link == nil && gate.code == nil)
    #expect(gate.handle(attempt).status == 403)
    let json = try #require(try JSONSerialization.jsonObject(with:response.body) as? [String:String])
    let nonce = try #require(json["nonce"])
    let request = ["action":"send","nonce":nonce,"text":"test"]
    let forged = try fixture.api(request,sign:P256.Signing.PrivateKey())
    #expect(gate.handle(forged).status == 403)
    var sends = 0
    gate.perform = { _ in sends += 1; return ["ok":true] }
    let signed = try fixture.api(request,sign:fixture.key)
    let first = gate.handle(signed)
    #expect(first.status == 200)
    #expect(gate.handle(signed).status == 409)
    #expect(sends == 1)
    let parsed = try #require(try JSONSerialization.jsonObject(with:first.body) as? [String:Any])
    let next = try #require(parsed["nonce"] as? String)
    #expect(nonce != next)
    let end = try fixture.api(["action":"disconnect","nonce":next],sign:fixture.key)
    #expect(gate.handle(end).status == 200)
    #expect(gate.expired())
    #expect(gate.handle(attempt).status == 403)
}

@MainActor @Test func mobileGateLimitsAttemptsAndLifetime() throws {
    let a = try Pocket()
    let code = try #require(a.gate.code)
    let manual = try a.pair(code)
    let wrong = try a.pair("invalid")
    for _ in 0..<5 { #expect(a.gate.handle(wrong).status == 403) }
    #expect(a.gate.expired())
    #expect(a.gate.handle(manual).status == 403)
    let b = try Pocket()
    let pin = try #require(b.gate.code)
    let pair = try b.pair(pin)
    #expect(b.gate.handle(pair,now:b.start.addingTimeInterval(120)).status == 403)
    let c = try Pocket()
    let ok = try c.pair(#require(c.gate.code))
    #expect(c.gate.handle(ok).status == 200)
    #expect(!c.gate.expired(c.start.addingTimeInterval(121)))
    #expect(c.gate.expired(c.start.addingTimeInterval(43200)))
}

@MainActor @Test func mobileGateServesOnlyPackagedFiles() throws {
    let gate = try Pocket().gate
    func get(_ path:String,_ authority:String = "mac.test.ts.net:9443") -> MobileResponse {
        gate.handle(MobileRequest(method:"GET",path:path,headers:["host":authority],body:Data()))
    }
    #expect(get("/").headers["Cache-Control"] == "no-store")
    #expect(get("/sw.js").status == 200)
    #expect(get("/","mac.test.ts.net:443").status == 403)
    for path in ["/api","/../settings","/mobile.js?x","/session","/index.html"] {
        #expect(get(path).status == 404)
    }
}

@Test func mobileCodexPlaceholderRequiresAnEmptyComposerAndFooter() {
    let placeholder = "›  Ask Codex to do anything"
    let status = ["GPT-6.3 Astra max · ~/project","← for agents · ? for shortcuts"]
    #expect(MobileTerminal.ready([placeholder]+status,kind:.codex,activity:.idle))
    #expect(!MobileTerminal.ready([placeholder],kind:.codex,activity:.idle))
    #expect(!MobileTerminal.ready([placeholder + " draft"]+status,kind:.codex,activity:.idle))
    #expect(!MobileTerminal.ready([placeholder,"  draft"]+status,kind:.codex,activity:.idle))
}
