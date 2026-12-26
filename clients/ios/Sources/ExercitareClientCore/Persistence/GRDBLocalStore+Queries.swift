import Foundation
import GRDB

/// GRDBLocalStore 的读路径与本地复习写入（App 层 Repository 用）。
///
/// 读路径：payload JSON TEXT → 强类型模型（JSONCoding 宽松解码，§10）。
/// 写路径：本地复习评分（离线优先）——ReviewEngine 本地即时计算 + review_log
/// 落 PENDING 队列，服务端权威结果随后 sync 下行覆盖（openapi.yaml /review/today 注释）。
extension GRDBLocalStore {

    // MARK: - 读路径

    /// 宽松解码列表行：单行 payload 损坏跳过并计数日志（§10），
    /// 不让一条坏行拖垮整个列表（坏行多为中途写库中断/版本漂移，可由下行重建修复）。
    func lenientDecode<T: Decodable>(_ type: T.Type, texts: [String], table: String) -> [T] {
        let decoder = JSONCoding.makeDecoder()
        var skipped = 0
        let items = texts.compactMap { text -> T? in
            do {
                return try decoder.decode(T.self, from: Data(text.utf8))
            } catch {
                skipped += 1
                return nil
            }
        }
        if skipped > 0 {
            ClientLog.warning("\(table) 读路径跳过 \(skipped)/\(texts.count) 行损坏 payload")
        }
        return items
    }

    /// 全部未删除错题（浏览列表走本地库，§9.3 断网可用）。
    /// tagID 非空时按标签筛选：tag_ids 全量存于 payload JSON，
    /// 用 json_each 匹配（本地过滤，与服务端 GET /mistakes?tag_id 同一语义）。
    /// COLLATE NOCASE：下行 payload 是小写 uuid，而本地 updateLocalMistake 回写的
    /// payload 由 JSONEncoder 编码 UUID 默认大写，比较需大小写不敏感。
    public func fetchMistakes(tagID: UUID? = nil) async throws -> [Mistake] {
        try await dbQueue.read { db in
            let texts: [String]
            if let tagID {
                texts = try String.fetchAll(db, sql: """
                    SELECT payload FROM mistakes
                    WHERE deleted = 0 AND EXISTS (
                        SELECT 1 FROM json_each(mistakes.payload, '$.tag_ids')
                        WHERE json_each.value = ? COLLATE NOCASE
                    )
                    ORDER BY rowid DESC
                    """, arguments: [tagID.uuidString.lowercased()])
            } else {
                texts = try String.fetchAll(
                    db, sql: "SELECT payload FROM mistakes WHERE deleted = 0 ORDER BY rowid DESC"
                )
            }
            return lenientDecode(Mistake.self, texts: texts, table: "mistakes")
        }
    }

    /// 单条错题按 id 重读（CaptureView OCR 状态轮询：syncNow 后重读本地库）
    public func fetchMistake(id: UUID) async throws -> Mistake? {
        try await dbQueue.read { db in
            guard let text = try String.fetchOne(
                db, sql: "SELECT payload FROM mistakes WHERE id = ? AND deleted = 0",
                arguments: [id.uuidString.lowercased()]
            ) else { return nil }
            return try JSONCoding.makeDecoder().decode(Mistake.self, from: Data(text.utf8))
        }
    }

