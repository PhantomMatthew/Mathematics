import Foundation
import GRDB
import Testing
@testable import ExercitareClientCore

/// 教材版本 + 班级/教师端：模型宽松解码、APIClient 路径/请求体、错误文案映射、
/// catalog 同步新增实体（curriculum / kp_mapping）落库与未知类型容忍。
@Suite(.serialized)
struct ClassesAndCurriculaTests {
    private func makeClient() -> APIClient {
        APIClient(
            configuration: .init(baseURL: URL(string: "https://stub.local")!, deviceID: UUID()),
            session: StubURLProtocolSupport.makeSession(),
            tokenProvider: { "access-token" }
        )
    }

    private func pt(_ id: Int64, _ subject: Int = 1, curriculum: Int?, parent: Int64? = nil) -> KnowledgePoint {
        KnowledgePoint(id: id, subjectID: subject, parentID: parent, name: "kp\(id)", level: 3, curriculumID: curriculum)
    }

    // MARK: - 教材版本

    @Test("K12 学段筛选保留已选旧版本、未知学段与年级降级")
    func stageFiltering() throws {
        let curricula = [
            Curriculum(id: 1, subjectID: 1, code: "junior-rjb", name: "旧初中", stage: "junior"),
            Curriculum(id: 2, subjectID: 1, code: "primary-framework", name: "小学待审核", stage: "primary"),
            Curriculum(id: 3, subjectID: 1, code: "senior-framework", name: "高中待审核", stage: "senior"),
            Curriculum(id: 4, subjectID: 1, name: "未知", stage: "future")
        ]
        let overview = CurriculaOverview(curricula: curricula, selections: [.init(subjectID: 1, curriculumID: 1)])
        for (stage, expected) in [(CurriculumStage.primary, [1, 2]), (.junior, [1]), (.senior, [1, 3]), (.all, [1, 2, 3, 4])] {
            #expect(CurriculumFilter.selectable(curricula, subjectID: 1, selectedID: 1, stage: stage).map(\.id) == expected)
            #expect(overview.selectionBySubject == [1: 1])
        }
        for grade in 1...12 {
            #expect(CurriculumStage.forGrade(grade) == (grade <= 6 ? .primary : grade <= 9 ? .junior : .senior))
            #expect(try ProfileValidation.validatedGrade(grade) == grade)
        }
        for grade in [nil, -1, 0, 13] {
            #expect(CurriculumStage.forGrade(grade) == .all)
        }
        #expect(curricula[3].subtitle?.contains("学段未知") == true)
        #expect(curricula[1].reviewLabel == "草案（待审核）")
        let forest = [SubjectTree(subject: Subject(id: 1, name: "数学"),
                                  roots: curricula.map { KnowledgeNode(point: pt(Int64($0.id), curriculum: $0.id)) })]
        for curriculum in curricula.prefix(3) {
            #expect(CurriculumFilter.filter(forest, selections: [1: curriculum.id])[0].roots.map(\.id) == [Int64(curriculum.id)])
        }
    }

