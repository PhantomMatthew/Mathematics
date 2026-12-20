import Foundation
import ExercitareClientCore

/// 预览与开发用的 mock 服务（Xcode Preview 注入，不触网）。
enum MockServices {

    final class Auth: AuthService, @unchecked Sendable {
        var shouldFail = false
        /// 预览演示注销冷静期的手机号前缀（如 13900000000）：首次登录抛 accountCooling，
        /// 用户确认（confirmRestore=true）后恢复成功
        static let coolingPhonePrefix = "1390000"
        func sendCode(phone: String) async throws {
            if shouldFail { throw MockError.failed("发送验证码失败") }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        func login(phone: String, code: String, confirmRestore: Bool) async throws {
            if shouldFail { throw MockError.failed("验证码错误") }
            try await Task.sleep(nanoseconds: 200_000_000)
            if phone.hasPrefix(Self.coolingPhonePrefix), !confirmRestore {
                throw APIClient.APIError.accountCooling(message: "账号在注销冷静期（剩余 12 天），确认后将恢复原账号")
            }
        }
    }

    final class Review: ReviewService, @unchecked Sendable {
        func todayQueue() async throws -> [TodayReviewItem] { Self.sampleQueue }

        func submit(planID: UUID, mistakeID: UUID, grade: Grade) async throws -> ReviewEngine.State {
            // mock：直接对初始状态跑一遍本地算法
            ReviewEngine.schedule(ReviewEngine.initial, grade: grade)
        }

        static let sampleQueue: [TodayReviewItem] = (0..<3).map { i in
            let mistake = Mistake(
                id: UUID(),
                subjectID: 1,
                content: MistakeContent(
                    stemText: "示例题干 \(i + 1)：已知函数 f(x)=x²-2x，求 f(3)。",
                    answer: "3",
                    myAnswer: "5",
                    analysis: "代入计算：f(3)=9-6=3。"
                ),
                mastery: .reviewing,
                source: "期中试卷",
                createdAt: Date()
            )
            let plan = ReviewPlan(
                id: UUID(),
                mistakeID: mistake.id,
                nextReviewAt: Date(),
                intervalDays: 2.5,
                easeFactor: 2.5,
                reviewCount: 1,
                lapseCount: 0,
                consecutiveRemembered: 1,
                mastery: .reviewing
            )
            return TodayReviewItem(plan: plan, mistake: mistake)
        }
    }

    /// 错题 mock：内存维护列表，编辑即时反映；snapshots 返回一条示例旧版本（预览走通历史版本区）
    final class Mistakes: MistakeService, @unchecked Sendable {
        private var items: [Mistake] = (0..<8).map { i in
            Mistake(
                id: UUID(),
                subjectID: 1,
                content: MistakeContent(
                    stemText: "错题示例 \(i + 1)",
                    answer: "x=\(i + 1)",
                    myAnswer: "x=\(i + 2)",
                    analysis: "示例解析：移项合并同类项后求解。"
                ),
                mastery: [.unmastered, .reviewing, .mastered][i % 3],
                source: i % 2 == 0 ? "作业" : "月考",
                difficulty: i % 5 + 1,
                // 引用 Tags.sampleTags，预览可演示标签筛选/打标链路
                tagIDs: [MockServices.Tags.sampleTags[i % MockServices.Tags.sampleTags.count].id],
                kpIDs: [11, 12].map { Int64($0) },
                createdAt: Date().addingTimeInterval(TimeInterval(-i * 86400))
            )
        }

        func list(tagID: UUID?) async throws -> [Mistake] {
            guard let tagID else { return items }
            return items.filter { $0.tagIDs?.contains(tagID) ?? false }
        }

        func detail(id: UUID) async throws -> Mistake? {
            items.first { $0.id == id }
        }

        func update(_ mistake: Mistake) async throws -> Mistake {
            guard let index = items.firstIndex(where: { $0.id == mistake.id }) else {
                throw MockError.failed("错题不存在")
            }
            items[index] = mistake
            return mistake
        }

