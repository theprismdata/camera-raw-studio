import Foundation
import Security
import Testing
@testable import CameraImageWorker

private final class MemoryStore: ChatGPTStore, @unchecked Sendable {
    private let lock = NSLock()
    private var savedAccount: ChatGPTAccount?
    private var savedTokens: ChatGPTTokens?

    func account() -> ChatGPTAccount? { lock.withLock { savedAccount } }
    func save(_ account: ChatGPTAccount) { lock.withLock { savedAccount = account } }
    func tokens() throws -> ChatGPTTokens {
        try lock.withLock { try savedTokens ?? { throw AISignInError.expired }() }
    }
    func save(_ tokens: ChatGPTTokens) { lock.withLock { savedTokens = tokens } }
    func deleteTokens() { lock.withLock { savedTokens = nil } }
    func hostID() -> String { "urn:uuid:test" }
}

/// OpenAI 로그인 서버 역할. 브라우저가 연 주소의 값을 기억했다가 진짜처럼 서명한 토큰을 줍니다.
private final class FakeOpenAI: @unchecked Sendable {
    private let lock = NSLock()
    private let key: SecKey
    private var query: [String: String] = [:]
    private var log: [[String: String]] = []
    var scope = "openid email offline_access resource.invoke chatgpt.tokens.use.direct"
    var subject = "user-1"
    var tamperedNonce: String?
    var lifetime = 3600
    var refreshError: String?

    init() throws {
        key = try #require(SecKeyCreateRandomKey(
            [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil
        ))
    }

    var requests: [[String: String]] { lock.withLock { log } }
    var authorization: [String: String] { lock.withLock { query } }

    private static func fields(_ text: String) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (URLComponents(string: "http://x/?\(text)")?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    /// 브라우저에서 승인한 것처럼 로컬 주소로 돌아옵니다.
    func approve(_ url: URL, callback: [String: String] = ["code": "code-1", "client_id": "oaiapp_1"]) async {
        let query = Self.fields(url.query(percentEncoded: true) ?? "")
        lock.withLock { self.query = query }
        let redirect = query["redirect_uri"] ?? ""
        // 먼저 가짜 요청을 보내도 무시되어야 합니다.
        _ = try? await URLSession.shared.data(from: URL(string: "\(redirect)?code=evil&client_id=evil&state=wrong")!)
        var components = URLComponents(string: redirect)!
        components.queryItems = (callback.merging(["state": query["state"] ?? ""]) { $1 }).map { .init(name: $0.key, value: $0.value) }
        let url = components.url!
        Task { _ = try? await URLSession.shared.data(from: url) }
    }

    func fetch(_ request: URLRequest) throws -> (Data, Int) {
        let path = request.url?.path ?? ""
        #expect(request.url?.host() == "auth.openai.com")
        if path.hasSuffix("jwks.json") { return (try jwks(), 200) }
        let fields = Self.fields(String(decoding: request.httpBody ?? Data(), as: UTF8.self))
        lock.withLock { log.append(fields) }
        if path.hasSuffix("revoke") { return (Data(), 200) }
        if fields["grant_type"] == "refresh_token", let refreshError {
            return (Data(#"{"error":"\#(refreshError)"}"#.utf8), 400)
        }
        let count = requests.count
        return (try JSONSerialization.data(withJSONObject: [
            "access_token": "access-\(count)", "refresh_token": "refresh-\(count)",
            "id_token": try idToken(), "scope": scope, "expires_in": lifetime,
        ]), 200)
    }

    private func jwks() throws -> Data {
        // PKCS#1 DER: SEQUENCE { INTEGER n, INTEGER e }. 2048비트 키의 배치는 항상 같습니다.
        let der = try #require(SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil)) as Data
        let modulus = der[9..<(9 + 256)], exponent = der.suffix(3)
        return try JSONSerialization.data(withJSONObject: ["keys": [
            ["kty": "RSA", "kid": "k1", "n": Data(modulus).base64URL, "e": Data(exponent).base64URL],
        ]])
    }

    private func idToken() throws -> String {
        let header = try JSONSerialization.data(withJSONObject: ["alg": "RS256", "kid": "k1"]).base64URL
        let payload = try JSONSerialization.data(withJSONObject: [
            "iss": "https://auth.openai.com", "aud": "oaiapp_1", "sub": subject, "email": "me@example.com",
            "exp": Date().timeIntervalSince1970 + 600, "nonce": tamperedNonce ?? authorization["nonce"] ?? "",
        ] as [String: Any]).base64URL
        let signature = try #require(SecKeyCreateSignature(
            key, .rsaSignatureMessagePKCS1v15SHA256, Data("\(header).\(payload)".utf8) as CFData, nil
        )) as Data
        return "\(header).\(payload).\(signature.base64URL)"
    }
}