    @Test("GET /knowledge/curricula 解码 + PUT selection 请求体与返回")
    func curriculaAndSelection() async throws {
        StubURLProtocol.setHandler(forPath: "/knowledge/curricula") { request in
            StubURLProtocolSupport.jsonResponse(request, json: """
            {"curricula":[{"id":2,"subject_id":1,"code":"junior-bsd","name":"北师大版初中","publisher":"北师大","stage":"junior","sort_order":2,"deprecated":false},
                          {"id":1,"subject_id":1,"code":"junior-rjb","name":"人教版初中","sort_order":1,"deprecated":true}],
             "selections":[{"subject_id":1,"curriculum_id":2},{"subject_id":3,"curriculum_id":0}]}
            """)
        }
        let body = TokenRefreshTests.LockedBox<(String?, String?)>((nil, nil))
        StubURLProtocol.setHandler(forPath: "/knowledge/curricula/selection") { request in
            body.withLock {
                $0 = (request.httpMethod, StubURLProtocolSupport.bodyData(request).map { String(decoding: $0, as: UTF8.self) })
            }
            return StubURLProtocolSupport.jsonResponse(request, json: #"{"selections":[{"subject_id":1,"curriculum_id":0}]}"#)
        }
        let client = makeClient()
        let overview = try await client.getCurricula()
        #expect(overview.curricula.count == 2)
        #expect(overview.selectionBySubject == [1: 2])
        #expect(overview.curricula[0].subtitle?.contains("北师大 · 初中") == true)
        #expect(overview.curricula[0].reviewLabel == "未审核")

        let selections = try await client.setCurriculumSelection(subjectID: 1, curriculumID: 0)
        #expect(body.get().0 == "PUT")
        #expect(body.get().1?.contains("\"curriculum_id\":0") == true)
        #expect(body.get().1?.contains("\"subject_id\":1") == true)
        #expect(selections == [CurriculumSelection(subjectID: 1, curriculumID: 0)])

        // 已弃用版本仅在被选中时保留
        #expect(CurriculumFilter.selectable(overview.curricula, subjectID: 1, selectedID: nil).map(\.id) == [2])
        #expect(CurriculumFilter.selectable(overview.curricula, subjectID: 1, selectedID: 1).map(\.id) == [1, 2])
    }

    @Test("GET mappings 解码，未知 relation 降级不丢整条")
    func mappingsDecode() async throws {
        StubURLProtocol.setHandler(forPath: "/knowledge/points/11/mappings") { request in
            StubURLProtocolSupport.jsonResponse(request, json: """
            {"kp_id":11,"mappings":[{"kp":{"id":51,"subject_id":1,"name":"求根公式","curriculum_id":2},"relation":"PARTIAL","weight":0.6},
                                    {"kp":{"id":52,"subject_id":1,"name":"公式法","curriculum_id":3},"relation":"EQUIVALENT","weight":0.9},
                                    {"kp":{"id":53,"subject_id":1,"name":"其他","curriculum_id":3},"relation":"FUTURE_KIND"}]}
            """)
        }
        let result = try await makeClient().getKnowledgeMappings(id: 11).sorted()
        #expect(result.mappings.map(\.kp.id) == [52, 51, 53])
        #expect(result.mappings.last?.relation == .other)
        #expect(result.mappings.first?.kp.curriculumID == 3)
    }

    @Test("知识树按教材过滤：保留选中版本，非选中祖先上提；无选择或无匹配回退全部")
    func treeFilter() {
        let subject = Subject(id: 1, name: "数学")
        let inner = KnowledgeNode(point: pt(3, curriculum: 2, parent: 2))
        let mid = KnowledgeNode(point: pt(2, curriculum: 1, parent: 1), children: [inner])
        let root = KnowledgeNode(point: pt(1, curriculum: 1), children: [mid, KnowledgeNode(point: pt(4, curriculum: 2, parent: 1))])
        let tree = SubjectTree(subject: subject, roots: [root])

        let filtered = CurriculumFilter.filter([tree], selections: [1: 2])
        #expect(filtered[0].roots.map(\.id) == [3, 4])
        #expect(CurriculumFilter.filter([tree], selections: [:]) == [tree])
        #expect(CurriculumFilter.filter([tree], selections: [1: 9]) == [tree])
        #expect(CurriculumFilter.filter([tree], selections: [1: 0]) == [tree])
    }

    // MARK: - catalog 同步

    @Test("catalog：curriculum / kp_mapping 落库、对称映射读取、弃用对端过滤；未知类型安全忽略；clearScope 清空")
    func catalogSyncPersistsCurriculaAndMappings() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let decoder = JSONCoding.makeDecoder()
        let page = try decoder.decode(PullPage.self, from: Data("""
        {"scope":"catalog","next_cursor":7,"has_more":false,"changes":[
          {"sync_seq":7,"entity_type":"subject","entity_id":"1","op":"upsert","payload":{"id":1,"name":"数学"}},
          {"sync_seq":7,"entity_type":"curriculum","entity_id":"1","op":"upsert","payload":{"id":1,"subject_id":1,"code":"junior-rjb","name":"人教版","deprecated":false,"tenant_id":"x"}},
          {"sync_seq":7,"entity_type":"curriculum","entity_id":"2","op":"upsert","payload":{"id":2,"subject_id":1,"code":"junior-bsd","name":"北师大","deprecated":false}},
          {"sync_seq":7,"entity_type":"curriculum","entity_id":"3","op":"upsert","payload":{"id":3,"subject_id":1,"code":"old","name":"旧版","deprecated":true}},
          {"sync_seq":7,"entity_type":"knowledge_point","entity_id":"10","op":"upsert","payload":{"id":10,"subject_id":1,"name":"求根公式","level":3,"curriculum_id":1}},
          {"sync_seq":7,"entity_type":"knowledge_point","entity_id":"20","op":"upsert","payload":{"id":20,"subject_id":1,"name":"公式法","level":3,"curriculum_id":2}},
          {"sync_seq":7,"entity_type":"knowledge_point","entity_id":"30","op":"upsert","payload":{"id":30,"subject_id":1,"name":"旧版点","level":3,"curriculum_id":3}},
          {"sync_seq":7,"entity_type":"kp_mapping","entity_id":"1","op":"upsert","payload":{"id":1,"from_kp":10,"to_kp":20,"relation":"EQUIVALENT","weight":0.9,"tenant_id":""}},
          {"sync_seq":7,"entity_type":"kp_mapping","entity_id":"2","op":"upsert","payload":{"id":2,"from_kp":30,"to_kp":10,"relation":"PARTIAL","weight":0.5}},
          {"sync_seq":7,"entity_type":"future_thing","entity_id":"9","op":"upsert","payload":{"id":9}}
        ]}
        """.utf8))
        try await store.applyChanges(page.changes, nextCursor: page.nextCursor, scope: .catalog)

        #expect(try await store.cursor(for: .catalog) == 7)
        #expect(try await store.fetchCurricula().map(\.id) == [1, 2, 3])
        let tree = try await store.fetchKnowledgeTree()
        #expect(tree.first?.roots.first { $0.id == 20 }?.point.curriculumID == 2)

        // 对称：从任一端查询；弃用教材（3）的对端过滤
        let from10 = try await store.fetchKnowledgeMappings(kpID: 10)
        #expect(from10.mappings.map(\.kp.id) == [20])
        #expect(from10.mappings.first?.relation == .equivalent)
        let from20 = try await store.fetchKnowledgeMappings(kpID: 20)
        #expect(from20.mappings.map(\.kp.id) == [10])

        // delete diff：op=delete 无 payload
        try await store.applyChanges([
            PullChange(syncSeq: 8, entityType: "kp_mapping", entityIDText: "1", op: .delete),
            PullChange(syncSeq: 8, entityType: "curriculum", entityIDText: "2", op: .delete),
        ], nextCursor: 8, scope: .catalog)
        #expect(try await store.fetchKnowledgeMappings(kpID: 10).mappings.isEmpty)
        #expect(try await store.fetchCurricula().map(\.id) == [1, 3])

        try await store.clearScope(.catalog)
        #expect(try await store.fetchCurricula().isEmpty)
    }

