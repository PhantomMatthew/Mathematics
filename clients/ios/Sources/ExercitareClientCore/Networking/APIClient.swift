import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// REST 客户端（openapi.yaml；开发环境经 APISIX 网关 http://localhost:9080）。
///
/// 设计要点：
/// - 鉴权：Bearer JWT（access_token）；token 由外部注入（`tokenProvider` 闭包），
///   便于 Keychain 存储与刷新轮换，本类不持有会话状态。
/// - 错误分类：见 APIError，对齐 SYNC_PROTOCOL.md §12 错误码表。
/// - 重试退避（§12，RetryPolicy，可注入虚拟时钟单测）：
///     401 TOKEN_EXPIRED → tokenRefresher 刷新后原样重试一次（refresh 轮换的新令牌写回 TokenStore）
///     429 RATE_LIMITED  → 按响应 Retry-After 退避
///     5xx              → 指数退避 1s→2s→…→max 5min，抖动 ±20%，上限 3 次
///     网络错误          → 立即重试 1 次
///     410 CURSOR_EXPIRED → 不重试，交 SyncEngine 走全量重建（§8.2）
///     400 MALFORMED_BATCH → 上报日志，不重试
public final class APIClient: @unchecked Sendable {

    public struct Configuration: Sendable {
        /// 网关地址，开发环境 http://localhost:9080
        public var baseURL: URL
        /// 设备唯一标识（X-Device-Id 头：冲突诊断/设备数限制用）
        public var deviceID: UUID
        /// 协议版本（X-Protocol-Version 头，SYNC_PROTOCOL.md §10）
        public var protocolVersion = 1
        /// M4：STS 直传允许附 Bearer 的 host 白名单（网关 baseURL 的 host 恒在内，
        /// 此处配置额外的对象存储域；非白名单 URL 拒绝附 token 直接报错）。
        public var allowedUploadHosts: Set<String> = []
        public init(baseURL: URL, deviceID: UUID) {
            self.baseURL = baseURL
            self.deviceID = deviceID
        }
    }

    public enum APIError: Error, Equatable, Sendable {
        /// 400 参数错误（MALFORMED_BATCH 等），不重试
        case badRequest(code: String?, message: String?)
        /// 401 未认证或 TOKEN_EXPIRED，刷新后重试
        case unauthorized(code: String?)
        /// 402 配额超限（如免费用户当日生成次数用尽）
        case quotaExceeded
        /// 404 资源不存在
        case notFound
        /// 404 TAG_NOT_FOUND：标签不属于自己或已删除
        case tagNotFound
        /// 409 状态冲突（如重复确认 OCR）
        case conflict(code: String?)
        /// 409 注销冷静期（code=ACCOUNT_COOLING）：message 含剩余天数，UI 直接展示原文。
        /// 冷静期信号不消费验证码，用户确认后带 confirm_restore=true 原样重试即可恢复。
        case accountCooling(message: String)
        /// 409 REJOIN_COOLDOWN：退班冷却期内，剩余秒数取自 retry_after_s / Retry-After 头
        case rejoinCooldown(retryAfterSeconds: Int?)
        /// 410 游标过期（附 min_available_seq），走全量重建
        case cursorExpired(minAvailableSeq: Int64)
        /// 413 批次超限，分批重发
        case batchTooLarge
        /// 429 限流，按 Retry-After 退避
        case rateLimited(retryAfterSeconds: Int?)
        /// 5xx 服务端故障，指数退避
        case serverError(status: Int)
        /// 响应解码失败
        case decoding(String)
        /// 传输层错误（断网等）
        case transport(String)
        /// M4：非预签名 STS 直传目标 host 不在白名单，拒绝附 Bearer（防 token 外发第三方域）
        case untrustedUploadHost(String)
    }

    private let config: Configuration
    private let session: URLSession
    private let tokenProvider: @Sendable () async -> String?
    private let notebookIdentityProvider: (@Sendable () async -> String?)?
    /// 401 后的刷新回调（生产实现 AuthSession.refreshAfterUnauthorized）：
    /// 返回新 access token 则原请求重试一次；返回 nil（未登录）直接抛错。
    private let tokenRefresher: (@Sendable () async throws -> String?)?
    /// §12 重试退避策略（可注入虚拟时钟单测）
    private let retryPolicy: RetryPolicy

