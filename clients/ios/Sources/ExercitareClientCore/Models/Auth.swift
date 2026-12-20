import Foundation

/// 用户资料（openapi.yaml: User）。
public struct User: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    /// 脱敏返回 138****1234
    public var phone: String?
    public var nickname: String?
    /// 年级 1-12
    public var grade: Int?
    /// 1 小时预签名 GET，会过期；显示失败时重新拉 /users/me
    public var avatarURL: String?
    /// 头像对象 key（avatars/<uid>/<uuid>.<ext>）；无头像时缺省
    public var avatarKey: String?
    public var createdAt: Date?

    public init(
        id: UUID,
        phone: String? = nil,
        nickname: String? = nil,
        grade: Int? = nil,
        avatarURL: String? = nil,
        avatarKey: String? = nil,
        createdAt: Date? = nil
    ) {
        self.id = id
        self.phone = phone
        self.nickname = nickname
        self.grade = grade
        self.avatarURL = avatarURL
        self.avatarKey = avatarKey
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id, phone, nickname, grade
        case avatarURL = "avatar_url"
        case avatarKey = "avatar_key"
        case createdAt = "created_at"
    }
}

/// 令牌对（openapi.yaml: TokenPair）。refresh token 轮换：刷新后旧的立即作废。
public struct TokenPair: Codable, Hashable, Sendable {
    public var accessToken: String
    public var accessTokenTTLS: Int
    public var refreshToken: String
    public var refreshTokenTTLS: Int
    public var user: User?

    public init(
        accessToken: String,
        accessTokenTTLS: Int,
        refreshToken: String,
        refreshTokenTTLS: Int,
        user: User? = nil
    ) {
        self.accessToken = accessToken
        self.accessTokenTTLS = accessTokenTTLS
        self.refreshToken = refreshToken
        self.refreshTokenTTLS = refreshTokenTTLS
        self.user = user
    }

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case accessTokenTTLS = "access_token_ttl_s"
        case refreshToken = "refresh_token"
        case refreshTokenTTLS = "refresh_token_ttl_s"
        case user
    }
}