@Test("ChatGPT 로그인: 승인, 토큰 검증, 갱신, 로그아웃")
func chatGPTSignInFlow() async throws {
    let server = try FakeOpenAI(), store = MemoryStore()
    server.lifetime = 60
    let signIn = ChatGPTSignIn(store: store) { try server.fetch($0) }
    let account = try await signIn.signIn(asNewAccount: false) { await server.approve($0) }
    #expect(account == ChatGPTAccount(clientID: "oaiapp_1", subject: "user-1", email: "me@example.com", isActive: true))

    let query = server.authorization
    #expect(query["client_id"] == "dynamic_agent_client")
    #expect(query["redirect_uri"]?.hasPrefix("http://127.0.0.1:") == true)
    let exchange = try #require(server.requests.first)
    #expect(exchange["code"] == "code-1")
    #expect(exchange["client_id"] == "oaiapp_1")
    #expect(exchange["redirect_uri"] == query["redirect_uri"])
    #expect(exchange["code_verifier"] != query["code_challenge"])

    // 만료가 가까우면 갱신하고, 동시에 불러도 한 번만 갱신합니다.
    server.lifetime = 3600
    async let first = signIn.accessToken()
    async let second = signIn.accessToken()
    let tokens = try await [first, second]
    #expect(tokens == ["access-2", "access-2"])
    #expect(server.requests.count == 2)
    #expect(server.requests[1]["refresh_token"] == "refresh-1")
    #expect(try store.tokens().refresh == "refresh-2")

    #expect(await signIn.signOut())
    #expect(server.requests.last?["token"] == "refresh-2")
    #expect(store.account()?.isActive == false)
    await #expect(throws: AISignInError.expired) { try await signIn.accessToken() }

    // 다시 로그인하면 발급받은 ID를 쓰고, 다른 계정이면 거부합니다.
    server.subject = "user-2"
    await #expect(throws: AISignInError.wrongAccount) {
        try await signIn.signIn(asNewAccount: false) { await server.approve($0, callback: ["code": "c"]) }
    }
    #expect(server.authorization["client_id"] == "oaiapp_1")
    #expect(server.authorization["agent_name_hint"] == nil)
}

@Test("ChatGPT 로그인: 거절, 권한 부족, 위조된 토큰, 만료")
func chatGPTSignInFailures() async throws {
    let server = try FakeOpenAI(), store = MemoryStore()
    let signIn = ChatGPTSignIn(store: store) { try server.fetch($0) }
    await #expect(throws: AISignInError.declined) {
        try await signIn.signIn(asNewAccount: false) { await server.approve($0, callback: ["error": "access_denied"]) }
    }
    server.tamperedNonce = "other"
    await #expect(throws: AISignInError.failed("ID token")) {
        try await signIn.signIn(asNewAccount: false) { await server.approve($0) }
    }
    #expect(store.account() == nil)
    server.tamperedNonce = nil
    server.scope = "openid email"
    await #expect(throws: AISignInError.planNotAllowed) {
        try await signIn.signIn(asNewAccount: false) { await server.approve($0) }
    }
    #expect(store.account()?.isActive == false)

    server.scope += " chatgpt.tokens.use.direct"
    server.lifetime = 1
    try await signIn.signIn(asNewAccount: false) { await server.approve($0) }
    server.refreshError = "invalid_grant"
    await #expect(throws: AISignInError.expired) { try await signIn.accessToken() }
    #expect(store.account()?.isActive == false)
}