    public func notebookScope() async -> String? {
        let token: String?
        if let notebookIdentityProvider { token = await notebookIdentityProvider() }
        else { token = await tokenProvider() }
        guard let token else { return nil }
        return notebookScope(for: token)
    }
    public func notebookImage(reference:String,scope:String) async throws -> Data {
        let prefix="/uploads/dev/"
        let key=reference.hasPrefix(prefix) ? String(reference.dropFirst(prefix.count)) : reference
        guard key.range(of:#"^[A-Za-z0-9_-]+/[A-Za-z0-9_./-]+$"#,options:.regularExpression) != nil,
              !key.contains(".."),let token=await tokenProvider(),notebookScope(for:token)==scope else {
            throw APIError.unauthorized(code:"INVALID_IMAGE_SCOPE")
        }
        let contentImage = key.hasPrefix("content/")
        let url: URL
        if contentImage {
            var components = URLComponents(url: config.baseURL.appendingPathComponent("knowledge/content/images"), resolvingAgainstBaseURL: false)
            components?.queryItems = [URLQueryItem(name: "key", value: key)]
            guard let resolved = components?.url else { throw APIError.badRequest(code: nil, message: "图片地址无效") }
            url = resolved
        } else {
            url = config.baseURL.appendingPathComponent("uploads/dev/\(key)")
        }
        var request=URLRequest(url:url)
        request.setValue("Bearer \(token)",forHTTPHeaderField:"Authorization")
        request.setValue(config.deviceID.uuidString.lowercased(),forHTTPHeaderField:"X-Device-Id")
        request.setValue(String(config.protocolVersion),forHTTPHeaderField:"X-Protocol-Version")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data,response)=try await session.data(for:request)
        guard await notebookScope()==scope else {throw APIError.unauthorized(code:"ACCOUNT_CHANGED")}
        guard let http=response as? HTTPURLResponse,(200...299).contains(http.statusCode),data.count<=8*1024*1024 else {
            throw APIError.badRequest(code:nil,message:"原图不可用或过大")
        }
        return data
    }
    private func notebookScope(for token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let bytes = Data(base64Encoded: payload),
              let claims = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let account = claims["sub"] as? String, UUID(uuidString: account) != nil else { return nil }
        return "\(config.baseURL.absoluteString)|\(account)"
    }

    public init(
        configuration: Configuration,
        session: URLSession = .shared,
        tokenProvider: @escaping @Sendable () async -> String? = { nil },
        tokenRefresher: (@Sendable () async throws -> String?)? = nil,
        notebookIdentityProvider: (@Sendable () async -> String?)? = nil,
        retryPolicy: RetryPolicy = RetryPolicy()
    ) {
        self.config = configuration
        self.session = session
        self.tokenProvider = tokenProvider
        self.tokenRefresher = tokenRefresher
        self.notebookIdentityProvider = notebookIdentityProvider
        self.retryPolicy = retryPolicy
    }

    // MARK: - auth（openapi.yaml /auth/*）

    /// 发送短信验证码（204；60s 重发间隔）
    public func sendSMSCode(phone: String) async throws {
        struct Body: Encodable { let phone: String }
        _ = try await request(path: "/auth/sms-code", method: "POST",
                              body: Body(phone: phone), authorized: false) as Empty
    }

    /// 验证码登录（未注册自动注册），返回令牌对。
    /// confirmRestore：注销冷静期（15 天）内收到 409 ACCOUNT_COOLING 后，
    /// 由用户确认恢复并以同一验证码置 true 重试（冷静期信号不消费验证码，openapi.yaml /auth/login）。
    public func login(phone: String, code: String, confirmRestore: Bool = false) async throws -> TokenPair {
        struct Body: Encodable {
            let phone: String
            let code: String
            let deviceID: UUID
            let confirmRestore: Bool
            enum CodingKeys: String, CodingKey {
                case phone, code
                case deviceID = "device_id"
                case confirmRestore = "confirm_restore"
            }
        }
        return try await request(
            path: "/auth/login", method: "POST",
            body: Body(phone: phone, code: code, deviceID: config.deviceID,
                       confirmRestore: confirmRestore),
            authorized: false
        )
    }

