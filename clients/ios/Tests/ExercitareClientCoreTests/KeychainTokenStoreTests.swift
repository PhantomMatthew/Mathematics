import Foundation
import Security
import Testing
@testable import ExercitareClientCore

/// KeychainTokenStore 用例：
/// - 编解码纯函数：单条目 JSON 往返 + 旧版双条目 JSON 迁移解码
/// - 真 Keychain 往返（单条目原子写）+ 旧格式自动迁移（串行，service 每次随机隔离）
@Suite(.serialized)
struct KeychainTokenStoreTests {

    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeTokens() -> StoredTokens {
        StoredTokens(
            accessToken: "access-\(UUID().uuidString)",
            accessTokenExpiresAt: Self.now.addingTimeInterval(3600),
            refreshToken: "refresh-\(UUID().uuidString)",
            refreshTokenExpiresAt: Self.now.addingTimeInterval(2_592_000)
        )
    }

    private func makeStore() -> (KeychainTokenStore, String) {
        let service = "com.exercitare.tests.\(UUID().uuidString)"
        return (KeychainTokenStore(service: service), service)
    }

    @Test("单条目编解码往返（含 ISO8601 日期）")
    func combinedCodecRoundTrip() throws {
        let tokens = makeTokens()
        let data = try KeychainTokenStore.encodeCombined(tokens)
        let decoded = try #require(KeychainTokenStore.decodeCombined(data))
        #expect(decoded == tokens)
    }

    @Test("旧版双条目 JSON → StoredTokens（默认日期策略，与旧写入一致）")
    func legacyCodecDecodes() throws {
        let tokens = makeTokens()
        // 旧版写入路径：JSONEncoder 默认策略（Date 编码为 1970 起秒数）
        struct OldEntry: Encodable {
            let token: String
            let expiresAt: Date
            enum CodingKeys: String, CodingKey {
                case token
                case expiresAt = "expires_at"
            }
        }
        let accessData = try JSONEncoder().encode(OldEntry(token: tokens.accessToken,
                                                           expiresAt: tokens.accessTokenExpiresAt))
        let refreshData = try JSONEncoder().encode(OldEntry(token: tokens.refreshToken,
                                                            expiresAt: tokens.refreshTokenExpiresAt))
        let decoded = try #require(KeychainTokenStore.decodeLegacy(access: accessData, refresh: refreshData))
        #expect(decoded.accessToken == tokens.accessToken)
        #expect(decoded.refreshToken == tokens.refreshToken)
        #expect(abs(decoded.accessTokenExpiresAt.timeIntervalSince(tokens.accessTokenExpiresAt)) < 0.001)
    }

    @Test("真 Keychain：单条目原子写往返 + clear（含旧条目一并清除）")
    func keychainRoundTripAndClear() throws {
        let (store, _) = makeStore()
        defer { try? store.clear() }

        #expect(try store.load() == nil, "新 service 应无数据")

        let tokens = makeTokens()
        try store.save(tokens)
        #expect(try store.load() == tokens)

        // 覆盖写（refresh 轮换场景）：新令牌对整体替换
        let rotated = makeTokens()
        try store.save(rotated)
        #expect(try store.load() == rotated, "原子写：轮换后 access/refresh 必定同属新对")

        try store.clear()
        #expect(try store.load() == nil)
    }

    @Test("真 Keychain：旧版双条目自动迁移为单条目并删除旧条目")
    func legacyEntriesMigrateToCombined() throws {
        let (store, service) = makeStore()
        defer { try? store.clear() }

        let tokens = makeTokens()
        // 直接以旧版格式写两条 item（默认日期策略）
        func addLegacy(account: String, token: String, expiresAt: Date) throws {
            struct OldEntry: Encodable {
                let token: String
                let expiresAt: Date
                enum CodingKeys: String, CodingKey {
                    case token
                    case expiresAt = "expires_at"
                }
            }
            let data = try JSONEncoder().encode(OldEntry(token: token, expiresAt: expiresAt))
            let status = SecItemAdd([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecValueData as String: data,
            ] as CFDictionary, nil)
            #expect(status == errSecSuccess)
        }
        try addLegacy(account: "access-token", token: tokens.accessToken,
                      expiresAt: tokens.accessTokenExpiresAt)
        try addLegacy(account: "refresh-token", token: tokens.refreshToken,
                      expiresAt: tokens.refreshTokenExpiresAt)

        let loaded = try #require(try store.load())
        #expect(loaded.accessToken == tokens.accessToken)
        #expect(loaded.refreshToken == tokens.refreshToken)

        // 旧条目已删除（再建一个只认旧格式的读取确认）
        for account in ["access-token", "refresh-token"] {
            var query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
            ]
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            #expect(SecItemCopyMatching(query as CFDictionary, &item) == errSecItemNotFound,
                    "迁移后旧条目 \(account) 应被删除")
        }

        // 迁移结果是真单条目：再次 load 仍命中
        #expect(try store.load()?.accessToken == tokens.accessToken)
    }

    @Test("真 Keychain：Exercitare 读取并迁移旧应用身份的令牌")
    func migratesLegacyApplicationService() throws {
        let suffix = UUID().uuidString
        let legacy = KeychainTokenStore(service: "com.exercitare.tests.legacy.\(suffix)")
        let current = KeychainTokenStore(
            service: "com.exercitare.tests.current.\(suffix)",
            legacyServices: ["com.exercitare.tests.legacy.\(suffix)"]
        )
        defer {
            try? legacy.clear()
            try? current.clear()
        }
        let tokens = makeTokens()
        try legacy.save(tokens)

        #expect(try current.load() == tokens)
        #expect(try legacy.load() == nil, "迁移后旧 service 的令牌应删除")
        #expect(try current.load() == tokens)
    }
}
