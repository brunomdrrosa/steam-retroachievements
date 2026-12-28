import Foundation
import Testing
@testable import RACore

private func reply(_ text: String, status: String = "200") -> Data {
    let quoted = String(decoding: try! JSONEncoder().encode(text), as: UTF8.self)
    return Data(#"{"responseData":{"translatedText":\#(quoted)},"responseStatus":\#(status)}"#.utf8)
}
private func query(_ url: URL, _ name: String) -> String? {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
}

@Test func translatesAndKeepsForGood() async {
    let dir = tempDir(), transport = FakeTransport { url in (reply("pt:" + (query(url, "q") ?? "")), 200) }
    let texts = ["Boss Rush", "Win & don't lose + 100%", "", "Boss Rush"]
    let want = ["Boss Rush": "pt:Boss Rush", "Win & don't lose + 100%": "pt:Win & don't lose + 100%"]
    #expect(await Translator(cache: DiskCache(directory: dir), transport: transport).translate(texts, to: "pt-BR") == .init(texts: want))
    #expect(transport.urls.count == 2)
    #expect(transport.urls.allSatisfy { query($0, "langpair") == "en|pt-BR" && query($0, "de") == nil })
    // After a restart it comes from the disk, and each language is kept apart.
    let again = Translator(cache: DiskCache(directory: dir), transport: transport)
    #expect(await again.translate(texts, to: "pt-BR").texts == want)
    #expect(transport.urls.count == 2)
    _ = await again.translate(["Boss Rush"], to: "es", email: "me@example.com")
    #expect(transport.urls.count == 3)
    #expect(query(transport.urls[2], "langpair") == "en|es" && query(transport.urls[2], "de") == "me@example.com")
}

@Test func translationLimitStopsAndIsNotKept() async {
    let dir = tempDir(), warning = "MYMEMORY WARNING: YOU USED ALL AVAILABLE FREE TRANSLATIONS FOR TODAY."
    let transport = FakeTransport { url in query(url, "q") == "a" ? (reply("um"), 200) : (reply(warning, status: "\"429\""), 200) }
    let result = await Translator(cache: DiskCache(directory: dir), transport: transport).translate((0..<40).map { "b\($0)" } + ["a"], to: "es")
    #expect(result == .init(texts: ["a": "um"], limited: true))
    #expect(transport.urls.count == Translator.parallel)
    let next = FakeTransport { _ in (reply("dos"), 200) }
    #expect(await Translator(cache: DiskCache(directory: dir), transport: next).translate(["a", "b1"], to: "es").texts == ["a": "um", "b1": "dos"])
    #expect(next.urls.count == 1)
}

@Test func translationRepliesParsed() {
    #expect(Translator.parse(reply("Não &quot;pare&quot; &amp; siga&#39;"), status: 200) == .translated("Não \"pare\" & siga'"))
    #expect(Translator.parse(reply("INVALID TARGET LANGUAGE", status: "\"403\""), status: 200) == .failed)
    #expect(Translator.parse(reply(""), status: 200) == .failed)
    #expect(Translator.parse(Data("<html>".utf8), status: 200) == .failed)
    #expect(Translator.parse(Data(), status: 429) == .limited)
    #expect(Translator.parse(Data(), status: 500) == .failed)
}

@Test func translateOverTheBridge() async throws {
    let transport = FakeTransport { _ in (reply("Jefe"), 200) }
    let handler = BridgeHandler(services: { nil }, actions: BridgeActions(), push: { _ in }, translator: Translator(cache: nil, transport: transport))
    let ask = { (language: String, text: String) async throws -> [String: Any]? in
        let params = try JSONSerialization.data(withJSONObject: ["texts": [text], "language": language])
        return try JSONSerialization.jsonObject(with: try await handler.handle(method: "translate", params: params)) as? [String: Any]
    }
    let done = try await ask("es", "Boss")
    #expect(done?["texts"] as? [String: String] == ["Boss": "Jefe"])
    #expect(done?["limited"] as? Bool == false)
    // A language it doesn't offer and a text MyMemory won't take: nothing is asked.
    #expect(try await ask("xx", "Boss")?["texts"] as? [String: String] == [:])
    #expect(try await ask("es", String(repeating: "é", count: 251))?["texts"] as? [String: String] == [:])
    #expect(transport.urls.count == 1)
}