    /// 刷新令牌（refresh token 轮换：成功后旧的 refresh_token 立即作废）
    public func previewLearnerHandoff(code: String) async throws -> JSONValue {
        try await request(path: "/auth/learner/handoff/preview", method: "POST",
                          body: JSONValue.object(["code": .string(code)]), authorized: false)
    }
    public func learnerLogin(credentials: JSONValue) async throws -> TokenPair {
        guard case .object(var body) = credentials else {
            throw APIError.badRequest(code: nil, message: "Invalid credentials")
        }
        body["device_id"] = .string(config.deviceID.uuidString.lowercased())
        return try await request(
            path: body["new_password"] != nil ? "/auth/learner/recovery" :
              body["code"] == nil ? "/auth/learner/login" : "/auth/learner/handoff/accept",
            method: "POST", body: JSONValue.object(body), authorized: false, retryTransientFailures: false)
    }

    public func refresh(refreshToken: String) async throws -> TokenPair {
        struct Body: Encodable {
            let refreshToken: String
            enum CodingKeys: String, CodingKey { case refreshToken = "refresh_token" }
        }
        return try await request(path: "/auth/refresh", method: "POST",
                                 body: Body(refreshToken: refreshToken), authorized: false)
    }

    /// 登出（吊销 refresh_token，解绑推送 token）
    public func deleteAccount() async throws {
        try Task.checkCancellation()
        // A failed refresh must not sign out a user whose deletion was not confirmed.
        _ = try await performOnce(
            path: "/users/me", method: "DELETE", query: [], body: nil as Empty?,
            authorized: true, tokenOverride: nil
        ) as Empty
    }

    public func logout() async throws {
        _ = try await request(path: "/auth/logout", method: "POST", body: nil as Empty?, authorized: true) as Empty
    }

    /// 当前用户信息
    public func me() async throws -> User {
        try await request(path: "/users/me", method: "GET", body: nil as Empty?, authorized: true)
    }

    /// 更新资料（PATCH /users/me：昵称 ≤50 / 年级 1-12）。头像走 setAvatar（avatar_key），不再发 avatar_url。
    public func updateProfile(nickname: String?, grade: Int?) async throws -> User {
        struct Body: Encodable {
            let nickname: String?
            let grade: Int?
        }
        return try await request(path: "/users/me", method: "PATCH",
                                 body: Body(nickname: nickname, grade: grade), authorized: true)
    }

    /// 提交头像 key（STS 直传后）；传空串清除头像
    public func setAvatar(key: String) async throws -> User {
        struct Body: Encodable {
            let avatarKey: String
            enum CodingKeys: String, CodingKey { case avatarKey = "avatar_key" }
        }
        return try await request(path: "/users/me", method: "PATCH",
                                 body: Body(avatarKey: key), authorized: true)
    }

    // MARK: - notification（openapi.yaml /notifications/push-token）

    public func registerPushToken(deviceID: UUID, platform: PushPlatform, token: String) async throws {
        struct Body: Encodable {
            let deviceID: UUID
            let platform: PushPlatform
            let token: String
            enum CodingKeys: String, CodingKey {
                case deviceID = "device_id"
                case platform, token
            }
        }
        _ = try await request(
            path: "/notifications/push-token", method: "PUT",
            body: Body(deviceID: deviceID, platform: platform, token: token), authorized: true
        ) as Empty
    }

    public func unregisterPushToken(deviceID: UUID, platform: PushPlatform) async throws {
        _ = try await request(
            path: "/notifications/push-token", method: "DELETE",
            query: [
                URLQueryItem(name: "device_id", value: deviceID.uuidString.lowercased()),
                URLQueryItem(name: "platform", value: platform.rawValue),
            ],
            body: nil as Empty?, authorized: true
        ) as Empty
    }

    // MARK: - uploads（openapi.yaml /uploads/sts；录入链路第 1、2 步）

    /// 申请对象存储直传凭证（凭证 15 分钟有效，按用户隔离路径）
    public func requestSTS(purpose: String = "mistake_image", fileExt: String) async throws -> StsResponse {
        struct Body: Encodable {
            let purpose: String
            let fileExt: String
            enum CodingKeys: String, CodingKey {
                case purpose
                case fileExt = "file_ext"
            }
        }
        return try await request(path: "/uploads/sts", method: "POST",
                                 body: Body(purpose: purpose, fileExt: fileExt), authorized: true)
    }

