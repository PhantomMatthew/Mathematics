import Foundation

/// 答题记录器：答题模式下收集每题作答文本与作答耗时，交卷时生成提交载荷
/// （POST /practice/sets/{id}/answers，openapi.yaml）。
///
/// 用法（视图层逐题模式）：
/// - 题目出现时 `begin(itemID:at:)` 开始计时，离开时 `end(itemID:at:)` 累计耗时；
///   同一题多次进出会累加时长。
/// - 选择题/主观题作答统一走 `setAnswer(itemID:text:)`。
/// - 交卷 `payload(itemIDs:)` 按题目顺序输出；未作答的题以空字符串提交
///   （user_answer 为必填字段）。
public struct PracticeAnswerSheet: Sendable {
    /// 单题提交载荷（wire 键 snake_case）
    public struct Answer: Codable, Hashable, Sendable {
        public var itemID: UUID
        public var userAnswer: String
        public var durationMS: Int?
        /// 幂等锚点：草稿首次编辑时生成，存续期间稳定；重试/双击复用同一 id，服务端按它去重
        public var attemptID: UUID

        public init(itemID: UUID, userAnswer: String, durationMS: Int? = nil, attemptID: UUID = UUID()) {
            self.itemID = itemID
            self.userAnswer = userAnswer
            self.durationMS = durationMS
            self.attemptID = attemptID
        }

        enum CodingKeys: String, CodingKey {
            case itemID = "item_id"
            case userAnswer = "user_answer"
            case durationMS = "duration_ms"
            case attemptID = "attempt_id"
        }
    }

    /// item_id → 作答文本（选择题存选项 key，主观题存文本）
    public private(set) var answers: [UUID: String] = [:]
    /// item_id → 累计作答毫秒
    private var durationsMS: [UUID: Int] = [:]
    /// item_id → 本次计时起点（begin 后 end 前）
    private var startedAt: [UUID: Date] = [:]
    /// item_id → 幂等锚点 attempt_id（首次作答时生成；清空重答保持不变，服务端只认首次）
    private var attemptIDs: [UUID: UUID] = [:]

    public init() {}

    /// 已作答题数（非空文本计）
    public var answeredCount: Int {
        answers.values.filter { !$0.isEmpty }.count
    }

    public func answer(for itemID: UUID) -> String? {
        answers[itemID]
    }

    /// 开始/继续计时（重复调用以最后一次起点为准）
    public mutating func begin(itemID: UUID, at now: Date = Date()) {
        startedAt[itemID] = now
    }

    /// 结束一段计时并累计耗时（未 begin 则忽略）
    public mutating func end(itemID: UUID, at now: Date = Date()) {
        guard let start = startedAt.removeValue(forKey: itemID) else { return }
        let elapsed = max(0, Int(now.timeIntervalSince(start) * 1000))
        durationsMS[itemID, default: 0] += elapsed
    }

    public mutating func setAnswer(itemID: UUID, text: String) {
        answers[itemID] = text
        if attemptIDs[itemID] == nil {
            attemptIDs[itemID] = UUID()
        }
    }

    /// 交卷载荷：按给定题目顺序输出；未作答题提交空串；仍在计时的题按 now 结算。
    /// 每题附带 attempt_id（未作答的题在此补生成，生成后稳定，重试交卷复用同一 id）。
    public mutating func payload(itemIDs: [UUID], at now: Date = Date()) -> [Answer] {
        itemIDs.map { itemID in
            var total = durationsMS[itemID] ?? 0
            if let start = startedAt[itemID] {
                total += max(0, Int(now.timeIntervalSince(start) * 1000))
            }
            let attemptID = attemptIDs[itemID] ?? {
                let id = UUID()
                attemptIDs[itemID] = id
                return id
            }()
            return Answer(
                itemID: itemID,
                userAnswer: answers[itemID] ?? "",
                durationMS: total > 0 ? total : nil,
                attemptID: attemptID
            )
        }
    }
}
