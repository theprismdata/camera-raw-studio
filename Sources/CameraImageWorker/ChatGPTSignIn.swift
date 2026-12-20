import CryptoKit
import Foundation
import Network
import Security

enum AISignInError: LocalizedError, Equatable {
    case declined
    case timedOut
    case expired
    case planNotAllowed
    case wrongAccount
    case toolMissing
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .declined: localized("로그인을 취소했습니다")
        case .timedOut: localized("로그인 시간이 지났습니다. 다시 시도하세요")
        case .expired: localized("로그인이 만료되었습니다. 다시 로그인하세요")
        case .planNotAllowed: localized("ChatGPT 요금제 사용이 허용되지 않았습니다. 다시 로그인해 허용하세요")
        case .wrongAccount: localized("이전과 다른 계정입니다. '다른 계정으로 로그인'을 누르세요")
        case .toolMissing: localized("Anthropic의 로그인 도구(ant)가 필요합니다. 터미널에서 설치한 뒤 다시 누르세요")
        case .failed(let detail):
            localized("로그인하지 못했습니다") + (detail.isEmpty ? "" : "\n\(detail)")
        }
    }
}

/// 화면에 보여주는 계정 정보. 비밀값이 아니므로 설정 파일에 둡니다.
struct ChatGPTAccount: Codable, Equatable, Sendable {
    var clientID: String
    var subject: String
    var email: String?
    /// 로그인되어 있고 ChatGPT 요금제 사용을 허용한 상태
    var isActive: Bool
}

struct ChatGPTTokens: Codable, Equatable, Sendable {
    var access: String
    var refresh: String
    var id: String
    var expiresAt: Date
}

protocol ChatGPTStore: Sendable {
    func account() -> ChatGPTAccount?
    func save(_ account: ChatGPTAccount)
    func tokens() throws -> ChatGPTTokens
    func save(_ tokens: ChatGPTTokens) throws
    func deleteTokens() throws
    /// 이 Mac을 구분하는 임의의 값. 개인정보가 아닙니다.
    func hostID() -> String
}

/// 토큰은 키체인에, 나머지는 UserDefaults에 둡니다.
struct SystemChatGPTStore: ChatGPTStore {
    private static let keychainAccount = "openAI.signIn"

    func account() -> ChatGPTAccount? {
        UserDefaults.standard.data(forKey: "aiChatGPTAccount")
            .flatMap { try? JSONDecoder().decode(ChatGPTAccount.self, from: $0) }
    }

    func save(_ account: ChatGPTAccount) {
        UserDefaults.standard.set(try? JSONEncoder().encode(account), forKey: "aiChatGPTAccount")
    }

    func tokens() throws -> ChatGPTTokens {
        let text = try AIKeychain.value(account: Self.keychainAccount)
        return try JSONDecoder().decode(ChatGPTTokens.self, from: Data(text.utf8))
    }

    func save(_ tokens: ChatGPTTokens) throws {
        let text = String(decoding: try JSONEncoder().encode(tokens), as: UTF8.self)
        try AIKeychain.save(text, account: Self.keychainAccount, label: "Camera RAW Studio ChatGPT")
    }

    func deleteTokens() throws { try AIKeychain.delete(account: Self.keychainAccount) }

    func hostID() -> String {
        if let saved = UserDefaults.standard.string(forKey: "aiHostID") { return saved }
        let new = "urn:uuid:\(UUID().uuidString.lowercased())"
        UserDefaults.standard.set(new, forKey: "aiHostID")
        return new
    }
}

