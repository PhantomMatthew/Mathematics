import Foundation
import Security

/// Keychain token 存储（生产实现）。
///
/// - 整个 StoredTokens 存为单条 item（account=stored-tokens）：一次 SecItem
///   写完成 access+refresh 原子更新，避免刷新轮换窗口内两条 item 不一致
///   （access 已换、refresh 还是旧的 → 下次 refresh 被拒）
/// - 读取兼容旧版双条目格式（access-token / refresh-token 两条 item）：
///   读到旧格式即迁移为单条目并删除旧条目
/// - kSecAttrAccessibleAfterFirstUnlock：首次解锁后可访问，
///   兼顾后台同步（BGTaskScheduler）与设备锁定期的数据保护
/// - 每条 item 的 value 是 JSON（单条目为 StoredTokens 全量字段）
///
/// 注意：Keychain 在 App 卸载后仍保留；登出/换号必须显式 clear()。
public final class KeychainTokenStore: TokenStore, @unchecked Sendable {

    public enum KeychainError: Error, Equatable {
        case unexpectedStatus(OSStatus)
        case corruptedItem
    }

    /// 旧版单条 token（access 或 refresh），仅用于迁移读取
    struct LegacyEntry: Codable {
        var token: String
        var expiresAt: Date
        enum CodingKeys: String, CodingKey {
            case token
            case expiresAt = "expires_at"
        }
    }

    /// 单条目 JSON 载荷（与 StoredTokens 同构，显式 snake_case 键）
    struct CombinedEntry: Codable {
        var accessToken: String
        var accessTokenExpiresAt: Date
        var refreshToken: String
        var refreshTokenExpiresAt: Date
        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case accessTokenExpiresAt = "access_token_expires_at"
            case refreshToken = "refresh_token"
            case refreshTokenExpiresAt = "refresh_token_expires_at"
        }

        init(_ tokens: StoredTokens) {
            accessToken = tokens.accessToken
            accessTokenExpiresAt = tokens.accessTokenExpiresAt
            refreshToken = tokens.refreshToken
            refreshTokenExpiresAt = tokens.refreshTokenExpiresAt
        }

        var tokens: StoredTokens {
            StoredTokens(
                accessToken: accessToken,
                accessTokenExpiresAt: accessTokenExpiresAt,
                refreshToken: refreshToken,
                refreshTokenExpiresAt: refreshTokenExpiresAt
            )
        }
    }

    /// StoredTokens JSON 编解码（日期用 ISO8601，可读且与 ISODate 约定一致）
    static func encodeCombined(_ tokens: StoredTokens) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(CombinedEntry(tokens))
    }

    static func decodeCombined(_ data: Data) -> StoredTokens? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(CombinedEntry.self, from: data).tokens
    }

    /// 旧版双条目 JSON → StoredTokens（迁移用）。
    /// 旧版写入用 JSONEncoder 默认策略（Date 编码为 1970 起秒数），解码必须同策略。
    static func decodeLegacy(access: Data, refresh: Data) -> StoredTokens? {
        guard let accessEntry = try? JSONDecoder().decode(LegacyEntry.self, from: access),
              let refreshEntry = try? JSONDecoder().decode(LegacyEntry.self, from: refresh) else {
            return nil
        }
        return StoredTokens(
            accessToken: accessEntry.token,
            accessTokenExpiresAt: accessEntry.expiresAt,
            refreshToken: refreshEntry.token,
            refreshTokenExpiresAt: refreshEntry.expiresAt
        )
    }

    private let service: String
    private let legacyServices: [String]
    private let combinedAccount: String
    /// 旧版双条目 account（迁移读取用）
    private let accessAccount: String
    private let refreshAccount: String

    /// - Parameters:
    ///   - service: Keychain service 名，默认用 bundle id 隔离
    public init(
        service: String = Bundle.main.bundleIdentifier ?? "com.exercitare.tokens",
        legacyServices: [String] = [],
        combinedAccount: String = "stored-tokens",
        accessAccount: String = "access-token",
        refreshAccount: String = "refresh-token"
    ) {
        self.service = service
        self.legacyServices = legacyServices
        self.combinedAccount = combinedAccount
        self.accessAccount = accessAccount
        self.refreshAccount = refreshAccount
    }

    public func load() throws -> StoredTokens? {
        // 新格式优先
        if let data = try loadData(account: combinedAccount) {
            guard let tokens = Self.decodeCombined(data) else {
                throw KeychainError.corruptedItem
            }
            return tokens
        }
        // 旧版双条目迁移：读出 → 原子写单条目 → 删旧条目
        if let accessData = try loadData(account: accessAccount),
           let refreshData = try loadData(account: refreshAccount) {
            guard let tokens = Self.decodeLegacy(access: accessData, refresh: refreshData) else {
                throw KeychainError.corruptedItem
            }
            try? saveData(Self.encodeCombined(tokens), account: combinedAccount)
            try? deleteEntry(account: accessAccount)
            try? deleteEntry(account: refreshAccount)
            return tokens
        }
        for legacyService in legacyServices {
            if let data = try loadData(account: combinedAccount, service: legacyService) {
                guard let tokens = Self.decodeCombined(data) else { throw KeychainError.corruptedItem }
                try save(tokens)
                try? deleteEntry(account: combinedAccount, service: legacyService)
                return tokens
            }
            if let accessData = try loadData(account: accessAccount, service: legacyService),
               let refreshData = try loadData(account: refreshAccount, service: legacyService),
               let tokens = Self.decodeLegacy(access: accessData, refresh: refreshData) {
                try save(tokens)
                try? deleteEntry(account: accessAccount, service: legacyService)
                try? deleteEntry(account: refreshAccount, service: legacyService)
                return tokens
            }
        }
        return nil
    }

    public func save(_ tokens: StoredTokens) throws {
        // 单条目原子写（SecItemUpdate/Add 整体替换 value）
        try saveData(Self.encodeCombined(tokens), account: combinedAccount)
    }

    public func clear() throws {
        try deleteEntry(account: combinedAccount)
        // 旧版条目一并清掉（卸载残留/迁移中断场景）
        try deleteEntry(account: accessAccount)
        try deleteEntry(account: refreshAccount)
        for legacyService in legacyServices {
            try? deleteEntry(account: combinedAccount, service: legacyService)
            try? deleteEntry(account: accessAccount, service: legacyService)
            try? deleteEntry(account: refreshAccount, service: legacyService)
        }
    }

    // MARK: - SecItem 封装

    private func baseQuery(account: String, service: String? = nil) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service ?? self.service,
            kSecAttrAccount as String: account,
        ]
    }

    private func loadData(account: String, service: String? = nil) throws -> Data? {
        var query = baseQuery(account: account, service: service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecItemNotFound:
            return nil
        case errSecSuccess:
            guard let data = item as? Data else {
                throw KeychainError.corruptedItem
            }
            return data
        default:
            throw KeychainError.unexpectedStatus(status)
        }
    }

    private func saveData(_ data: Data, account: String) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            // 首次解锁后可访问：后台刷新任务（锁屏时）也能读写 token
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let status = SecItemUpdate(baseQuery(account: account) as CFDictionary,
                                   attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = baseQuery(account: account)
            addQuery.merge(attributes) { _, new in new }
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError.unexpectedStatus(addStatus)
            }
        } else if status != errSecSuccess {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    private func deleteEntry(account: String, service: String? = nil) throws {
        let status = SecItemDelete(baseQuery(account: account, service: service) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }
}
