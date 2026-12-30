import Foundation
import Testing
@testable import Desktop

@Test func onlyLoopbackStaysInTheWorkspace() throws {
    for s in ["http://localhost:4173/#a","http://127.0.0.1:1234","https://[::1]:3000/",
              "http://shop.localhost:88","http://0.0.0.0:8888/index?x=1&y=2"] {
        let parsed = try #require(WebAddress.parse(s))
        #expect(WebAddress.local(parsed))
    }
    #expect(WebAddress.parse("localhost:4173/path", fromField:true)?.absoluteString == "http://localhost:4173/path")
    #expect(WebAddress.parse("http://0.0.0.0:99")?.host == "127.0.0.1")
    for s in ["http://localhost.example.com","https://127.0.0.1.example","https://example.org/localhost","http://192.168.0.1"] {
        let parsed = try #require(WebAddress.parse(s))
        #expect(!WebAddress.local(parsed))
    }
    for s in ["https://localhost@evil.org","http://a:b@localhost","http://localhost:0","http://localhost:79999",
              "http://localhost/\nescape","javascript:alert(1)","file:///etc/passwd","data:text/plain,example"] {
        #expect(WebAddress.parse(s) == nil)
    }
}

@Test func dropRetainsOnlyChosenFilesEvenAfterUnlink() throws {
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at:temp) }
    try fm.createDirectory(at:temp,withIntermediateDirectories:false)
    let file = temp.appendingPathComponent("Снимок экрана — 24.12 в 10.20 $(oops).png")
    let data = Data("temporary image bytes".utf8)
    try data.write(to:file)
    let chosen = try AttachmentBatch(files:[file,file])
    try fm.removeItem(at:file)
    let result = try chosen.store(in:temp.appendingPathComponent("Saved"))
    #expect(result.count == 2)
    #expect(Set(result).count == 2)
    for dst in result {
        #expect(try Data(contentsOf:dst) == data)
        #expect(dst.pathExtension == "png")
        #expect(!dst.lastPathComponent.contains(" ") && !dst.lastPathComponent.contains("$"))
        let attrs = try fm.attributesOfItem(atPath:dst.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
    }
    let alias = temp.appendingPathComponent("alias")
    try fm.createSymbolicLink(at:alias,withDestinationURL:result[0])
    #expect(throws: Error.self) { try AttachmentBatch(files:[alias]) }
    #expect(throws: Error.self) { try AttachmentBatch(files:[temp]) }
    #expect(AttachmentBatch.shellPath(URL(fileURLWithPath:"/tmp/a'b")).contains("'\\''"))
}