    /// 今日复习队列：到期 plan JOIN mistake（本地生成，算法与服务端一致）
    public func fetchDueReviewItems(now: Date = Date(), limit: Int = 50) async throws -> [TodayReviewItem] {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT p.payload AS plan_payload, m.payload AS mistake_payload
                FROM review_plans p
                JOIN mistakes m ON m.id = p.mistake_id
                WHERE p.next_review_at <= ? AND m.deleted = 0
                ORDER BY p.next_review_at ASC
                LIMIT ?
                """, arguments: [ISODate.string(now), limit])
            return rows.compactMap { row -> TodayReviewItem? in
                let planText: String = row["plan_payload"]
                let mistakeText: String = row["mistake_payload"]
                let decoder = JSONCoding.makeDecoder()
                // 单行损坏跳过（§10 宽松），不拖垮整个复习队列
                guard let plan = try? decoder.decode(ReviewPlan.self, from: Data(planText.utf8)),
                      let mistake = try? decoder.decode(Mistake.self, from: Data(mistakeText.utf8)) else {
                    ClientLog.warning("review_plans/mistakes 读路径跳过损坏行（plan=\(planText.prefix(64))…）")
                    return nil
                }
                return TodayReviewItem(plan: plan, mistake: mistake)
            }
        }
    }

    // MARK: - 标签读路径（user_data 域一等实体，§7；浏览走本地库，断网可用 §9.3）

    /// 全部标签（系统预置 + 用户自定义），按 sort_order + name 排序
    public func fetchTags() async throws -> [Tag] {
        try await dbQueue.read { db in
            let texts = try String.fetchAll(
                db, sql: "SELECT payload FROM tags ORDER BY sort_order ASC, name ASC, id ASC"
            )
            return lenientDecode(Tag.self, texts: texts, table: "tags")
        }
    }

    // MARK: - 标签本地管理（离线优先：本地落库 PENDING + mutation 入队，§4.1）

    /// tag 上行 mutation payload（对齐 services/mistake 的 tagPayload：
    /// name/type/sort_order；create 与 update 同一结构，§4.1 全量字段语义）。
    private static func tagMutationPayload(name: String, type: String, sortOrder: Int) -> JSONValue {
        .object([
            "name": .string(name),
            "type": .string(type),
            "sort_order": .int(Int64(sortOrder)),
        ])
    }

    /// 标签名校验（对齐服务端）：trim 后 1-20 字符且无控制字符
    private static func normalizedTagName(_ raw: String) throws -> String {
        guard let name = TagRules.normalizedName(raw) else { throw TagRules.Violation.nameInvalid }
        return name
    }

    /// 名称大小写不敏感唯一（含系统预置）；excluding 为重命名自身
    private static func requireUniqueTagName(_ db: Database, name: String, excluding id: String? = nil) throws {
        let rows = try Row.fetchAll(db, sql: "SELECT id, name FROM tags")
        let clash = rows.contains { row in
            let rowID: String = row["id"]
            let rowName: String = row["name"]
            return rowID != id && rowName.lowercased() == name.lowercased()
        }
        if clash { throw TagRules.Violation.nameDuplicate }
    }

    /// 读 tags 行并解码；系统预置标签客户端不可改/删（§7），store 层兜底拒绝
    /// （UI 对预置标签已禁用编辑删除，这里是双保险）。
    private func requireEditableTag(_ db: Database, idText: String) throws -> (tag: Tag, baseSeq: Int64) {
        guard let row = try Row.fetchOne(
            db, sql: "SELECT payload, sync_seq FROM tags WHERE id = ?", arguments: [idText]
        ) else {
            throw DatabaseError(resultCode: .SQLITE_CONSTRAINT,
                                message: "tags 不存在: \(idText)")
        }
        let payloadText: String = row["payload"]
        let tag = try JSONCoding.makeDecoder().decode(Tag.self, from: Data(payloadText.utf8))
        guard !tag.isSystem else {
            throw TagRules.Violation.readonly
        }
        return (tag, row["sync_seq"])
    }

    /// 新建自定义标签（单事务，对齐 createLocalMistake 模式）：
    /// 1. tags INSERT（type="CUSTOM"，sort_order 取当前最大 +1 排到末尾；
    ///    payload 带 is_system=false，sync_status=PENDING）
    /// 2. mutations 入队（scope=user_data, entity_type="tag", op=create，
    ///    payload 对齐服务端 tagPayload）
    @discardableResult
    public func createLocalTag(id: UUID = UUID(), name: String, now: Date = Date()) async throws -> Tag {
        let normalized = try Self.normalizedTagName(name)
        return try await dbQueue.write { db in
            try Self.requireUniqueTagName(db, name: normalized)
            let decoder = JSONCoding.makeDecoder()
            let customCount = try String.fetchAll(db, sql: "SELECT payload FROM tags").filter {
                (try? decoder.decode(Tag.self, from: Data($0.utf8)))?.isSystem == false
            }.count
            guard customCount < TagRules.maxTagsPerUser else { throw TagRules.Violation.limitExceeded }
            let maxSort = try Int64.fetchOne(db, sql: "SELECT MAX(sort_order) FROM tags") ?? -1
            let tag = Tag(id: id, name: normalized, type: "CUSTOM", sortOrder: Int(maxSort + 1),
                          isSystem: false, createdAt: now, updatedAt: now)
            let data = try JSONCoding.makeEncoder().encode(tag)
            try db.execute(sql: """
                INSERT INTO tags (id, name, sort_order, payload, sync_status, sync_seq, local_updated_at)
                VALUES (?, ?, ?, ?, 'PENDING', 0, ?)
                """, arguments: [id.uuidString.lowercased(), tag.name, tag.sortOrder,
                                 String(decoding: data, as: UTF8.self), ISODate.string(now)])
            let mutation = Mutation(
                entityType: "tag", entityID: id, op: .create,
                clientUpdatedAt: now,
                payload: Self.tagMutationPayload(name: tag.name, type: "CUSTOM", sortOrder: tag.sortOrder)
            )
            try insertMutation(db, mutation: mutation, scope: .userData)
            return tag
        }
    }

    /// 重命名自定义标签（单事务）：payload 回写 + sync_status=PENDING +
    /// op=update mutation 入队（base_seq 取本地已知的该实体最大 sync_seq，
    /// 对齐 updateLocalMistake 模式；服务端 update 只取 name/sort_order）。
    @discardableResult
    public func renameLocalTag(id: UUID, name: String, now: Date = Date()) async throws -> Tag {
        let normalized = try Self.normalizedTagName(name)
        return try await dbQueue.write { db in
            let idText = id.uuidString.lowercased()
            let (tag0, baseSeq) = try requireEditableTag(db, idText: idText)
            try Self.requireUniqueTagName(db, name: normalized, excluding: idText)
            var tag = tag0
            tag.name = normalized
            tag.updatedAt = now
            let data = try JSONCoding.makeEncoder().encode(tag)
            try db.execute(sql: """
                UPDATE tags SET name = ?, payload = ?, sync_status = 'PENDING', local_updated_at = ?
                WHERE id = ?
                """, arguments: [tag.name, String(decoding: data, as: UTF8.self),
                                 ISODate.string(now), idText])
            let mutation = Mutation(
                entityType: "tag", entityID: id, op: .update,
                baseSeq: baseSeq, clientUpdatedAt: now,
                payload: Self.tagMutationPayload(name: tag.name, type: tag.type ?? "CUSTOM",
                                                 sortOrder: tag.sortOrder)
            )
            try insertMutation(db, mutation: mutation, scope: .userData)
            return tag
        }
    }

    /// 删除自定义标签（单事务）：本地行删除 + op=delete mutation 入队（无 payload；
    /// 服务端软删记 tombstone，其他端经下行 op=delete 事件删本地行，
    /// tombstone 可被更新的 update 复活）。错题上的引用由服务端
    /// mistake_tags 关联语义处理，本地错题列表经下次下行对齐。
    public func deleteLocalTag(id: UUID, now: Date = Date()) async throws {
        try await dbQueue.write { db in
            let idText = id.uuidString.lowercased()
            let (_, baseSeq) = try requireEditableTag(db, idText: idText)
            try db.execute(sql: "DELETE FROM tags WHERE id = ?", arguments: [idText])
            // 乐观摘除错题上的引用（服务端删标签会推进这些错题的 sync_seq，下行再对齐）
            let affected = try String.fetchAll(db, sql: """
                SELECT id FROM mistakes WHERE EXISTS (
                    SELECT 1 FROM json_each(mistakes.payload, '$.tag_ids')
                    WHERE json_each.value = ? COLLATE NOCASE)
                """, arguments: [idText])
            for mistakeID in affected {
                guard let text = try String.fetchOne(db, sql: "SELECT payload FROM mistakes WHERE id = ?", arguments: [mistakeID]),
                      var mistake = try? JSONCoding.makeDecoder().decode(Mistake.self, from: Data(text.utf8)) else { continue }
                mistake.tagIDs = (mistake.tagIDs ?? []).filter { $0 != id }
                let data = try JSONCoding.makeEncoder().encode(mistake)
                try db.execute(sql: "UPDATE mistakes SET payload = ? WHERE id = ?",
                               arguments: [String(decoding: data, as: UTF8.self), mistakeID])
            }
            let mutation = Mutation(
                entityType: "tag", entityID: id, op: .delete,
                baseSeq: baseSeq, clientUpdatedAt: now
            )
            try insertMutation(db, mutation: mutation, scope: .userData)
        }
    }

    // MARK: - catalog 读路径（知识体系仅下行，§7；浏览走本地库，断网可用 §9.3）

    /// 全部学科（按 sort_order 排序）
    public func fetchSubjects() async throws -> [Subject] {
        try await dbQueue.read { db in
            let texts = try String.fetchAll(db, sql: "SELECT payload FROM subjects")
            let subjects = lenientDecode(Subject.self, texts: texts, table: "subjects")
            return subjects.sorted { ($0.sortOrder ?? .max, $0.id) < ($1.sortOrder ?? .max, $1.id) }
        }
    }

    /// 本地已同步的教材版本（catalog 下行；断网时设置页的只读兜底）
    public func fetchCurricula() async throws -> [Curriculum] {
        try await dbQueue.read { db in
            let texts = try String.fetchAll(db, sql: "SELECT payload FROM curricula")
            return lenientDecode(Curriculum.self, texts: texts, table: "curricula")
                .sorted { ($0.subjectID, $0.sortOrder ?? .max, $0.id) < ($1.subjectID, $1.sortOrder ?? .max, $1.id) }
        }
    }

    /// 离线版跨教材映射：kp_mappings 每对只存一行、按对称处理；已弃用教材的对端过滤，
    /// 对端必须在本地 knowledge_points 中存在，EQUIVALENT 优先、weight 降序。
    public func fetchKnowledgeMappings(kpID: Int64) async throws -> KnowledgePointMappings {
        try await dbQueue.read { db in
            let texts = try String.fetchAll(
                db, sql: "SELECT payload FROM kp_mappings WHERE from_kp = ? OR to_kp = ?",
                arguments: [kpID, kpID])
            let records = lenientDecode(KnowledgeMappingRecord.self, texts: texts, table: "kp_mappings")
            let deprecated = Set(lenientDecode(
                Curriculum.self,
                texts: try String.fetchAll(db, sql: "SELECT payload FROM curricula"),
                table: "curricula"
            ).filter(\.deprecated).map(\.id))
            var mappings: [KnowledgePointMapping] = []
            for record in records {
                let other = record.fromKp == kpID ? record.toKp : record.fromKp
                guard other != kpID,
                      let text = try String.fetchOne(
                        db, sql: "SELECT payload FROM knowledge_points WHERE id = ?",
                        arguments: [String(other)]),
                      let point = lenientDecode(KnowledgePoint.self, texts: [text], table: "knowledge_points").first
                else { continue }
                if let curriculumID = point.curriculumID, deprecated.contains(curriculumID) { continue }
                mappings.append(KnowledgePointMapping(kp: point, relation: record.relation, weight: record.weight))
            }
            return KnowledgePointMappings(kpID: kpID, mappings: mappings).sorted()
        }
    }

    /// 学科 → 知识点树（parent_id 自关联展开的本地版，等价 proto KnowledgeNode 树）。
    /// 父节点缺失的点挂到顶级（宽松兜底，不丢数据，§10）。
    /// 建树带 visited 祖先集合防环——下行数据异常出现 parent_id 环时截断循环分支，
    /// 不做无限递归（§10：损坏数据降级不丢其余数据）。
    public func fetchKnowledgeTree() async throws -> [SubjectTree] {
        try await dbQueue.read { db in
            let subjects = lenientDecode(
                Subject.self,
                texts: try String.fetchAll(db, sql: "SELECT payload FROM subjects"),
                table: "subjects"
            ).sorted { ($0.sortOrder ?? .max, $0.id) < ($1.sortOrder ?? .max, $1.id) }
            let points = lenientDecode(
                KnowledgePoint.self,
                texts: try String.fetchAll(db, sql: "SELECT payload FROM knowledge_points"),
                table: "knowledge_points"
            )
            let byID = Dictionary(points.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

            func buildTree(for subject: Subject) -> SubjectTree {
                let owned = points.filter { $0.subjectID == subject.id }
                let childrenOf = Dictionary(grouping: owned) { $0.parentID }
                func node(_ point: KnowledgePoint, ancestors: Set<Int64>) -> KnowledgeNode {
                    var path = ancestors
                    path.insert(point.id)
                    let children = (childrenOf[point.id] ?? [])
                        .sorted(by: Self.kpSort)
                        .filter { !path.contains($0.id) }  // 防环：祖先已出现的分支截断
                        .map { node($0, ancestors: path) }
                    return KnowledgeNode(point: point, children: children)
                }
                // 顶级：parent_id 为空，或父节点不在本学科（宽松兜底）
                let roots = owned
                    .filter { $0.parentID == nil || byID[$0.parentID!]?.subjectID != subject.id }
                    .sorted(by: Self.kpSort)
                    .map { node($0, ancestors: []) }
                var tree = roots
                // 纯环（环内每点的父都在本学科）到不了任何 root，会被静默丢掉——
                // 逐个捞起作为附加顶级节点，递归带祖先集合截断环（§10 不丢数据）
                var seen = Set<Int64>()
                func collect(_ n: KnowledgeNode) {
                    seen.insert(n.point.id)
                    n.children.forEach(collect)
                }
                tree.forEach(collect)
                for point in owned.sorted(by: Self.kpSort) where !seen.contains(point.id) {
                    let extra = node(point, ancestors: [])
                    ClientLog.warning("knowledge_points 检出 parent_id 环，点 \(point.id) 提为顶级节点")
                    collect(extra)
                    tree.append(extra)
                }
                return SubjectTree(subject: subject, roots: tree)
            }
            return subjects.map(buildTree(for:))
        }
    }

    /// 本地知识点关联边（catalog 下行，断网可用）
    public func fetchKnowledgeEdges() async throws -> [KnowledgeEdge] {
        try await dbQueue.read { db in
            lenientDecode(
                KnowledgeEdge.self,
                texts: try String.fetchAll(db, sql: "SELECT payload FROM knowledge_edges"),
                table: "knowledge_edges"
            ).sorted { $0.id < $1.id }
        }
    }

    /// 知识点排序：sort_order 优先，id 兜底
    private static func kpSort(_ a: KnowledgePoint, _ b: KnowledgePoint) -> Bool {
        (a.sortOrder ?? .max, a.id) < (b.sortOrder ?? .max, b.id)
    }

    /// 本地染色统计：kp_id → 错题数/未掌握数。
    /// 用 mistakes 表的 kp_ids + mastery 本地计算（断网可用，§9.3）；
    /// 服务端 GetTree 的染色是权威（WEAK 由 weakness_score 判定），本方法仅离线降级版。
    public func fetchKnowledgeOverlayStats() async throws -> [Int64: KnowledgeOverlayStat] {
        try await dbQueue.read { db in
            let texts = try String.fetchAll(
                db, sql: "SELECT payload FROM mistakes WHERE deleted = 0"
            )
            var counts: [Int64: (total: Int, unmastered: Int)] = [:]
            for text in texts {
                guard let payload = try? Self.decodePayload(text),
                      case .array(let kpIDs) = payload["kp_ids"] else { continue }
                // 归档错题不计入知识点关联数/掌握度统计
                if let archivedAt = payload["archived_at"], archivedAt != .null { continue }
                let mastered = payload["mastery"]?.stringValue == "MASTERED"
                for kpValue in kpIDs {
                    guard let kpID = kpValue.intValue else { continue }
                    var entry = counts[kpID] ?? (0, 0)
                    entry.total += 1
                    if !mastered { entry.unmastered += 1 }
                    counts[kpID] = entry
                }
            }
            return counts.mapValues {
                KnowledgeOverlayStat(mistakeCount: $0.total, unmasteredCount: $0.unmastered)
            }
        }
    }

    // MARK: - 死信查询（§9.2：FAILED 死信 UI 角标 + 手动重试/丢弃）

    /// 全部死信 mutation（status=DEAD），按发生时间升序
    public func fetchDeadMutations() async throws -> [DeadMutation] {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT mutation_id, scope, entity_type, entity_id, op, client_updated_at, error_code, error_message
                FROM mutations WHERE status = 'DEAD'
                ORDER BY client_updated_at ASC, mutation_id ASC
                """)
            return rows.compactMap { row -> DeadMutation? in
                let mutationIDText: String = row["mutation_id"]
                let scopeText: String = row["scope"]
                let opText: String = row["op"]
                let updatedAtText: String = row["client_updated_at"]
                guard let mutationID = UUID(uuidString: mutationIDText),
                      let scope = SyncScope(rawValue: scopeText),
                      let op = MutationOp(rawValue: opText),
                      let updatedAt = ISODate.date(updatedAtText) else { return nil }
                return DeadMutation(
                    mutationID: mutationID,
                    scope: scope,
                    entityType: row["entity_type"],
                    entityID: row["entity_id"],
                    op: op,
                    clientUpdatedAt: updatedAt,
                    errorCode: row["error_code"],
                    errorMessage: row["error_message"]
                )
            }
        }
    }

    // MARK: - 录入（离线优先：本地插入 PENDING + mutation 入队，§4.1）

    public func validateCatalogSelection(subjectID: Int, kpIDs: [Int64] = []) async throws {
        try await dbQueue.read { db in
            guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM subjects WHERE id = ?)",
                                    arguments: [String(subjectID)]) == true else {
                throw CatalogSelectionError.unavailableSubject
            }
            for id in Set(kpIDs) {
                guard try Bool.fetchOne(
                    db, sql: "SELECT EXISTS(SELECT 1 FROM knowledge_points WHERE id = ? AND subject_id = ?)",
                    arguments: [String(id), subjectID]
                ) == true else {
                    throw CatalogSelectionError.invalidKnowledgePoint
                }
            }
        }
    }

    /// mistake 上行 mutation payload（对齐 services/mistake 的 mistakePayload 全量字段：
    /// subject_id/content/source/difficulty/kp_ids/tag_ids；create 与 update 同一结构，§4.1）。
    /// content 经 JSONValue 中转保持 wire 键。
    static func mistakeMutationPayload(
        subjectID: Int,
        content: MistakeContent,
        source: String?,
        difficulty: Int?,
        kpIDs: [Int64],
        tagIDs: [UUID],
        archived: Bool? = nil
    ) throws -> JSONValue {
        let contentData = try JSONCoding.makeEncoder().encode(content)
        let contentValue = try JSONDecoder().decode(JSONValue.self, from: contentData)
        var fields: [String: JSONValue] = [
            "subject_id": .int(Int64(subjectID)),
            "content": contentValue,
            "kp_ids": .array(kpIDs.map { .int($0) }),
            "tag_ids": .array(tagIDs.map { .string($0.uuidString.lowercased()) }),
        ]
        if let archived { fields["archived"] = .bool(archived) }
        if let source { fields["source"] = .string(source) }
        if let difficulty { fields["difficulty"] = .int(Int64(difficulty)) }
        return .object(fields)
    }

    /// 拍照/导入或手动新建的一次完整落库（单事务；content 缺省时沿用拍照图片题干）：
    /// 1. mistakes 纯 INSERT（payload 含 content.images=[objectKey]、ocr_status="NONE"、
    ///    mastery 默认 UNMASTERED，对齐 Mistake 模型默认值与服务端下行格式）；
    ///    不用 upsert——下行的 ON CONFLICT 会把 deleted 归 0、覆盖 sync_status，
    ///    本地新建已存在同 id 行时视为幂等成功，直接返回现有记录。
    /// 2. mutations 入队（scope=user_data, entity_type="mistake", op=create，
    ///    payload 对齐 services/mistake 的 mistakePayload：
    ///    {"subject_id":int,"content":{"stem_text":"","images":[...]},
    ///     "source":"capture","difficulty":int,"kp_ids":[],"tag_ids":[]}）。
    /// 随后 SyncEngine 上行；服务端 OCR 结果经下行回写（ocr_status NONE→RECOGNIZING→DONE）。
    @discardableResult
    public func createLocalMistake(
        id: UUID = UUID(),
        subjectID: Int,
        imageObjectKeys: [String],
        content: MistakeContent? = nil,
        source: String? = "capture",
        difficulty: Int? = nil,
        kpIDs: [Int64] = [],
        tagIDs: [UUID] = [],
        now: Date = Date()
    ) async throws -> Mistake {
        try await dbQueue.write { db in
            let idText = id.uuidString.lowercased()
            // 幂等：同 id 已入库（重试/双击）直接返回现有记录，不重复入队
            if let existing = try String.fetchOne(
                db, sql: "SELECT payload FROM mistakes WHERE id = ?", arguments: [idText]
            ) {
                return try JSONCoding.makeDecoder().decode(Mistake.self, from: Data(existing.utf8))
            }

            let mistake = Mistake(
                id: id,
                subjectID: subjectID,
                content: content ?? MistakeContent(stemText: "", images: imageObjectKeys),
                mastery: .unmastered,
                // 注意：OCRStatus? 形参下 ".none" 会命中 Optional.none（nil），必须显式限定
                ocrStatus: OCRStatus.none,
                source: source,
                difficulty: difficulty,
                tagIDs: tagIDs,
                kpIDs: kpIDs,
                createdAt: now,
                updatedAt: now
            )
            let mistakeData = try JSONCoding.makeEncoder().encode(mistake)
            try db.execute(sql: """
                INSERT INTO mistakes (id, subject_id, difficulty, payload, sync_status, sync_seq, deleted, local_updated_at)
                VALUES (?, ?, ?, ?, 'PENDING', 0, 0, ?)
                """, arguments: [idText, subjectID, difficulty.map { Int64($0) },
                                 String(decoding: mistakeData, as: UTF8.self),
                                 ISODate.string(now)])

            // 上行 payload 是 mistakePayload（非完整实体），create/update 同一结构（§4.1）
            let mutation = Mutation(
                entityType: "mistake", entityID: id, op: .create,
                clientUpdatedAt: now,
                payload: try Self.mistakeMutationPayload(
                    subjectID: subjectID, content: mistake.content, source: source,
                    difficulty: difficulty, kpIDs: kpIDs, tagIDs: tagIDs
                )
            )
            try insertMutation(db, mutation: mutation, scope: .userData)

            return try JSONCoding.makeDecoder().decode(Mistake.self, from: mistakeData)
        }
    }

    // MARK: - 错题本地编辑（离线优先，§4.1：SYNCED → PENDING + update mutation 入队）

    /// 错题编辑（题干/答案/解析/难度等）的单事务落库：
    /// 1. mistakes payload 回写 + subject_id/difficulty 索引列 + sync_status=PENDING
    ///    + local_updated_at（本地库 SSOT，保存后视图即时反映本地修改）
    /// 2. mutations 入队 op=update（scope=user_data），payload 对齐 mistakePayload
    ///    全量字段语义（§4.1 非字段级 diff），base_seq 取本地已知的该实体最大 sync_seq
    /// 上行由 SyncScheduler 30s 防抖驱动（§9.1）；冲突按 §6.3 快照 + 服务端覆盖收敛。
    @discardableResult
    public func updateLocalMistake(_ mistake: Mistake, now: Date = Date()) async throws -> Mistake {
        try await dbQueue.write { db in
            if (mistake.tagIDs?.count ?? 0) > TagRules.maxTagsPerMistake { throw TagRules.Violation.limitPerMistake }
            let idText = mistake.id.uuidString.lowercased()
            guard let row = try Row.fetchOne(
                db, sql: "SELECT sync_seq FROM mistakes WHERE id = ? AND deleted = 0",
                arguments: [idText]
            ) else {
                throw DatabaseError(resultCode: .SQLITE_CONSTRAINT,
                                    message: "mistakes 不存在: \(idText)")
            }
            let baseSeq: Int64 = row["sync_seq"]

            let data = try JSONCoding.makeEncoder().encode(mistake)
            try db.execute(sql: """
                UPDATE mistakes SET payload = ?, subject_id = ?, difficulty = ?,
                    sync_status = 'PENDING', local_updated_at = ?
                WHERE id = ?
                """, arguments: [String(decoding: data, as: UTF8.self), mistake.subjectID,
                                 mistake.difficulty.map { Int64($0) }, ISODate.string(now), idText])

            let mutation = Mutation(
                entityType: "mistake", entityID: mistake.id, op: .update,
                baseSeq: baseSeq, clientUpdatedAt: now,
                payload: try Self.mistakeMutationPayload(
                    subjectID: mistake.subjectID, content: mistake.content,
                    source: mistake.source, difficulty: mistake.difficulty,
                    kpIDs: mistake.kpIDs ?? [], tagIDs: mistake.tagIDs ?? [],
                    archived: mistake.isArchived
                )
            )
            try insertMutation(db, mutation: mutation, scope: .userData)

            return mistake
        }
    }

    public func deleteLocalMistake(id: UUID, now: Date = Date()) async throws {
        try await dbQueue.write { db in
            let idText = id.uuidString.lowercased()
            guard let baseSeq = try Int64.fetchOne(
                db, sql: "SELECT sync_seq FROM mistakes WHERE id = ? AND deleted = 0", arguments: [idText]
            ) else {
                throw DatabaseError(resultCode: .SQLITE_CONSTRAINT, message: "mistakes 不存在: \(idText)")
            }
            try db.execute(
                sql: "UPDATE mistakes SET deleted = 1, sync_status = 'PENDING', local_updated_at = ? WHERE id = ?",
                arguments: [ISODate.string(now), idText]
            )
            try insertMutation(
                db,
                mutation: Mutation(entityType: "mistake", entityID: id, op: .delete,
                                   baseSeq: baseSeq, clientUpdatedAt: now),
                scope: .userData
            )
        }
    }

    // MARK: - 历史版本（local_snapshots，§6.3 冲突时本地被覆盖版本，保留 7 天）

    /// 错题历史版本：按快照时间倒序，只读展示（快照时间 + 题干摘要 + 覆盖它的 sync_seq）。
    /// entity_type 兼容 "mistake"/"mistakes" 两种写法（§10 宽松）。
    public func fetchMistakeSnapshots(mistakeID: UUID) async throws -> [LocalSnapshot] {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, entity_type, entity_id, payload, overwritten_by_seq, created_at
                FROM local_snapshots
                WHERE entity_type IN ('mistake', 'mistakes') AND entity_id = ?
                ORDER BY created_at DESC, id DESC
                """, arguments: [mistakeID.uuidString.lowercased()])
            return rows.compactMap { row -> LocalSnapshot? in
                let createdAtText: String = row["created_at"]
                let payloadText: String = row["payload"]
                guard let createdAt = ISODate.date(createdAtText),
                      let payload = try? Self.decodePayload(payloadText) else { return nil }
                return LocalSnapshot(
                    id: row["id"],
                    entityType: row["entity_type"],
                    entityID: row["entity_id"],
                    payload: payload,
                    overwrittenBySeq: row["overwritten_by_seq"],
                    createdAt: createdAt
                )
            }
        }
    }

    /// OCR 确认（在线动作，/mistakes/{id}/confirm-ocr 成功后）的本地回写：
    /// content/ocr_status 以服务端返回为准 + 标 SYNCED。
    /// 不触碰 mutations 队列——confirm 不是本地编辑；若该错题的 create 仍在
    /// PENDING，其 payload 已随队列快照独立上行，分歧由后续下行按 §6 收敛。
    public func applyConfirmedMistake(_ mistake: Mistake, now: Date = Date()) async throws {
        let data = try JSONCoding.makeEncoder().encode(mistake)
        try await dbQueue.write { db in
            try db.execute(sql: """
                UPDATE mistakes SET payload = ?, sync_status = 'SYNCED', local_updated_at = ?
                WHERE id = ?
                """, arguments: [String(decoding: data, as: UTF8.self), ISODate.string(now),
                                 mistake.id.uuidString.lowercased()])
        }
    }

    /// OCR 命中既有错题：丢弃本次候选及其待上行创建，保留服务端返回的既有记录。
    public func applyDuplicateOcrConfirmation(_ mistake: Mistake, candidateID: UUID, now: Date = Date()) async throws {
        let data = try JSONCoding.makeEncoder().encode(mistake)
        try await dbQueue.write { db in
            let existingID = mistake.id.uuidString.lowercased()
            let discardedID = candidateID.uuidString.lowercased()
            try db.execute(sql: """
                DELETE FROM mutations WHERE scope = 'user_data'
                    AND entity_type IN ('mistake', 'mistakes') AND entity_id = ?
                """, arguments: [discardedID])
            try db.execute(sql: "DELETE FROM mistakes WHERE id = ?", arguments: [discardedID])
            let syncSeq = try Int64.fetchOne(db, sql: "SELECT sync_seq FROM mistakes WHERE id = ?",
                                             arguments: [existingID]) ?? 0
            try db.execute(sql: """
                INSERT INTO mistakes (id, subject_id, difficulty, payload, sync_status, sync_seq, deleted, local_updated_at)
                VALUES (?, ?, ?, ?, 'SYNCED', ?, 0, ?)
                ON CONFLICT(id) DO UPDATE SET
                    subject_id = excluded.subject_id,
                    difficulty = excluded.difficulty,
                    payload = excluded.payload,
                    sync_status = 'SYNCED',
                    deleted = 0,
                    local_updated_at = excluded.local_updated_at
                """, arguments: [existingID, mistake.subjectID, mistake.difficulty.map { Int64($0) },
                                 String(decoding: data, as: UTF8.self), syncSeq, ISODate.string(now)])
        }
    }

    // MARK: - 本地复习评分（离线优先）

    /// 一次本地评分的完整落库（单事务）：
    /// 1. ReviewEngine 本地计算新状态，回写 review_plans（本地即时反馈；
    ///    review_plans 服务端权威，下次 sync 下行以服务端为准，§6.1）
    /// 2. review_logs 追加（sync_status=PENDING）
    /// 3. mutations 入队（entity_type=review_logs，op=create，append-only 上行 §7）
    @discardableResult
    public func recordLocalReview(
        planID: UUID,
        mistakeID: UUID,
        grade: Grade,
        durationMS: Int? = nil,
        now: Date = Date()
    ) async throws -> ReviewEngine.State {
        try await dbQueue.write { db in
            guard let planText = try String.fetchOne(
                db, sql: "SELECT payload FROM review_plans WHERE id = ?",
                arguments: [planID.uuidString.lowercased()]
            ) else {
                throw DatabaseError(resultCode: .SQLITE_CONSTRAINT,
                                    message: "review_plans 不存在: \(planID)")
            }
            var plan = try JSONCoding.makeDecoder().decode(ReviewPlan.self, from: Data(planText.utf8))

            let current = ReviewEngine.State(
                intervalDays: plan.intervalDays,
                easeFactor: plan.easeFactor,
                reviewCount: plan.reviewCount,
                lapseCount: plan.lapseCount,
                consecutiveRemembered: plan.consecutiveRemembered ?? 0,
                mastery: plan.mastery ?? .reviewing
            )
            let next = ReviewEngine.schedule(current, grade: grade)

            // 1. 回写 plan（本地视图）
            plan.intervalDays = next.intervalDays
            plan.easeFactor = next.easeFactor
            plan.reviewCount = next.reviewCount
            plan.lapseCount = next.lapseCount
            plan.consecutiveRemembered = next.consecutiveRemembered
            plan.mastery = next.mastery
            plan.nextReviewAt = now.addingTimeInterval(next.intervalDays * ReviewEngine.secondsPerDay)
            let planData = try JSONCoding.makeEncoder().encode(plan)
            try db.execute(sql: """
                UPDATE review_plans SET payload = ?, next_review_at = ? WHERE id = ?
                """, arguments: [
                    String(decoding: planData, as: UTF8.self),
                    ISODate.string(plan.nextReviewAt),
                    planID.uuidString.lowercased(),
                ])

            // 2+3. review_log 落库 + 上行队列
            let log = ReviewLog(planID: planID, mistakeID: mistakeID, grade: grade,
                                durationMS: durationMS, reviewedAt: now)
            let logData = try JSONCoding.makeEncoder().encode(log)
            let logText = String(decoding: logData, as: UTF8.self)
            try db.execute(sql: """
                INSERT INTO review_logs (id, plan_id, mistake_id, payload, sync_status, sync_seq)
                VALUES (?, ?, ?, ?, 'PENDING', 0)
                """, arguments: [
                    log.id.uuidString.lowercased(),
                    planID.uuidString.lowercased(),
                    mistakeID.uuidString.lowercased(),
                    logText,
                ])
            let payloadValue = try JSONDecoder().decode(JSONValue.self, from: logData)
            let mutation = Mutation(entityType: "review_logs", entityID: log.id,
                                    op: .create, clientUpdatedAt: now, payload: payloadValue)
            try insertMutation(db, mutation: mutation, scope: .reviewData)

            return next
        }
    }
}
