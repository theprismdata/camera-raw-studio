import Foundation
import Security

/// 회사별 API 키와 로그인 토큰을 macOS 키체인에 보관합니다.
enum AIKeychain {
    private static func query(_ account: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "\(Bundle.main.bundleIdentifier ?? "CameraImageWorker").ai",
            kSecAttrAccount: account,
        ]
    }

    /// 키 내용을 읽지 않고 저장 여부만 확인하므로 키체인 허용 창이 뜨지 않습니다.
    static func hasKey(for provider: AIProvider) -> Bool {
        #if DEBUG
        if AIEditService.mockPort != nil { return true }
        #endif
        return SecItemCopyMatching(query(provider.rawValue) as CFDictionary, nil) == errSecSuccess
    }

    static func key(for provider: AIProvider) throws -> String {
        #if DEBUG
        // 모의 서버로 시험할 때는 실제 키를 읽지 않습니다.
        if AIEditService.mockPort != nil { return "mock" }
        #endif
        return try value(account: provider.rawValue)
    }

    static func save(_ key: String, for provider: AIProvider) throws {
        try save(key, account: provider.rawValue, label: "Camera RAW Studio \(provider.title) API")
    }

    static func delete(for provider: AIProvider) throws {
        try delete(account: provider.rawValue)
    }

    static func value(account: String) throws -> String {
        var request = query(account)
        request[kSecReturnData] = true
        var result: CFTypeRef?
        try check(SecItemCopyMatching(request as CFDictionary, &result))
        return (result as? Data).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    static func save(_ value: String, account: String, label: String) throws {
        try delete(account: account)
        var item = query(account)
        item[kSecValueData] = Data(value.utf8)
        item[kSecAttrLabel] = label
        try check(SecItemAdd(item as CFDictionary, nil))
    }

    static func delete(account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private static func check(_ status: OSStatus) throws {
        guard status != errSecSuccess else { return }
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
            NSLocalizedDescriptionKey: SecCopyErrorMessageString(status, nil) as String? ?? "Keychain \(status)"
        ])
    }
}
