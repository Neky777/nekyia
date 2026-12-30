import Testing
@testable import Desktop

@Test func artLinkIsAnExactLocalIdentifier() {
    let key = String(repeating:"a4",count:16)
    #expect(ArtLink.target(ArtLink.prefix+key) == key)
    for invalid in [key+"/",key+"?test",key+"#foo","../"+key,key.uppercased(),"",key+"\n"] {
        #expect(ArtLink.target(ArtLink.prefix+invalid) == nil)
    }
    #expect(ArtLink.target("https://canvas.nekyia.invalid.example/"+key) == nil)
}