        func create(subjectID: Int, content: MistakeContent, difficulty: Int, kpIDs: [Int64], tagIDs: [UUID]) async throws -> Mistake {
            let mistake = Mistake(subjectID: subjectID, content: content, mastery: .unmastered,
                                  source: "manual", difficulty: difficulty, tagIDs: tagIDs, kpIDs: kpIDs,
                                  createdAt: Date(), updatedAt: Date())
            items.insert(mistake, at: 0)
            return mistake
        }

        func delete(id: UUID) async throws {
            items.removeAll { $0.id == id }
        }

        func batch(ids: [UUID], action: MistakeBatchAction) async throws -> MistakeBatchResult {
            var results: [MistakeBatchItemResult] = []
            for id in ids {
                guard let index = items.firstIndex(where: { $0.id == id }) else {
                    results.append(.init(id: id, status: .notFound, changed: false, code: nil))
                    continue
                }
                switch action {
                case .addTag(let tag): if !(items[index].tagIDs ?? []).contains(tag) { items[index].tagIDs = (items[index].tagIDs ?? []) + [tag] }
                case .removeTag(let tag): items[index].tagIDs = (items[index].tagIDs ?? []).filter { $0 != tag }
                case .archive: items[index].archivedAt = items[index].archivedAt ?? Date()
                case .unarchive: items[index].archivedAt = nil
                case .delete: items.remove(at: index)
                }
                results.append(.init(id: id, status: .ok, changed: true, code: nil))
            }
            return MistakeBatchResult(results: results)
        }

        func snapshots(mistakeID: UUID) async throws -> [LocalSnapshot] {
            guard let mistake = items.first(where: { $0.id == mistakeID }),
                  let stem = mistake.content.stemText else { return [] }
            // 示例旧版本：题干加「（旧）」后缀，模拟冲突时被覆盖的本地版本
            let payload: JSONValue = .object([
                "id": .string(mistakeID.uuidString.lowercased()),
                "subject_id": .int(Int64(mistake.subjectID)),
                "content": .object(["stem_text": .string("（旧版本）\(stem)")]),
            ])
            return [
                LocalSnapshot(id: 1, entityType: "mistake",
                              entityID: mistakeID.uuidString.lowercased(),
                              payload: payload, overwrittenBySeq: 1024,
                              createdAt: Date().addingTimeInterval(-3600))
            ]
        }
    }