/// OpenAI의 공식 "Sign in with ChatGPT" (오픈소스·로컬 앱용 요금제 사용 흐름).
/// https://developers.openai.com/siwc/token-sharing-open-source
actor ChatGPTSignIn {
    static let shared = ChatGPTSignIn()
    static let usagePage = URL(string: "https://chatgpt.com/settings/usage")!

    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, Int)

    private static let issuer = "https://auth.openai.com"
    private static let resource = "https://api.openai.com/v1"
    private static let planScope = "chatgpt.tokens.use.direct"
    private static let callbackPath = "/auth/callback"

    private let store: any ChatGPTStore
    private let fetch: Fetch
    private var cached: ChatGPTTokens?
    private var refreshing: Task<ChatGPTTokens, any Error>?

    init(store: any ChatGPTStore = SystemChatGPTStore(), fetch: @escaping Fetch = AIEditService.fetch) {
        self.store = store
        self.fetch = fetch
    }

    // MARK: - Sign in

    @discardableResult
    func signIn(asNewAccount: Bool, openBrowser: @Sendable (URL) async -> Void) async throws -> ChatGPTAccount {
        let saved = asNewAccount ? nil : store.account()
        let state = Self.randomToken(), nonce = Self.randomToken(), verifier = Self.randomToken()
        let server = try OAuthCallbackServer(path: Self.callbackPath, state: state)
        defer { server.stop() }
        let redirect = "http://127.0.0.1:\(try await server.start())\(Self.callbackPath)"

        var query = [
            "client_id": saved?.clientID ?? "dynamic_agent_client",
            "ext_agent_host_id": store.hostID(),
            "response_type": "code",
            "redirect_uri": redirect,
            "scope": "openid profile email offline_access resource.invoke \(Self.planScope)",
            "resource": Self.resource,
            "state": state,
            "nonce": nonce,
            "code_challenge_method": "S256",
            "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).base64URL,
        ]
        if let saved {
            query["login_hint"] = saved.email
            // 지난번에 요금제 사용을 거절했다면 다시 물어보게 합니다.
            if !saved.isActive { query["prompt"] = "consent" }
        } else {
            query["agent_name_hint"] = "Camera RAW Studio"
        }
        await openBrowser(URL(string: "\(Self.issuer)/api/accounts/authorize?\(Self.form(query))")!)

        let callback = try await server.callback()
        if let error = callback["error"] {
            throw error == "access_denied"
                ? AISignInError.declined : .failed(callback["error_description"] ?? error)
        }
        guard let code = callback["code"], let clientID = callback["client_id"] ?? saved?.clientID,
              saved == nil || clientID == saved?.clientID
        else { throw AISignInError.failed("") }

        let response = try await token([
            "grant_type": "authorization_code", "client_id": clientID, "code": code,
            "code_verifier": verifier, "redirect_uri": redirect, "resource": Self.resource,
        ])
        guard let idToken = response.id_token, let refresh = response.refresh_token else {
            throw AISignInError.failed("")
        }
        let identity = try await verify(idToken, clientID: clientID, nonce: nonce)
        if let saved, saved.subject != identity.sub { throw AISignInError.wrongAccount }

        var account = ChatGPTAccount(
            clientID: clientID, subject: identity.sub, email: identity.email, isActive: false
        )
        guard (response.scope ?? "").split(separator: " ").contains(Substring(Self.planScope)) else {
            store.save(account)
            throw AISignInError.planNotAllowed
        }
        let tokens = ChatGPTTokens(
            access: response.access_token, refresh: refresh, id: idToken, expiresAt: response.expiry
        )
        try store.save(tokens)
        cached = tokens
        account.isActive = true
        store.save(account)
        return account
    }

    // MARK: - Tokens

    /// 만료가 가까우면 갱신합니다. 갱신 토큰은 한 번만 쓸 수 있어 동시에 두 번 갱신하지 않습니다.
    func accessToken() async throws -> String {
        guard let account = store.account(), account.isActive else { throw AISignInError.expired }
        if let refreshing { return try await refreshing.value.access }
        let tokens = try cached ?? store.tokens()
        cached = tokens
        if tokens.expiresAt.timeIntervalSinceNow > 300 { return tokens.access }

        let task = Task { try await refresh(tokens, account: account) }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value.access
    }

    private func refresh(_ tokens: ChatGPTTokens, account: ChatGPTAccount) async throws -> ChatGPTTokens {
        do {
            let response = try await token([
                "grant_type": "refresh_token", "client_id": account.clientID,
                "refresh_token": tokens.refresh, "resource": Self.resource,
            ])
            let new = ChatGPTTokens(
                access: response.access_token, refresh: response.refresh_token ?? tokens.refresh,
                id: tokens.id, expiresAt: response.expiry
            )
            cached = new
            try store.save(new)
            return new
        } catch AISignInError.expired {
            forget(account)
            throw AISignInError.expired
        }
    }

    /// 서버의 로그인도 끊습니다. 끊었는지 확인하지 못하면 false를 돌려줍니다.
    func signOut() async -> Bool {
        guard let account = store.account() else { return true }
        var revoked = false
        if let tokens = try? cached ?? store.tokens() {
            let request = Self.post("\(Self.issuer)/api/accounts/oauth/revoke", [
                "token": tokens.refresh, "token_type_hint": "refresh_token", "client_id": account.clientID,
            ])
            revoked = (try? await fetch(request))?.1 == 200
        }
        forget(account)
        return revoked
    }

    private func forget(_ account: ChatGPTAccount) {
        cached = nil
        try? store.deleteTokens()
        var account = account
        account.isActive = false
        store.save(account)
    }

    private struct TokenResponse: Decodable {
        let access_token: String
        let refresh_token: String?
        let id_token: String?
        let scope: String?
        let expires_in: Double?

        var expiry: Date { Date(timeIntervalSinceNow: expires_in ?? 3600) }
    }

    private func token(_ fields: [String: String]) async throws -> TokenResponse {
        let (data, status) = try await fetch(Self.post("\(Self.issuer)/api/accounts/oauth/token", fields))
        guard status != 200 else {
            guard let response = try? JSONDecoder().decode(TokenResponse.self, from: data) else {
                throw AISignInError.failed("")
            }
            return response
        }
        let root = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let nested = root["error"] as? [String: Any]
        let code = root["error"] as? String ?? nested?["code"] as? String ?? ""
        let terminal = [
            "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
            "refresh_token_invalidated", "refresh_token_reused",
        ]
        if fields["grant_type"] == "refresh_token", terminal.contains(code) { throw AISignInError.expired }
        let detail = root["error_description"] as? String ?? nested?["message"] as? String ?? code
        throw AISignInError.failed("\(status) \(detail.prefix(300))")
    }

    // MARK: - ID token

    private struct Identity: Decodable {
        let iss: String
        let sub: String
        let exp: Double
        let nonce: String?
        let email: String?
        let aud: Audience

        struct Audience: Decodable {
            let values: [String]
            init(from decoder: any Decoder) throws {
                let container = try decoder.singleValueContainer()
                values = try (try? container.decode([String].self)) ?? [container.decode(String.self)]
            }
        }
    }

    private func verify(_ token: String, clientID: String, nonce: String) async throws -> Identity {
        struct Header: Decodable { let alg: String; let kid: String? }
        struct Keys: Decodable {
            struct Key: Decodable { let kty: String; let kid: String?; let n: String?; let e: String? }
            let keys: [Key]
        }
        let invalid = AISignInError.failed("ID token")
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let headerData = Data(base64URL: parts[0]),
              let payload = Data(base64URL: parts[1]), let signature = Data(base64URL: parts[2]),
              let header = try? JSONDecoder().decode(Header.self, from: headerData), header.alg == "RS256",
              let identity = try? JSONDecoder().decode(Identity.self, from: payload)
        else { throw invalid }

        let (data, _) = try await fetch(URLRequest(url: URL(string: "\(Self.issuer)/.well-known/jwks.json")!))
        guard let key = try? JSONDecoder().decode(Keys.self, from: data).keys
            .first(where: { $0.kty == "RSA" && $0.kid == header.kid }),
              let modulus = key.n.flatMap(Data.init(base64URL:)), let exponent = key.e.flatMap(Data.init(base64URL:)),
              let publicKey = SecKeyCreateWithData(
                  Self.der(0x30, Self.derInteger(modulus) + Self.derInteger(exponent)) as CFData,
                  [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil
              ),
              SecKeyVerifySignature(
                  publicKey, .rsaSignatureMessagePKCS1v15SHA256,
                  Data("\(parts[0]).\(parts[1])".utf8) as CFData, signature as CFData, nil
              ),
              identity.iss == Self.issuer, identity.aud.values.contains(clientID),
              identity.exp > Date().timeIntervalSince1970, identity.nonce == nonce
        else { throw invalid }
        return identity
    }

    private static func derInteger(_ value: Data) -> Data {
        let trimmed = Data(value.drop { $0 == 0 })
        return der(0x02, (trimmed.first ?? 0) >= 0x80 ? Data([0]) + trimmed : trimmed)
    }

    private static func der(_ tag: UInt8, _ content: Data) -> Data {
        var length: [UInt8] = []
        var count = content.count
        while count > 0 { length.insert(UInt8(count & 0xFF), at: 0); count >>= 8 }
        let prefix = content.count < 0x80 ? [UInt8(content.count)] : [0x80 | UInt8(length.count)] + length
        return Data([tag] + prefix) + content
    }

    // MARK: - Helpers

    private static func randomToken() -> String {
        Data(SymmetricKey(size: .bits256).withUnsafeBytes { Array($0) }).base64URL
    }

    private static func form(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&")
    }

    private static func post(_ url: String, _ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(form(fields).utf8)
        return request
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL text: String) {
        let base = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: base + String(repeating: "=", count: (4 - base.count % 4) % 4))
    }
}