@Test("로그인으로 보내는 요청은 토큰 헤더와 스트리밍 규칙을 따른다")
func signInRequestShapes() throws {
    let edit = AIEditRequest(prompt: "a", jpeg: Data([1]), settings: .defaultSettings)
    let gpt = try AIEditService(provider: .openAI, apiKey: "t", usesSignIn: true).urlRequest(for: edit, model: "m")
    let body = try #require(JSONSerialization.jsonObject(with: gpt.httpBody ?? Data()) as? [String: Any])
    #expect(gpt.value(forHTTPHeaderField: "Authorization") == "Bearer t")
    #expect(body["stream"] as? Bool == true)
    #expect(body["store"] as? Bool == false)
    #expect(body["max_output_tokens"] == nil)

    let claude = try AIEditService(provider: .claude, apiKey: "t", usesSignIn: true)
        .urlRequest(for: edit, model: "claude-opus-5-5")
    #expect(claude.value(forHTTPHeaderField: "Authorization") == "Bearer t")
    #expect(claude.value(forHTTPHeaderField: "x-api-key") == nil)
    let beta = claude.value(forHTTPHeaderField: "anthropic-beta") ?? ""
    #expect(beta.contains("oauth-2025-04-20") && beta.contains("server-side-fallback-2026-07-01"))
}

@Test("ChatGPT 스트리밍 응답에서 답과 오류를 읽는다")
func chatGPTStreamParses() throws {
    let item = #"{"type":"message","content":[{"type":"output_text","text":"{\"message\":\"줄\#u{2028}바꿈\",\"reset\":false,\"changes\":[]}"}]}"#
    let stream = "event: x\r\ndata: {\"type\":\"response.output_item.done\",\"item\":\(item)}\r\n\r\n"
        + "data: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"output\":[]}}\r\n\r\n"
    let data = try AIEditService.completedResponse(fromStream: Data(stream.utf8))
    #expect(try AIEditService.plan(from: data, provider: .openAI).message == "줄\u{2028}바꿈")

    #expect(throws: AIEditError.truncated) { try AIEditService.completedResponse(fromStream: Data("data: {}\n".utf8)) }
    let limit = #"data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"limit"}}}"#
    #expect(throws: AIEditError.rateLimited("limit")) { try AIEditService.completedResponse(fromStream: Data(limit.utf8)) }

    let models = #"{"models":[{"slug":"b","visibility":"list"},{"slug":"hidden","visibility":"hide"},{"slug":"a","visibility":"list"},{"slug":"t","visibility":"list","input_modalities":["text"]}]}"#
    #expect(AIEditService.modelNames(from: Data(models.utf8), provider: .openAI) == ["b", "a"])
}

@Test("Claude 로그인 도구는 앱 전용 폴더만 쓰고 다른 Anthropic 설정을 물려받지 않는다")
func claudeToolIsIsolated() {
    let environment = ClaudeSignIn.environment(from: [
        "PATH": "/bin", "ANTHROPIC_API_KEY": "secret", "ANTHROPIC_PROFILE": "work", "ANTHROPIC_BASE_URL": "http://x",
    ])
    #expect(environment.keys.sorted() == ["ANTHROPIC_CONFIG_DIR", "PATH"])
    #expect(environment["ANTHROPIC_CONFIG_DIR"]?.contains("Application Support") == true)
    #expect(ClaudeSignIn.accountName(inStatus: "Credentials\n  Logged in to My Org as a@b.c\n") == "My Org (a@b.c)")
    #expect(ClaudeSignIn.accountName(inStatus: "not configured") == nil)
}