    // MARK: - 班级模型解码（protojson：int64 为字符串、未设时间戳为 null）

    @Test("班级/邀请/统计/作业 解码：宽松处理字符串 int64、null 时间戳与空串")
    func orgModelsDecode() throws {
        let decoder = JSONCoding.makeDecoder()
        let cls = try decoder.decode(SchoolClass.self, from: Data("""
        {"id":"c1","org_id":"o1","org_name":"实验中学","name":"七年级1班","grade":7,"subject_id":0,"allow_mistake_detail":true,"my_role":"STUDENT","archived":false,"student_count":0,"teacher_count":2,"created_at":"2026-10-01T08:00:00Z"}
        """.utf8))
        #expect(cls.isStudent && !cls.isTeacher && cls.allowMistakeDetail)

        let invite = try decoder.decode(Invite.self, from: Data("""
        {"id":"i1","code":"ABCD2345","org_id":"o1","class_id":"","role":"TEACHER","max_uses":10,"use_count":1,"expires_at":"2026-11-01T00:00:00.123Z","revoked_at":null,"status":"ACTIVE","created_at":null}
        """.utf8))
        #expect(invite.classID == nil && invite.isActive && invite.expiresAt != nil)

        let stats = try decoder.decode(ClassStats.self, from: Data("""
        {"class_id":"c1","window_days":7,"student_count":30,"total_mistakes":120,"unmastered_mistakes":40,"review_participation_rate":0.625,"aggregate_only":true,
         "weak_kps":[{"kp_id":"11","kp_name":"求根公式","students_affected":12,"mistake_count":20,"unmastered_count":9,"total_lapses":"15","weakness_score":33}]}
        """.utf8))
        #expect(stats.weakKps.first?.kpID == 11)
        #expect(stats.weakKps.first?.totalLapses == 15)
        #expect(stats.participationText == "63%")
        #expect(stats.aggregateOnly)

        let setID = UUID().uuidString.lowercased()
        let assignment = try decoder.decode(Assignment.self, from: Data("""
        {"id":"a1","class_id":"c1","class_name":"1班","title":"根公式","kp_id":"11","kp_name":"求根公式","per_mistake":2,"time_limit_s":0,"due_at":null,
         "progress":{"total":2,"assigned":1,"failed":1,"in_progress":0,"finished":1,"avg_score":80,"scored":1},
         "students":[{"user_id":"u1","nickname":"小明","status":"ASSIGNED","fail_code":"","practice_set_id":"\(setID)","practice_status":"FINISHED","has_score":true,"score":80,"finished_at":null},
                     {"user_id":"u2","nickname":"小红","status":"FAILED","fail_code":"NO_SOURCE_MISTAKES","practice_set_id":"","practice_status":"","has_score":false,"score":0}]}
        """.utf8))
        #expect(assignment.kpID == 11 && assignment.dueAt == nil)
        #expect(assignment.failedCount == 1)
        #expect(assignment.students[0].score == 80)
        #expect(assignment.students[1].score == nil)
        #expect(AssignmentPresentation.practiceSetID(for: assignment)?.uuidString.lowercased() == setID)
        #expect(AssignmentPresentation.statusText(assignment.students[1]) == "该学生在此知识点下没有错题，无法出题")
    }