/// 로그인을 마친 브라우저가 돌아오는 주소. 이 Mac 안(127.0.0.1)에서만 접속할 수 있습니다.
/// 상태는 모두 `queue`에서만 다룹니다.
private final class OAuthCallbackServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ai.sign-in.callback")
    private let listener: NWListener
    private let path: String
    private let state: String
    private let results: AsyncThrowingStream<[String: String], any Error>
    private let finish: AsyncThrowingStream<[String: String], any Error>.Continuation

    init(path: String, state: String) throws {
        self.path = path
        self.state = state
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        (results, finish) = AsyncThrowingStream.makeStream()
    }

    func start() async throws -> UInt16 {
        let (ports, ready) = AsyncThrowingStream<UInt16, any Error>.makeStream()
        listener.stateUpdateHandler = { [listener] state in
            switch state {
            case .ready: ready.yield(listener.port?.rawValue ?? 0)
            case .failed(let error): ready.finish(throwing: error)
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            connection.start(queue: queue)
            receive(connection, Data())
        }
        listener.start(queue: queue)
        for try await port in ports { return port }
        throw CancellationError()
    }

    func callback() async throws -> [String: String] {
        queue.asyncAfter(deadline: .now() + 300) { [finish] in finish.finish(throwing: AISignInError.timedOut) }
        for try await result in results { return result }
        throw CancellationError()
    }

    func stop() {
        // 안내 페이지가 브라우저에 전달된 뒤에 닫히도록 새 접속만 막습니다.
        listener.cancel()
        finish.finish()
    }

    private func receive(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isDone, error in
            guard let self else { return connection.cancel() }
            let buffer = buffer + (data ?? Data())
            if let end = buffer.range(of: Data("\r\n".utf8)) {
                respond(connection, requestLine: String(decoding: buffer[..<end.lowerBound], as: UTF8.self))
            } else if isDone || error != nil || buffer.count > 16_384 {
                connection.cancel()
            } else {
                receive(connection, buffer)
            }
        }
    }

    private func respond(_ connection: NWConnection, requestLine: String) {
        let parts = requestLine.split(separator: " ")
        let components = parts.count > 1 && parts[0] == "GET"
            ? URLComponents(string: "http://127.0.0.1\(parts[1])") : nil
        let query = Dictionary(
            (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first }
        )
        // 다른 프로그램이 보낸 요청은 무시하고 진짜 응답을 계속 기다립니다.
        let isValid = components?.path == path && query["state"] == state
        let text = isValid ? localized("이 창을 닫고 Camera RAW Studio로 돌아가세요") : "Not found"
        let body = Data("<!doctype html><meta charset=utf-8><title>Camera RAW Studio</title><p style='font:18px system-ui;margin:20vh auto;text-align:center'>\(text)</p>".utf8)
        let head = "HTTP/1.1 \(isValid ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(body.count)\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { [finish] _ in
            connection.cancel()
            if isValid { finish.yield(query) }
        })
    }
}