    /// STS 直传：PUT 二进制到凭证给的绝对地址（不经过网关 baseURL）。
    /// 带 Authorization Bearer（dev 网关本地存储校验）；复用 §12 重试退避语义：
    /// 429/5xx 退避重试，4xx（凭证过期等）直接抛，网络错误立即重试 1 次。
    /// M4：非预签名 URL 的 Bearer 仅发往白名单 host（网关域 + allowedUploadHosts），
    /// 否则抛 untrustedUploadHost，请求不发出。
    public func uploadToSTS(url: URL, data: Data, contentType: String) async throws {
        // S3 预签名 URL（query 自带 X-Amz-Signature）禁止再附 Authorization——
        // MinIO/S3 对「header + query 双鉴权」直接拒绝；dev 本地点对点 URL 仍需 Bearer。
        let presigned = url.query?.contains("X-Amz-Signature=") == true
        if !presigned {
            let host = url.host?.lowercased()
            var allowed = Set(config.allowedUploadHosts.map { $0.lowercased() })
            if let gatewayHost = config.baseURL.host?.lowercased() {
                allowed.insert(gatewayHost)
            }
            guard let host, allowed.contains(host) else {
                throw APIError.untrustedUploadHost(host ?? url.absoluteString)
            }
        }
        _ = try await withRetries(authorized: true, retryTransientFailures: true) { tokenOverride in
            var urlRequest = URLRequest(url: url)
            urlRequest.httpMethod = "PUT"
            urlRequest.setValue(contentType, forHTTPHeaderField: "Content-Type")
            if !presigned {
                var resolvedToken = tokenOverride
                if resolvedToken == nil {
                    resolvedToken = await tokenProvider()
                }
                if let resolvedToken {
                    urlRequest.setValue("Bearer \(resolvedToken)", forHTTPHeaderField: "Authorization")
                }
            }
            urlRequest.httpBody = data

            let responseData: Data
            let response: URLResponse
            do {
                (responseData, response) = try await session.upload(for: urlRequest, from: data)
            } catch {
                throw Self.mapTransportError(error)
            }
            guard let http = response as? HTTPURLResponse else {
                throw APIError.transport("非 HTTP 响应")
            }
            guard (200...299).contains(http.statusCode) else {
                throw classify(http: http, data: responseData)
            }
            return Empty()
        } as Empty
    }

    // MARK: - mistakes（OCR 确认；错题创建走同步协议 /sync/push，见 GRDBLocalStore.createLocalMistake）

    /// 确认/修正 OCR 识别结果（openapi.yaml /mistakes/{id}/confirm-ocr，在线动作）。
    /// 确认后 mistake-svc 发事件，review-svc 创建复习计划；409 = 重复确认。
    public func confirmOCR(id: UUID, content: MistakeContent, kpIDs: [Int64], accepted: Bool) async throws -> Mistake {
        struct Body: Encodable {
            let content: MistakeContent
            let kpIDs: [Int64]
            let accepted: Bool
            enum CodingKeys: String, CodingKey {
                case content
                case kpIDs = "kp_ids"
                case accepted
            }
        }
        return try await request(
            path: "/mistakes/\(id.uuidString.lowercased())/confirm-ocr", method: "POST",
            body: Body(content: content, kpIDs: kpIDs, accepted: accepted),
            authorized: true
        )
    }

    // MARK: - review（在线动作；离线走 /sync/push append-only）

    /// 今日复习队列（服务端视图；离线时客户端用本地库自行生成，两者算法一致）
    public func todayReview(limit: Int = 50) async throws -> [TodayReviewItem] {
        struct Response: Decodable {
            let items: [TodayReviewItem]
            let newQuota: Int?
            enum CodingKeys: String, CodingKey {
                case items
                case newQuota = "new_quota"
            }
        }
        let resp: Response = try await request(
            path: "/review/today", method: "GET",
            query: [URLQueryItem(name: "limit", value: String(limit))],
            body: nil as Empty?, authorized: true
        )
        return resp.items
    }

    /// 在线提交复习结果（服务端权威运行算法，返回新 plan）；
    /// 离线时应走 ReviewLog → /sync/push（append-only）。
    public func submitReviewLog(planID: UUID, mistakeID: UUID, grade: Grade, durationMS: Int?) async throws -> ReviewPlan {
        struct Body: Encodable {
            let planID: UUID
            let mistakeID: UUID
            let grade: Grade
            let durationMS: Int?
            enum CodingKeys: String, CodingKey {
                case planID = "plan_id"
                case mistakeID = "mistake_id"
                case grade
                case durationMS = "duration_ms"
            }
        }
        return try await request(
            path: "/review/logs", method: "POST",
            body: Body(planID: planID, mistakeID: mistakeID, grade: grade, durationMS: durationMS),
            authorized: true
        )
    }

    // MARK: - practice（openapi.yaml /practice/*；均为在线动作，生成结果亦经 sync 下行 §7）

