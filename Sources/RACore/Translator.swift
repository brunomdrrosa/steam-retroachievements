import Foundation

/// Achievement texts in the user's language: RetroAchievements only has them in English. The translations are MyMemory's, a public
/// API that needs no key. It's free up to a number of characters a day, so every translation is kept for good.
public actor Translator {
    static let api = "https://api.mymemory.translated.net/get"
    /// The languages the Settings dialog offers (steam/inject.js), as MyMemory names them.
    static let languages: Set<String> = ["pt-BR", "es"]
    /// MyMemory takes no longer text than this; one that is stays in English.
    static let maxBytes = 500
    static let parallel = 4

    /// `limited`: today's free characters are used up, and the texts left out stay in English.
    struct Result: Encodable, Equatable, Sendable { var texts: [String: String] = [:]; var limited = false }

    let transport: HTTPTransport
    let cache: DiskCache?
    private var known: [String: [String: String]] = [:]

    public init(cache: DiskCache?, transport: HTTPTransport = URLSessionTransport()) { self.cache = cache; self.transport = transport }

    /// English text → translation. A text that couldn't be translated is left out. `email` raises MyMemory's daily limit.
    func translate(_ texts: [String], to language: String, email: String? = nil) async -> Result {
        guard Self.languages.contains(language) else { return Result() }
        let key = "translations-\(language)"
        if known[language] == nil { known[language] = cache?.get(key, as: [String: String].self)?.value ?? [:] }
        let wanted = Set(texts), missing = wanted.filter { known[language]?[$0] == nil && !$0.isEmpty && $0.utf8.count <= Self.maxBytes }.sorted()
        var limited = false
        for start in stride(from: 0, to: missing.count, by: Self.parallel) where !limited {
            let transport = transport
            let replies = await withTaskGroup(of: (String, Reply).self) { group in
                for text in missing[start..<min(start + Self.parallel, missing.count)] {
                    group.addTask { (text, await Self.ask(text, language, email, transport)) }
                }
                return await group.reduce(into: []) { $0.append($1) }
            }
            for (text, reply) in replies {
                switch reply {
                case .translated(let t): known[language, default: [:]][text] = t
                case .limited: limited = true
                case .failed: break
                }
            }
        }
        let all = known[language] ?? [:]
        if missing.contains(where: { all[$0] != nil }) { cache?.put(key, all) }
        return Result(texts: all.filter { wanted.contains($0.key) }, limited: limited)
    }

    enum Reply: Equatable { case translated(String), limited, failed }

    private static func ask(_ text: String, _ language: String, _ email: String?, _ transport: HTTPTransport) async -> Reply {
        var params = ["q": text, "langpair": "en|\(language)"]
        if let email, !email.isEmpty { params["de"] = email }
        guard let (data, status) = try? await transport.get(RAClient.url(base: api, params: params)) else { return .failed }
        return parse(data, status: status)
    }

    /// Errors come with HTTP 200 too, their message in the translation's place and the real status, a number or a string, in the body.
    static func parse(_ data: Data, status: Int) -> Reply {
        if status == 429 { return .limited }
        guard status == 200, let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .failed }
        let inner = (body["responseStatus"] as? Int) ?? (body["responseStatus"] as? String).flatMap { Int($0) }
        let text = ((body["responseData"] as? [String: Any])?["translatedText"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if inner == 429 || text.hasPrefix("MYMEMORY WARNING") { return .limited }
        guard inner == 200, !text.isEmpty else { return .failed }
        return .translated(unescaped(text))
    }

    /// Some of MyMemory's translations carry HTML entities.
    private static func unescaped(_ s: String) -> String {
        [("&#39;", "'"), ("&#10;", " "), ("&quot;", "\""), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")]
            .reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}