    final class Sync: SyncTriggerService, @unchecked Sendable {
        func syncNow() async {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    final class Profile: ProfileService, @unchecked Sendable {
        private var user = User(id: UUID(), phone: "138****0000", nickname: "小明", grade: 7)
        func load() async throws -> User { user }
        func update(nickname: String, grade: Int) async throws -> User {
            user.nickname = try ProfileValidation.validatedNickname(nickname)
            user.grade = try ProfileValidation.validatedGrade(grade)
            return user
        }
    }

    final class PushTokens: PushTokenService, @unchecked Sendable {
        func register(deviceID: UUID, platform: PushPlatform, token: String) async throws {}
        func unregister(deviceID: UUID, platform: PushPlatform) async throws {}
    }

    /// 标签 mock：内存维护列表（三条系统预置 + 一条自定义），增/改/删即时反映；
    /// 系统预置拒绝改/删（对齐 store 层约束）
    final class Tags: TagService, @unchecked Sendable {
        static let sampleTags: [Tag] = [
            Tag(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000a1")!,
                name: "粗心大意", type: "CAUSE", sortOrder: 0, isSystem: true),
            Tag(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000a2")!,
                name: "概念不清", type: "CAUSE", sortOrder: 1, isSystem: true),
            Tag(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000a3")!,
                name: "竞赛", type: "CUSTOM", sortOrder: 2, isSystem: true),
            Tag(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000b1")!,
                name: "期中复习", type: "CUSTOM", sortOrder: 3, isSystem: false),
        ]

        private var items: [Tag] = Tags.sampleTags

        func list() async throws -> [Tag] {
            items.sorted { ($0.sortOrder, $0.name) < ($1.sortOrder, $1.name) }
        }

        func create(name: String) async throws -> Tag {
            let tag = Tag(name: name, type: "CUSTOM",
                          sortOrder: (items.map(\.sortOrder).max() ?? -1) + 1)
            items.append(tag)
            return tag
        }

        func rename(id: UUID, name: String) async throws {
            guard let index = items.firstIndex(where: { $0.id == id }) else {
                throw MockError.failed("标签不存在")
            }
            guard !items[index].isSystem else { throw MockError.failed("系统预置标签不可修改") }
            items[index].name = name
        }

        func delete(id: UUID) async throws {
            guard let tag = items.first(where: { $0.id == id }) else { return }
            guard !tag.isSystem else { throw MockError.failed("系统预置标签不可删除") }
            items.removeAll { $0.id == id }
        }
    }

    final class Knowledge: KnowledgeService, @unchecked Sendable {
        func forest() async throws -> [SubjectTree] { Self.sampleForest }
        func overlayStats() async throws -> [Int64: KnowledgeOverlayStat] { Self.sampleOverlay }
        func knowledgeEdges() async throws -> [KnowledgeEdge] {
            [KnowledgeEdge(id: 1, fromKp: 11, toKp: 12, type: "PREREQUISITE", weight: 0.8)]
        }

        func curricula() async throws -> CurriculaOverview {
            CurriculaOverview(
                curricula: [Curriculum(id: 1, subjectID: 1, name: "人教版", publisher: "人民教育出版社", stage: "junior"),
                            Curriculum(id: 2, subjectID: 1, name: "北师大版", publisher: "北京师范大学出版社", stage: "junior")],
                selections: [])
        }
        func selectCurriculum(subjectID: Int, curriculumID: Int) async throws {}
        func mappings(id: Int64) async throws -> KnowledgePointMappings {
            KnowledgePointMappings(kpID: id, mappings: [
                KnowledgePointMapping(kp: KnowledgePoint(id: 51, subjectID: 1, name: "公式法解方程", curriculumID: 2),
                                      relation: .equivalent, weight: 0.9)])
        }

        func knowledgePoint(id: Int64) async throws -> KnowledgePointDetail {
            let point = point(id: id)
            return KnowledgePointDetail(
                kp: point,
                summary: "掌握 \(point.name) 的核心概念、适用条件与常见错误。",
                formulas: ["x=\\frac{-b\\pm\\sqrt{b^2-4ac}}{2a}"],
                examples: ["用求根公式解方程 x^2-5x+6=0。"],
                prereqs: [KnowledgePoint(id: 10, subjectID: 1, name: "一元二次方程")],
                successors: [KnowledgePoint(id: 21, subjectID: 1, name: "图象与性质")],
                myStats: KnowledgePointStats(mistakeCount: 3, unmasteredCount: 2, status: .weak)
            )
        }

        func knowledgeLineage(id: Int64) async throws -> KnowledgeLineage {
            KnowledgeLineage(
                rootID: id,
                prereqChain: [LineageNode(kp: KnowledgePoint(id: 10, subjectID: 1, name: "一元二次方程"),
                                           depth: 1, edgeType: "PREREQUISITE", myStatus: .weak)],
                successors: [LineageNode(kp: KnowledgePoint(id: 21, subjectID: 1, name: "图象与性质"),
                                         depth: 1, edgeType: "EXTENDS", myStatus: .untouched)]
            )
        }

        func knowledgeDiagnosis(id: Int64) async throws -> KnowledgeDiagnosis {
            KnowledgeDiagnosis(
                kpID: id,
                weakPrereqs: [WeakPrereq(kp: KnowledgePoint(id: 10, subjectID: 1, name: "一元二次方程"),
                                         depth: 1, unmasteredCount: 2, totalLapses: 1)],
                advice: "建议先复习一元二次方程的基础概念，再练习当前知识点。"
            )
        }

        private func point(id: Int64) -> KnowledgePoint {
            for tree in Self.sampleForest {
                var pending = tree.roots
                while let node = pending.popLast() {
                    if node.point.id == id { return node.point }
                    pending.append(contentsOf: node.children)
                }
            }
            return KnowledgePoint(id: id, subjectID: 1, name: "知识点 \(id)")
        }

        static let sampleForest: [SubjectTree] = {
            let math = Subject(id: 1, name: "数学", sortOrder: 0)
            let chapter = KnowledgeNode(
                point: KnowledgePoint(id: 10, subjectID: 1, name: "一元二次方程", level: 1, sortOrder: 1),
                children: [
                    KnowledgeNode(point: KnowledgePoint(id: 11, subjectID: 1, parentID: 10, name: "求根公式", level: 3, sortOrder: 1)),
                    KnowledgeNode(point: KnowledgePoint(id: 12, subjectID: 1, parentID: 10, name: "根的判别式", level: 3, sortOrder: 2)),
                ]
            )
            let chapter2 = KnowledgeNode(
                point: KnowledgePoint(id: 20, subjectID: 1, name: "二次函数", level: 1, sortOrder: 2),
                children: [
                    KnowledgeNode(point: KnowledgePoint(id: 21, subjectID: 1, parentID: 20, name: "图象与性质", level: 3, sortOrder: 1)),
                ]
            )
            return [SubjectTree(subject: math, roots: [chapter, chapter2])]
        }()

        static let sampleOverlay: [Int64: KnowledgeOverlayStat] = [
            11: KnowledgeOverlayStat(mistakeCount: 3, unmasteredCount: 2),
            12: KnowledgeOverlayStat(mistakeCount: 1, unmasteredCount: 0),
            21: KnowledgeOverlayStat(mistakeCount: 2, unmasteredCount: 1),
        ]
    }

    /// 死信 mock：retry/discard 都从列表移除
    final class DeadLetters: DeadLetterService, @unchecked Sendable {
        private var entries: [DeadMutation] = [
            DeadMutation(mutationID: UUID(), scope: .userData, entityType: "mistake",
                         entityID: UUID().uuidString.lowercased(), op: .create,
                         clientUpdatedAt: Date().addingTimeInterval(-3600)),
            DeadMutation(mutationID: UUID(), scope: .reviewData, entityType: "review_logs",
                         entityID: UUID().uuidString.lowercased(), op: .create,
                         clientUpdatedAt: Date().addingTimeInterval(-1800)),
        ]

        func list() async throws -> [DeadMutation] { entries }
        func retry(_ mutationID: UUID) async throws {
            entries.removeAll { $0.mutationID == mutationID }
        }
        func discard(_ mutationID: UUID) async throws {
            entries.removeAll { $0.mutationID == mutationID }
        }
    }

    /// 录入 mock：不触网——uploadImage 直接返回伪 object_key；
    /// mistake(id:) 第二次查询视为 OCR 完成（便于预览走通 NONE→DONE→确认链路）
    final class Capture: CaptureService, @unchecked Sendable {
        private var staged: [UUID: Mistake] = [:]
        private var queryCounts: [UUID: Int] = [:]

        func uploadImage(data: Data, fileExt: String, contentType: String) async throws -> String {
            try await Task.sleep(nanoseconds: 200_000_000)
            return "mock-user/2026-10/\(UUID().uuidString.lowercased()).\(fileExt)"
        }

        func createLocalMistake(subjectID: Int, difficulty: Int, objectKey: String) async throws -> Mistake {
            let mistake = Mistake(
                subjectID: subjectID,
                content: MistakeContent(stemText: "", images: [objectKey]),
                mastery: .unmastered,
                ocrStatus: OCRStatus.recognizing,
                source: "capture",
                difficulty: difficulty,
                createdAt: Date()
            )
            staged[mistake.id] = mistake
            queryCounts[mistake.id] = 0
            return mistake
        }

        func mistake(id: UUID) async throws -> Mistake? {
            guard var mistake = staged[id] else { return nil }
            let count = (queryCounts[id] ?? 0) + 1
            queryCounts[id] = count
            if count >= 2, mistake.ocrStatus == .recognizing {
                // mock OCR 下行：第二次刷新识别完成
                mistake.ocrStatus = .done
                mistake.content.stemText = "识别结果：已知函数 f(x)=x²-2x，求 f(3) 的值。"
                mistake.kpIDs = [11]
                staged[id] = mistake
            }
            return mistake
        }

        func confirmOCR(id: UUID, content: MistakeContent, kpIDs: [Int64], accepted: Bool) async throws -> Mistake {
            guard var mistake = staged[id] else { throw MockError.failed("错题不存在") }
            if accepted {
                mistake.content = content
                mistake.kpIDs = kpIDs
                mistake.ocrStatus = .done
            } else {
                // 放弃本次识别结果：保留图片，清空识别文本
                mistake.content.stemText = ""
                mistake.ocrStatus = OCRStatus.none
            }
            staged[id] = mistake
            return mistake
        }
    }

    /// 练习 mock：内存维护套卷状态；GENERATING 的套卷第 3 次查询视为生成完成
    /// （便于预览走通「创建 → 轮询 → 答题 → 交卷 → 成绩单」全链路，不触网）
    final class Practice: PracticeService, @unchecked Sendable {
        private var sets: [PracticeSet] = [
            PracticeSet(id: UUID(), title: "一元二次方程专项", source: .smart,
                        status: .finished, totalCount: 3, score: 66.7,
                        createdAt: Date().addingTimeInterval(-86400), finishedAt: Date().addingTimeInterval(-86000)),
            PracticeSet(id: UUID(), title: "错题变式练习", source: .manual,
                        status: .ready, totalCount: 2, createdAt: Date().addingTimeInterval(-3600)),
        ]
        private var pollCounts: [UUID: Int] = [:]
        private var convertedItems: Set<UUID> = []
        private var reportedProblems: Set<UUID> = []

        func createSet(source: PracticeSet.Source, mistakeIDs: [UUID]?, kpID: Int64?, perMistake: Int?, timeLimitS: Int?) async throws -> CreatePracticeSetResult {
            try await Task.sleep(nanoseconds: 200_000_000)
            let count = max(1, (mistakeIDs?.count ?? 2)) * (perMistake ?? 2)
            let title = source == .smart ? "智能组卷" : source == .kp ? "知识点专项" : "错题变式练习"
            let set = PracticeSet(
                id: UUID(), title: title,
                source: source, status: .generating, totalCount: min(count, 5),
                timeLimitS: timeLimitS, createdAt: Date()
            )
            sets.insert(set, at: 0)
            pollCounts[set.id] = 0
            return CreatePracticeSetResult(setID: set.id, status: .generating)
        }

        func listSets(cursor: String?) async throws -> PracticeSetPage {
            PracticeSetPage(items: sets, nextCursor: nil, hasMore: false)
        }

        func set(id: UUID) async throws -> PracticeSetDetail {
            guard let index = sets.firstIndex(where: { $0.id == id }) else {
                throw MockError.failed("套卷不存在")
            }
            var set = sets[index]
            if set.status == .generating {
                // 模拟异步生成：第 3 次轮询就绪
                let count = (pollCounts[id] ?? 0) + 1
                pollCounts[id] = count
                if count >= 3 {
                    set.status = .ready
                    sets[index] = set
                }
            } else if set.status == .ready {
                // 首次 GET 使 READY→IN_PROGRESS（与服务端行为一致）
                set.status = .inProgress
                sets[index] = set
            }
            return PracticeSetDetail(set: set, items: Self.sampleItems(set: set))
        }

        func submitAnswers(setID: UUID, answers: [PracticeAnswerSheet.Answer]) async throws -> PracticeSubmitResult {
            if let index = sets.firstIndex(where: { $0.id == setID }) {
                sets[index].status = .finished
            }
            return PracticeSubmitResult(gradedAuto: max(0, answers.count - 1),
                                        pendingLLM: answers.isEmpty ? 0 : 1,
                                        preliminaryScore: 66.7)
        }

        func result(setID: UUID) async throws -> PracticeResult {
            guard let set = sets.first(where: { $0.id == setID }) else {
                throw MockError.failed("套卷不存在")
            }
            let items = Self.sampleItems(set: set).enumerated().map { offset, view in
                PracticeResultItem(
                    itemID: view.itemID,
                    seq: view.seq,
                    problem: GeneratedProblem(
                        id: view.problem?.id ?? UUID(),
                        content: MistakeContent(
                            stemText: view.problem?.stemText,
                            stemLatex: view.problem?.stemLatex,
                            options: view.problem?.options,
                            answer: view.problem?.options == nil ? "x=3" : "B",
                            analysis: "示例解析：移项合并同类项后求解。"
                        )
                    ),
                    userAnswer: "A",
                    // 最后一题主观题仍在 LLM 判分中（is_correct = null）
                    isCorrect: offset == (set.totalCount ?? 2) - 1 ? nil : offset % 2 == 0,
                    gradedBy: offset == (set.totalCount ?? 2) - 1 ? .llm : .auto,
                    durationMS: 45_000,
                    sourceMistakeID: UUID()
                )
            }
            return PracticeResult(set: set, items: items)
        }

        func reportProblem(problemID: UUID, reason: String, categories: [PracticeProblemReport.Category]) async throws {
            guard !categories.isEmpty, reason.count <= 500 else { throw MockError.failed("举报内容无效") }
            reportedProblems.insert(problemID)
        }

        func itemToMistake(itemID: UUID) async throws -> Mistake {
            guard !convertedItems.contains(itemID) else { throw MockError.failed("已加入错题本") }
            convertedItems.insert(itemID)
            return Mistake(subjectID: 1, content: MistakeContent(stemText: "练习转入的错题"),
                           mastery: .unmastered, source: "practice")
        }

        /// 示例题目：一道选择题 + 其余主观题
        private static func sampleItems(set: PracticeSet) -> [PracticeItemView] {
            (0..<(set.totalCount ?? 2)).map { i in
                PracticeItemView(
                    itemID: UUID(),
                    seq: i + 1,
                    problem: PracticeItemView.Problem(
                        id: UUID(),
                        stemText: i == 0
                            ? "方程 x²-5x+6=0 的根是？"
                            : "已知函数 f(x)=x²-2x，求 f(\(i + 2)) 的值，并写出求解过程。",
                        stemLatex: i == 0 ? "x^2-5x+6=0" : "f(x)=x^2-2x",
                        options: i == 0 ? [
                            MistakeContent.Option(key: "A", text: "x=1 或 x=6"),
                            MistakeContent.Option(key: "B", text: "x=2 或 x=3"),
                            MistakeContent.Option(key: "C", text: "x=-2 或 x=-3"),
                            MistakeContent.Option(key: "D", text: "无实数根"),
                        ] : nil
                    )
                )
            }
        }
    }

    final class Stats: StatsService {
        func snapshot(subjectID: Int?, range: StatsRange) async throws -> StatsSnapshot {
            StatsSnapshot(
                overview: StatsOverview(totalMistakes: 42, masteredCount: 25, masteryRate: 25.0 / 42.0,
                                        streakDays: 6, weekNewCount: 8, weekReviewCount: 31),
                weakness: [
                    WeaknessItem(kp: KnowledgePoint(id: 11, subjectID: 1, name: "求根公式"),
                                 mistakeCount: 8, unmasteredCount: 5, totalLapses: 4, weaknessScore: 8.6),
                    WeaknessItem(kp: KnowledgePoint(id: 21, subjectID: 1, name: "图象与性质"),
                                 mistakeCount: 5, unmasteredCount: 3, totalLapses: 2, weaknessScore: 6.2),
                    WeaknessItem(kp: KnowledgePoint(id: 12, subjectID: 1, name: "根的判别式"),
                                 mistakeCount: 3, unmasteredCount: 1, totalLapses: 1, weaknessScore: 3.4),
                ],
                trend: (0..<(range == .week ? 7 : range == .month ? 30 : 90)).map { day in
                    TrendPoint(date: "2026-10-\(String(format: "%02d", day % 26 + 1))",
                               newMistakes: (day * 3) % 5,
                               reviewed: 2 + (day * 5) % 9,
                               mastered: day % 4)
                }
            )
        }
    }

    /// 导出 mock：内存维护任务列表；新任务第 2 次轮询转 RENDERING、第 3 次转 DONE。
    /// download_url 给服务器本地路径（非 http），演示 local dev 模式的「路径文本提示」分支。
    /// lastFilters 记录最近一次创建的筛选，供预览/调试查看。
    final class Export: ExportService, @unchecked Sendable {
        private var jobs: [ExportJob] = [
            ExportJob(id: UUID(), type: .workbook, status: .done,
                      downloadURL: "exports/mock-workbook-样本.pdf", pageCount: 8,
                      createdAt: Date().addingTimeInterval(-86400)),
            ExportJob(id: UUID(), type: .retestPaper, status: .failed,
                      createdAt: Date().addingTimeInterval(-3600)),
        ]
        private var pollCounts: [UUID: Int] = [:]
        private(set) var lastFilters: ExportFilters?
        private(set) var lastIncludeAnswers: Bool?
        private(set) var lastShuffle: Bool?
        private(set) var lastQuestionLimit: Int?

        func create(type: ExportType, filters: ExportFilters?, includeAnswers: Bool, shuffle: Bool, questionLimit: Int?) async throws -> CreateExportResult {
            try await Task.sleep(nanoseconds: 200_000_000)
            lastFilters = filters
            lastIncludeAnswers = includeAnswers
            lastShuffle = shuffle
            lastQuestionLimit = questionLimit
            let job = ExportJob(id: UUID(), type: type, status: .pending, createdAt: Date())
            jobs.insert(job, at: 0)
            pollCounts[job.id] = 0
            return CreateExportResult(exportID: job.id, status: .pending)
        }

        func list(cursor: String?) async throws -> ExportJobPage {
            ExportJobPage(items: jobs, nextCursor: nil, hasMore: false)
        }

        func job(id: UUID) async throws -> ExportJob {
            guard let index = jobs.firstIndex(where: { $0.id == id }) else {
                throw MockError.failed("导出任务不存在")
            }
            var job = jobs[index]
            if let status = job.status, !status.isTerminal {
                let count = (pollCounts[id] ?? 0) + 1
                pollCounts[id] = count
                if count >= 3 {
                    job.status = .done
                    job.downloadURL = "exports/mock-\(job.id.uuidString.lowercased()).pdf"
                    job.pageCount = 6
                } else if count >= 2 {
                    job.status = .rendering
                }
                jobs[index] = job
            }
            return job
        }
    }

    /// 端侧识别 mock：短暂延迟后返回示例文本（预览走通「端侧预览 → 服务端 DONE 后隐藏」链路）
    final class OnDeviceOCR: OnDeviceTextRecognizing, @unchecked Sendable {
        func recognizeText(in imageData: Data) async throws -> String {
            try await Task.sleep(nanoseconds: 300_000_000)
            return "端侧识别预览：已知函数 f(x)=x²-2x，求 f(3) 的值。"
        }
    }

    enum MockError: Error, LocalizedError {
        case failed(String)
        var errorDescription: String? {
            switch self { case .failed(let m): return m }
        }
    }
}

extension AppEnvironment {
    /// 预览/开发环境：全 mock 服务
    static var mock: AppEnvironment {
        AppEnvironment(
            auth: MockServices.Auth(),
            review: MockServices.Review(),
            mistakes: MockServices.Mistakes(),
            tags: MockServices.Tags(),
            knowledge: MockServices.Knowledge(),
            deadLetters: MockServices.DeadLetters(),
            capture: MockServices.Capture(),
            practice: MockServices.Practice(),
            stats: MockServices.Stats(),
            export: MockServices.Export(),
            pushTokens: MockServices.PushTokens(),
            profile: MockServices.Profile(),
            sync: MockServices.Sync(),
            onDeviceOCR: MockServices.OnDeviceOCR()
        )
    }
}
