import CryptoKit
import Foundation
import Security

protocol CredentialVault {
    func read(_ account: String) throws -> String?
    func write(_ secret: String, account: String) throws
}

struct KeychainCredentialVault: CredentialVault {
    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.petduo.device-credentials.v2",
         kSecAttrAccount as String: account]
    }
    func read(_ account: String) throws -> String? {
        var lookup = query(account)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, let secret = String(data: data, encoding: .utf8) else {
            throw CredentialError.unavailable
        }
        return secret
    }
    func write(_ secret: String, account: String) throws {
        let lookup = query(account)
        let data = Data(secret.utf8)
        var status = SecItemUpdate(lookup as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = lookup
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            item[kSecAttrSynchronizable as String] = false
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw CredentialError.unavailable }
    }
}

enum CredentialError: LocalizedError {
    case unavailable, invalidAddress, invalidRoom
    var errorDescription: String? {
        switch self {
        case .unavailable: return "无法读取或保存设备凭据，请允许钥匙串访问后重试。"
        case .invalidAddress: return "请填写 HTTPS / WSS 服务根地址；本地测试仅允许 localhost。"
        case .invalidRoom: return "新版需要 32 位配对密钥；请重新生成并分享给对方。"
        }
    }
}

struct PairEndpoint {
    let base: URL
    let room: String
    let pet: PetId
    var scope: String {
        SHA256.hash(data: Data("\(base.absoluteString)|\(room)|\(pet.rawValue)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
    init(server: String, room: String, pet: PetId) throws {
        var text = server.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("wss://") { text = "https://" + text.dropFirst(6) }
        if text.hasPrefix("ws://") { text = "http://" + text.dropFirst(5) }
        guard var parts = URLComponents(string: text), let host = parts.host, parts.user == nil,
              parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/",
              parts.scheme == "https" || (parts.scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(host)) else {
            throw CredentialError.invalidAddress
        }
        parts.host = host.lowercased()
        parts.path = ""
        if (parts.scheme == "https" && parts.port == 443) || (parts.scheme == "http" && parts.port == 80) { parts.port = nil }
        guard let base = parts.url else { throw CredentialError.invalidAddress }
        let clean = room.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard clean.range(of: "^[A-F0-9]{32}$", options: .regularExpression) != nil else { throw CredentialError.invalidRoom }
        self.base = base
        self.room = clean
        self.pet = pet
    }
    func url(_ action: String) -> URL {
        base.appendingPathComponent("v2/rooms/\(room)/\(action)")
    }
}