    /// 创建练习套卷（202 受理，异步生成）。MANUAL 需 mistake_ids；KP 需 kp_id；
    /// per_mistake 每道错题生成几道变式（默认 2，1-5）；time_limit_s 计时模式秒数。
    public func createPracticeSet(
        source: PracticeSet.Source,
        mistakeIDs: [UUID]? = nil,
        kpID: Int64? = nil,
        perMistake: Int? = nil,
        timeLimitS: Int? = nil
    ) async throws -> CreatePracticeSetResult {
        struct Body: Encodable {
            let source: PracticeSet.Source
            let mistakeIDs: [UUID]?
            let kpID: Int64?
            let perMistake: Int?
            let timeLimitS: Int?
            enum CodingKeys: String, CodingKey {
                case source
                case mistakeIDs = "mistake_ids"
                case kpID = "kp_id"
                case perMistake = "per_mistake"
                case timeLimitS = "time_limit_s"
            }
        }
        return try await request(
            path: "/practice/sets", method: "POST",
            body: Body(source: source, mistakeIDs: mistakeIDs, kpID: kpID,
                       perMistake: perMistake, timeLimitS: timeLimitS),
            authorized: true
        )
    }

    /// 套卷历史列表（CursorPage 分页：next_cursor + has_more）
    public func listPracticeSets(
        status: PracticeSet.Status? = nil,
        cursor: String? = nil,
        limit: Int = 20
    ) async throws -> PracticeSetPage {
        var query: [URLQueryItem] = [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "include_bank", value: "true"),
        ]
        if let status { query.append(URLQueryItem(name: "status", value: status.rawValue)) }
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await request(
            path: "/practice/sets", method: "GET",
            query: query, body: nil as Empty?, authorized: true
        )
    }

    /// 套卷答题视图。已知服务端行为：GENERATING 时可能返回进行态；
    /// 首次 GET 会使 READY→IN_PROGRESS，两者都表示可答题（题目不含答案/解析）。
    public func getPracticeSet(id: UUID) async throws -> PracticeSetDetail {
        try await request(
            path: "/practice/sets/\(id.uuidString.lowercased())", method: "GET",
            body: nil as Empty?, authorized: true
        )
    }

    /// 交卷（批量提交作答）。客观题即时判分；主观题进 LLM 判分队列（pending_llm）。
    public func submitPracticeAnswers(
        setID: UUID,
        answers: [PracticeAnswerSheet.Answer]
    ) async throws -> PracticeSubmitResult {
        struct Body: Encodable {
            let answers: [PracticeAnswerSheet.Answer]
        }
        return try await request(
            path: "/practice/sets/\(setID.uuidString.lowercased())/answers", method: "POST",
            body: Body(answers: answers),
            authorized: true
        )
    }

    /// 成绩单（is_correct=null 表示 LLM 判分中，可稍后刷新）
    public func getPracticeResult(setID: UUID) async throws -> PracticeResult {
        try await request(
            path: "/practice/sets/\(setID.uuidString.lowercased())/result", method: "GET",
            body: nil as Empty?, authorized: true
        )
    }

    public func reportPracticeProblem(
        problemID: UUID,
        reason: String = "",
        categories: [PracticeProblemReport.Category] = [.other]
    ) async throws {
        guard reason.count <= 500, !categories.isEmpty else {
            throw APIError.badRequest(code: "INVALID_ARGUMENT", message: "举报类别不能为空，说明不能超过 500 字")
        }
        _ = try await request(
            path: "/practice/problems/\(problemID.uuidString.lowercased())/report", method: "POST",
            body: PracticeProblemReport(reason: reason, categories: categories),
            authorized: true, retryTransientFailures: false
        ) as Empty
    }

    /// 答错的变式题一键转错题（201；新错题经 sync 下行入本地库）
    public func practiceItemToMistake(itemID: UUID) async throws -> Mistake {
        try await request(
            path: "/practice/items/\(itemID.uuidString.lowercased())/to-mistake", method: "POST",
            body: nil as Empty?, authorized: true
        )
    }

    // MARK: - knowledge（在线权威详情/脉络/诊断）

    public func getKnowledgePoint(id: Int64) async throws -> KnowledgePointDetail {
        try await request(path: "/knowledge/points/\(id)", method: "GET", body: nil as Empty?, authorized: true)
    }

    public func getKnowledgeLineage(
        id: Int64,
        direction: KnowledgeLineageDirection = .both,
        maxDepth: Int = 6
    ) async throws -> KnowledgeLineage {
        guard (1...6).contains(maxDepth) else {
            throw APIError.badRequest(code: "INVALID_ARGUMENT", message: "max_depth 须在 1...6")
        }
        return try await request(
            path: "/knowledge/points/\(id)/lineage", method: "GET",
            query: [
                URLQueryItem(name: "direction", value: direction.rawValue),
                URLQueryItem(name: "max_depth", value: String(maxDepth)),
            ],
            body: nil as Empty?, authorized: true
        )
    }

    public func getKnowledgeDiagnosis(id: Int64) async throws -> KnowledgeDiagnosis {
        try await request(path: "/knowledge/points/\(id)/diagnosis", method: "GET", body: nil as Empty?, authorized: true)
    }

    // MARK: - stats（openapi.yaml /stats；在线统计，不经本地 SSOT）

    public func getStatsOverview() async throws -> StatsOverview {
        try await request(path: "/stats/overview", method: "GET", body: nil as Empty?, authorized: true)
    }

    public func getStatsWeakness(subjectID: Int = 0, top: Int = 8) async throws -> [WeaknessItem] {
        struct Response: Decodable { let items: [WeaknessItem] }
        let response: Response = try await request(
            path: "/stats/weakness", method: "GET",
            query: [URLQueryItem(name: "subject_id", value: String(subjectID)), URLQueryItem(name: "top", value: String(top))],
            body: nil as Empty?, authorized: true
        )
        return response.items
    }

    public func getStatsTrend(range: StatsRange, subjectID: Int = 0) async throws -> [TrendPoint] {
        struct Response: Decodable { let points: [TrendPoint] }
        let response: Response = try await request(
            path: "/stats/trend", method: "GET",
            query: [URLQueryItem(name: "range", value: range.rawValue), URLQueryItem(name: "subject_id", value: String(subjectID))],
            body: nil as Empty?, authorized: true
        )
        return response.points
    }

    // MARK: - export（openapi.yaml /exports；PDF 异步渲染，客户端轮询状态）

    /// 创建导出任务（202 受理，PENDING → RENDERING → DONE/FAILED）。
    /// filters/options 全可选；学科筛选等条件由调用方组装 ExportFilters。
    public func createExport(
        type: ExportType,
        filters: ExportFilters? = nil,
        options: ExportOptions? = nil
    ) async throws -> CreateExportResult {
        struct Body: Encodable {
            let type: ExportType
            let filters: ExportFilters?
            let options: ExportOptions?
        }
        return try await request(
            path: "/exports", method: "POST",
            body: Body(type: type, filters: filters, options: options),
            authorized: true
        )
    }

    /// 导出历史列表（CursorPage 分页：next_cursor + has_more）
    public func listExports(cursor: String? = nil, limit: Int = 20) async throws -> ExportJobPage {
        var query: [URLQueryItem] = [URLQueryItem(name: "limit", value: String(limit))]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await request(
            path: "/exports", method: "GET",
            query: query, body: nil as Empty?, authorized: true
        )
    }

    /// 导出任务状态轮询：DONE 时带 download_url（预签名 GET，1 小时有效，
    /// 免 Bearer 直接打开——与 uploadToSTS 同理，含 X-Amz-Signature 的 URL 禁附双鉴权）。
    public func getExport(id: UUID) async throws -> ExportJob {
        try await request(
            path: "/exports/\(id.uuidString.lowercased())", method: "GET",
            body: nil as Empty?, authorized: true
        )
    }

    // MARK: - 通用请求

    struct Empty: Codable, Sendable {}

    /// 服务端错误体（openapi.yaml: Error）
    private struct ErrorBody: Decodable {
        let code: String?
        let message: String?
        let requestID: String?
        let retryAfterS: Int?
        enum CodingKeys: String, CodingKey {
            case code, message
            case requestID = "request_id"
            case retryAfterS = "retry_after_s"
        }
    }

    /// 带 §12 重试退避的请求入口：
    /// 401 刷新重试一次 / 429 按 Retry-After / 5xx 指数退避（≤3 次）/ 网络错误立即重试 1 次。
    func request<Req: Encodable, Resp: Decodable>(
        path: String,
        method: String,
        query: [URLQueryItem] = [],
        body: Req?,
        authorized: Bool,
        retryTransientFailures: Bool = true,
        expectedNotebookScope: String? = nil
    ) async throws -> Resp {
        try await withRetries(authorized: authorized, retryTransientFailures: retryTransientFailures) { tokenOverride in
            try await performOnce(
                path: path, method: method, query: query, body: body,
                authorized: authorized, tokenOverride: tokenOverride,
                expectedNotebookScope: expectedNotebookScope
            )
        }
    }

    /// §12 重试退避执行骨架：operation 收刷新后的 token（401 重试时非 nil）。
    /// STS 直传（uploadToSTS）等非 JSON 请求复用同一退避语义。
    /// 取消（CancellationError / URLError.cancelled）直接穿透，不进任何重试分支。
    private func withRetries<Resp>(
        authorized: Bool,
        retryTransientFailures: Bool,
        _ operation: (_ tokenOverride: String?) async throws -> Resp
    ) async throws -> Resp {
        var serverRetries = 0
        var rateLimitRetries = 0
        var transportRetries = 0
        var refreshed = false
        var refreshedToken: String?

        while true {
            try Task.checkCancellation()
            do {
                return try await operation(refreshedToken)
            } catch let error as APIError {
                switch error {
                case .unauthorized where authorized && !refreshed:
                    // TOKEN_EXPIRED：刷新一次后原样重试（§12）
                    refreshed = true
                    guard let refresher = tokenRefresher,
                          let newToken = try await refresher() else {
                        throw error
                    }
                    refreshedToken = newToken
                case .rateLimited(let retryAfter) where retryTransientFailures && rateLimitRetries < retryPolicy.maxRateLimitRetries:
                    rateLimitRetries += 1
                    await retryPolicy.sleep(
                        retryPolicy.rateLimitDelay(retryAfterSeconds: retryAfter, retryIndex: rateLimitRetries)
                    )
                    // 退避期间被取消：立即终止，不再重试
                    try Task.checkCancellation()
                case .serverError where retryTransientFailures && serverRetries < retryPolicy.maxServerErrorRetries:
                    serverRetries += 1
                    await retryPolicy.sleep(retryPolicy.serverErrorDelay(retryIndex: serverRetries))
                    try Task.checkCancellation()
                case .transport where retryTransientFailures && transportRetries < retryPolicy.maxTransportRetries:
                    // 网络错误：立即重试，不退避
                    transportRetries += 1
                default:
                    throw error
                }
            }
        }
    }

    /// 传输层错误归类：取消直接穿透（不进 transport 重试），
    /// URLError 保留 domain:code（便于诊断区分超时/断网/取消，不只剩 localizedDescription）。
    static func mapTransportError(_ error: Error) -> Error {
        if error is CancellationError { return error }
        if let urlError = error as? URLError {
            if urlError.code == .cancelled { return CancellationError() }
            return APIError.transport("URLError(\(urlError.code.rawValue)): \(urlError.localizedDescription)")
        }
        let nsError = error as NSError
        return APIError.transport("\(nsError.domain)(\(nsError.code)): \(error.localizedDescription)")
    }

    /// 单次请求执行（构建 → 发送 → 状态分类）
    private func performOnce<Req: Encodable, Resp: Decodable>(
        path: String,
        method: String,
        query: [URLQueryItem],
        body: Req?,
        authorized: Bool,
        tokenOverride: String?,
        expectedNotebookScope: String? = nil
    ) async throws -> Resp {
        var components = URLComponents(url: config.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query }
        guard let url = components?.url else {
            throw APIError.transport("非法 URL: \(path)")
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = method
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil {
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = try JSONCoding.makeEncoder().encode(body)
        }
        // sync 相关路径要求协议版本与设备 ID 头（SYNC_PROTOCOL.md §4.1/§11）
        urlRequest.setValue(String(config.protocolVersion), forHTTPHeaderField: "X-Protocol-Version")
        urlRequest.setValue(config.deviceID.uuidString.lowercased(), forHTTPHeaderField: "X-Device-Id")
        var resolvedToken = tokenOverride
        if authorized, resolvedToken == nil {
            resolvedToken = await tokenProvider()
        }
        if let expectedNotebookScope {
            guard let resolvedToken, notebookScope(for: resolvedToken) == expectedNotebookScope else {
                throw APIError.unauthorized(code: "ACCOUNT_CHANGED")
            }
        }
        if authorized, let resolvedToken {
            urlRequest.setValue("Bearer \(resolvedToken)", forHTTPHeaderField: "Authorization")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: urlRequest)
        } catch {
            throw Self.mapTransportError(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw APIError.transport("非 HTTP 响应")
        }

        switch http.statusCode {
        case 200, 201, 202:
            if Resp.self == Empty.self, let empty = Empty() as? Resp { return empty }
            do {
                return try JSONCoding.makeDecoder().decode(Resp.self, from: data)
            } catch {
                throw APIError.decoding(String(describing: error))
            }
        case 204:
            if let empty = Empty() as? Resp { return empty }
            throw APIError.decoding("204 无响应体")
        default:
            throw classify(http: http, data: data)
        }
    }

    /// HTTP 状态 → APIError 分类（对齐 §12 错误码表）
    private func classify(http: HTTPURLResponse, data: Data) -> APIError {
        let errorBody = try? JSONCoding.makeDecoder().decode(ErrorBody.self, from: data)
        switch http.statusCode {
        case 400: return .badRequest(code: errorBody?.code, message: errorBody?.message)
        case 401: return .unauthorized(code: errorBody?.code)
        case 402: return .quotaExceeded
        case 404: return errorBody?.code == "TAG_NOT_FOUND" ? .tagNotFound : .notFound
        case 409:
            // 注销冷静期是 409 的特例（openapi.yaml /auth/login）：单独成 case 供 UI 识别弹确认框
            if errorBody?.code == "ACCOUNT_COOLING" {
                return .accountCooling(message: errorBody?.message ?? "账号在注销冷静期内")
            }
            if errorBody?.code == "REJOIN_COOLDOWN" {
                let header = http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
                return .rejoinCooldown(retryAfterSeconds: errorBody?.retryAfterS ?? header)
            }
            return .conflict(code: errorBody?.code)
        case 410:
            // CURSOR_EXPIRED 响应带 min_available_seq（§8.2）
            struct CursorExpiredBody: Decodable {
                let minAvailableSeq: Int64?
                enum CodingKeys: String, CodingKey { case minAvailableSeq = "min_available_seq" }
            }
            let seq = (try? JSONCoding.makeDecoder().decode(CursorExpiredBody.self, from: data))?.minAvailableSeq
            return .cursorExpired(minAvailableSeq: seq ?? 0)
        case 413: return .batchTooLarge
        case 429:
            let retryAfter = errorBody?.retryAfterS ?? http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
            return .rateLimited(retryAfterSeconds: retryAfter)
        case 500...599: return .serverError(status: http.statusCode)
        default:
            // 未单列的 4xx（403/405/422 等）是客户端/语义错误：不可重试，
            // 不能落入 serverError 触发指数退避（§12 仅 429/5xx 退避）。
            return .badRequest(code: errorBody?.code,
                               message: errorBody?.message ?? "HTTP \(http.statusCode)")
        }
    }
}

