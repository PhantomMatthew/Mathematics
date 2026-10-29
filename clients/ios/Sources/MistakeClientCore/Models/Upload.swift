import Foundation

/// 对象存储直传凭证（openapi.yaml /uploads/sts 响应）。
/// 凭证按用户隔离路径（{user_id}/{yyyy-mm}/{uuid}），15 分钟有效（expires_at）。
public struct StsResponse: Codable, Hashable, Sendable {
    public var endpoint: String
    public var bucket: String
    /// 对象键：错题入库时写入 content.images（服务端 OCR 按它取图）
    public var objectKey: String
    public var credential: StsCredential
    public var expiresAt: Date?
    /// 仅 purpose=avatar：对象大小上限（1048576）
    public var maxBytes: Int?
    /// 仅 purpose=avatar：PUT 时应带的 Content-Type
    public var contentType: String?

    public init(
        endpoint: String,
        bucket: String,
        objectKey: String,
        credential: StsCredential,
        expiresAt: Date? = nil,
        maxBytes: Int? = nil,
        contentType: String? = nil
    ) {
        self.maxBytes = maxBytes
        self.contentType = contentType
        self.endpoint = endpoint
        self.bucket = bucket
        self.objectKey = objectKey
        self.credential = credential
        self.expiresAt = expiresAt
    }

    enum CodingKeys: String, CodingKey {
        case endpoint, bucket, credential
        case objectKey = "object_key"
        case expiresAt = "expires_at"
        case maxBytes = "max_bytes"
        case contentType = "content_type"
    }
}

/// 厂商相关的临时凭证结构（openapi.yaml /uploads/sts: credential）。
/// dev 网关自实现本地存储，固定为 {method: "PUT", url: <预签名/本地直传地址>}；
/// 宽松保留扩展空间：未来接云厂商 STS 时新增字段按 §10 忽略未知项即可。
public struct StsCredential: Codable, Hashable, Sendable {
    /// 上传 HTTP 方法（dev 环境固定 PUT）
    public var method: String
    /// 直传绝对地址（不经过网关 baseURL）
    public var url: String

    public init(method: String, url: String) {
        self.method = method
        self.url = url
    }
}