    // MARK: - 请求与错误映射

    @Test("加入邀请码：预览路径规整、consent 随请求体、错误码映射中文")
    func joinFlowAndErrors() async throws {
        let previewPath = TokenRefreshTests.LockedBox<String?>(nil)
        StubURLProtocol.setHandler(forPath: "/invites/ABCD2345") { request in
            previewPath.withLock { $0 = request.url?.path }
            return StubURLProtocolSupport.jsonResponse(request, json: """
            {"org_name":"实验中学","class_name":"1班","role":"STUDENT","teacher_nicknames":["王老师"],"status":"ACTIVE","requires_consent":true,"shared_with_teacher":["错题数量"],"already_member":false}
            """)
        }
        let joinBody = TokenRefreshTests.LockedBox<String?>(nil)
        let joinStatus = TokenRefreshTests.LockedBox<(Int, String)>((200, #"{"org_id":"o1","class_id":"c1","role":"STUDENT"}"#))
        StubURLProtocol.setHandler(forPath: "/invites/join") { request in
            joinBody.withLock { $0 = StubURLProtocolSupport.bodyData(request).map { String(decoding: $0, as: UTF8.self) } }
            let (status, json) = joinStatus.get()
            return StubURLProtocolSupport.jsonResponse(request, status: status, json: json)
        }
        let client = makeClient()

        var state = JoinInviteState()
        state.code = " abcd-2345 "
        #expect(state.normalizedCode == "ABCD2345")
        state.preview = try await client.previewInvite(code: state.code)
        #expect(previewPath.get() == "/invites/ABCD2345")
        #expect(state.preview?.requiresConsent == true)
        #expect(!state.canJoin)
        state.consent = true
        #expect(state.canJoin && state.consentToSend == true)

        let joined = try await client.joinInvite(code: state.code, consent: state.consentToSend)
        #expect(joined.classID == "c1")
        #expect(joinBody.get()?.contains("\"consent\":true") == true)
        #expect(joinBody.get()?.contains("\"code\":\"ABCD2345\"") == true)

        joinStatus.withLock { $0 = (409, #"{"code":"INVITE_EXPIRED","message":"邀请码已过期"}"#) }
        do {
            _ = try await client.joinInvite(code: "ABCD2345", consent: true)
            Issue.record("应抛出")
        } catch {
            #expect(OrgErrorMessages.message(for: error) == "邀请码已过期，请向老师索取新的邀请码")
        }
        joinStatus.withLock { $0 = (400, #"{"code":"CONSENT_REQUIRED","message":"x"}"#) }
        do {
            _ = try await client.joinInvite(code: "ABCD2345", consent: nil)
            Issue.record("应抛出")
        } catch {
            #expect(OrgErrorMessages.message(for: error).contains("同意"))
        }
        joinStatus.withLock { $0 = (404, #"{"code":"INVITE_NOT_FOUND","message":"x"}"#) }
        do {
            _ = try await client.joinInvite(code: "ABCD2345", consent: true)
            Issue.record("应抛出")
        } catch {
            #expect(OrgErrorMessages.message(for: error, context: .invite).contains("不存在"))
        }
    }

    @Test("布置作业与重新派发：请求体字段、路径与 403 文案")
    func assignmentRequests() async throws {
        let created = TokenRefreshTests.LockedBox<String?>(nil)
        StubURLProtocol.setHandler(forPath: "/classes/c1/assignments") { request in
            if request.httpMethod == "POST" {
                created.withLock { $0 = StubURLProtocolSupport.bodyData(request).map { String(decoding: $0, as: UTF8.self) } }
                return StubURLProtocolSupport.jsonResponse(request, json: #"{"id":"a1","title":"T","kp_id":"11","students":[]}"#)
            }
            return StubURLProtocolSupport.jsonResponse(request, json: #"{"items":[{"id":"a1","title":"T","kp_id":11}]}"#)
        }
        StubURLProtocol.setHandler(forPath: "/assignments/a1/redispatch") { request in
            StubURLProtocolSupport.jsonResponse(request, json: #"{"id":"a1","title":"T","kp_id":11,"students":[{"nickname":"x","status":"ASSIGNED"}]}"#)
        }
        StubURLProtocol.setHandler(forPath: "/classes/c9/stats") { request in
            StubURLProtocolSupport.jsonResponse(request, status: 403, json: #"{"code":"FORBIDDEN","message":"x"}"#)
        }
        let client = makeClient()
        let result = try await client.createAssignment(
            classID: "c1", CreateAssignmentRequest(title: "T", kpID: 11, perMistake: 3, timeLimitS: 600))
        #expect(result.kpID == 11)
        #expect(created.get()?.contains("\"kp_id\":11") == true)
        #expect(created.get()?.contains("\"per_mistake\":3") == true)
        #expect(created.get()?.contains("student_ids") == false)
        #expect(try await client.listAssignments(classID: "c1").count == 1)
        #expect(try await client.redispatchAssignment(id: "a1").students.count == 1)
        do {
            _ = try await client.getClassStats(classID: "c9")
            Issue.record("应抛出")
        } catch {
            #expect(OrgErrorMessages.message(for: error) == "你当前的角色没有权限执行该操作")
        }
    }

    @Test("角色感知：班级教师/组织管理员可管理，仅管理员可发教师码")
    func roleAwareness() {
        let teacherClass = SchoolClass(id: "c1", orgID: "o1", name: "A", myRole: "TEACHER")
        let studentClass = SchoolClass(id: "c2", orgID: "o2", name: "B", myRole: "STUDENT")
        let adminOrg = Org(id: "o2", name: "校", myRole: "ORG_ADMIN")
        #expect(ClassesRoleSummary(orgs: [], classes: [studentClass]).isStaff == false)
        #expect(ClassesRoleSummary(orgs: [], classes: [teacherClass]).isStaff)
        #expect(ClassesRoleSummary.canManage(studentClass, orgs: [adminOrg]))
        #expect(!ClassesRoleSummary.canManage(studentClass, orgs: []))
        #expect(!ClassesRoleSummary.canInviteTeacher(teacherClass, orgs: [adminOrg]))
        #expect(ClassesRoleSummary.canInviteTeacher(studentClass, orgs: [adminOrg]))
    }

    @Test("同意缓存默认关闭，按班级记忆最近一次设置")
    func consentCache() {
        let defaults = UserDefaults(suiteName: "ConsentCacheTests-\(UUID().uuidString)")!
        let cache = ConsentCache(defaults: defaults)
        #expect(cache.value(classID: "c1") == false)
        cache.set(true, classID: "c1")
        #expect(cache.value(classID: "c1") && !cache.value(classID: "c2"))
    }

    @Test("ORG_ARCHIVED 友好文案；Org.archived 解码且缺省为 false；归档判定")
    func archivedOrg() throws {
        let decoder = JSONCoding.makeDecoder()
        let org = try decoder.decode(Org.self, from: Data(#"{"id":"o1","name":"校","my_role":"ORG_ADMIN","archived":true}"#.utf8))
        let old = try decoder.decode(Org.self, from: Data(#"{"id":"o2","name":"校2"}"#.utf8))
        #expect(org.archived && !old.archived)
        #expect(OrgErrorMessages.message(forCode: "ORG_ARCHIVED")?.contains("归档") == true)
        let cls = SchoolClass(id: "c", orgID: "o1", name: "A", myRole: "TEACHER")
        #expect(ClassesRoleSummary.isArchived(cls, orgs: [org]))
        #expect(!ClassesRoleSummary.isArchived(cls, orgs: [old]))
    }

    @Test("统计被抑制：解码 suppressed/min_cohort 并给出隐私提示；旧响应无字段不抑制")
    func suppressedStats() throws {
        let decoder = JSONCoding.makeDecoder()
        let s = try decoder.decode(ClassStats.self, from: Data(#"{"class_id":"c","student_count":3,"suppressed":true,"min_cohort":5,"weak_kps":[]}"#.utf8))
        #expect(s.suppressed && s.minCohort == 5)
        #expect(s.suppressedNotice == "班级参与同学不足 5 人，为保护隐私仅显示总量")
        let old = try decoder.decode(ClassStats.self, from: Data(#"{"class_id":"c","student_count":30}"#.utf8))
        #expect(!old.suppressed && old.suppressedNotice == nil)
    }

    @Test("学生共享状态来自 Class.my_share_mistake_detail；缺字段回退本机缓存")
    func ownConsentFromClass() throws {
        let decoder = JSONCoding.makeDecoder()
        let cls = try decoder.decode(SchoolClass.self, from: Data(#"{"id":"c1","my_role":"STUDENT","my_share_mistake_detail":true,"my_stats_consent_at":"2026-10-01T08:00:00Z"}"#.utf8))
        #expect(cls.myShareMistakeDetail == true && cls.myStatsConsentAt != nil)
        let old = try decoder.decode(SchoolClass.self, from: Data(#"{"id":"c2","my_role":"STUDENT","my_stats_consent_at":null}"#.utf8))
        #expect(old.myShareMistakeDetail == nil && old.myStatsConsentAt == nil)
        let cache = ConsentCache(defaults: UserDefaults(suiteName: "ConsentResolverTests-\(UUID().uuidString)")!)
        cache.set(true, classID: "c2")
        #expect(ConsentResolver.initialShare(for: cls, cache: cache))
        #expect(ConsentResolver.initialShare(for: old, cache: cache))
        let off = try decoder.decode(SchoolClass.self, from: Data(#"{"id":"c2","my_share_mistake_detail":false}"#.utf8))
        #expect(!ConsentResolver.initialShare(for: off, cache: cache))
    }
}