// MARK: - SyncAPI 适配（同步协议 §4/§5）

extension APIClient: SyncAPI {
    struct SyncPushRequestBody: Encodable {
        let scope: SyncScope
        let mutations: [Mutation]
    }

    public func push(scope: SyncScope, mutations: [Mutation]) async throws -> PushBatchResult {
        do {
            return try await request(
                path: "/sync/push", method: "POST",
                body: SyncPushRequestBody(scope: scope, mutations: mutations),
                authorized: true
            )
        } catch {
            throw mapToSyncError(error)
        }
    }

    public func pull(scope: SyncScope, cursor: Int64, limit: Int) async throws -> PullPage {
        do {
            // catalog 域游标是全局版本号（§5.3），仍走同一端点（version 参数为同一语义）
            let cursorParam = scope == .catalog ? "version" : "cursor"
            return try await request(
                path: "/sync/pull", method: "GET",
                query: [
                    URLQueryItem(name: "scope", value: scope.rawValue),
                    URLQueryItem(name: cursorParam, value: String(cursor)),
                    URLQueryItem(name: "limit", value: String(min(limit, syncPullPageLimit))),
                ],
                body: nil as Empty?, authorized: true
            )
        } catch {
            throw mapToSyncError(error)
        }
    }

    private func mapToSyncError(_ error: Error) -> Error {
        guard let apiError = error as? APIError else { return error }
        switch apiError {
        case .cursorExpired(let seq): return SyncError.cursorExpired(minAvailableSeq: seq)
        case .unauthorized: return SyncError.tokenExpired
        case .rateLimited(let retryAfter): return SyncError.rateLimited(retryAfterSeconds: retryAfter)
        case .serverError(let status): return SyncError.serverError(status: status)
        case .transport(let message): return SyncError.transport(message)
        default: return error
        }
    }
}
