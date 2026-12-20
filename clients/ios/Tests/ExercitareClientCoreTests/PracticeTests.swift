import Foundation
import Testing
@testable import ExercitareClientCore

/// 练习链路的 API 用例（openapi.yaml /practice/*）：
/// 模型解码（PracticeResultItem 含 is_correct=null）/ 各方法请求路径与方法 /
/// 创建与交卷请求体 snake_case 格式 / 响应解码。
/// 多个方法共用 /practice/sets 路径，handler 按用例替换，故本套件串行执行。
@Suite(.serialized)
struct PracticeTests {

    private func makeClient(token: String? = "access-token") -> APIClient {
        APIClient(
            configuration: .init(baseURL: URL(string: "https://stub.local")!, deviceID: UUID()),
            session: StubURLProtocolSupport.makeSession(),
            tokenProvider: { token },
            retryPolicy: RetryPolicy(sleep: { _ in }, jitterFactor: { 1.0 })
        )
    }

    // MARK: - 模型解码

    @Test("生成失败的套卷可解码且不可作答")
    func failedSetDecodes() throws {
        let set = try JSONDecoder().decode(
            PracticeSet.self,
            from: Data(#"{"id":"00000000-0000-0000-0000-000000000001","status":"FAILED"}"#.utf8)
        )
        #expect(set.status == .failed)
        #expect(set.status?.isAnswerable == false)
    }

    @Test("判分反馈可选，只有完成且已判分时呈现原始纯文本")
    func gradingFeedbackVisibility() throws {
        let id = UUID()
        let old = try JSONDecoder().decode(
            PracticeResultItem.self,
            from: Data(#"{"item_id":"\#(id)"}"#.utf8)
        )
        #expect(old.gradingComment == nil)
        #expect(old.visibleGradingComment(finished: true) == nil)
        let feedback = "<b>注意符号</b>"
        let item = try JSONDecoder().decode(
            PracticeResultItem.self,
            from: Data(#"{"item_id":"\#(id)","is_correct":false,"grading_comment":"\#(feedback)"}"#.utf8)
        )
        #expect(item.gradingComment == feedback)
        #expect(item.visibleGradingComment(finished: false) == nil)
        #expect(item.visibleGradingComment(finished: true) == feedback)
        var pending = item
        pending.isCorrect = nil
        #expect(pending.visibleGradingComment(finished: true) == nil)
        pending.isCorrect = true
        pending.gradingComment = " \n "
        #expect(pending.visibleGradingComment(finished: true) == nil)
    }

    @Test("更新资料 PATCH /users/me 发送昵称与年级并解码返回；校验昵称与年级边界")
    func updateProfileRequestAndValidation() async throws {
        let body = TokenRefreshTests.LockedBox<String>("")
        StubURLProtocol.setHandler(forPath: "/users/me") { request in
            #expect(request.httpMethod == "PATCH")
            body.withLock { $0 = String(data: StubURLProtocolSupport.bodyData(request) ?? Data(), encoding: .utf8) ?? "" }
            return StubURLProtocolSupport.jsonResponse(
                request, status: 200,
                json: #"{"id":"00000000-0000-0000-0000-000000000001","nickname":"小红","grade":8}"#)
        }
        let user = try await makeClient().updateProfile(nickname: "小红", grade: 8)
        #expect(user.nickname == "小红" && user.grade == 8)
        #expect(body.get().contains("\"grade\":8"))

        #expect(try ProfileValidation.validatedNickname("  小红 ") == "小红")
        #expect(throws: ProfileValidationError.emptyNickname) { try ProfileValidation.validatedNickname(" ") }
        #expect(throws: ProfileValidationError.nicknameTooLong) {
            try ProfileValidation.validatedNickname(String(repeating: "a", count: 51))
        }
        #expect(throws: ProfileValidationError.gradeOutOfRange) { try ProfileValidation.validatedGrade(13) }
        #expect(try ProfileValidation.validatedGrade(1) == 1)
    }

    @Test("注销账号使用 authenticated DELETE /users/me，204 成功且服务端错误抛出")
    func deleteAccountRequest() async throws {
        let seen = TokenRefreshTests.LockedBox<[String]>([])
        StubURLProtocol.setHandler(forPath: "/users/me") { request in
            seen.withLock { $0.append(request.httpMethod ?? "") }
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access-token")
            return StubURLProtocolSupport.jsonResponse(request, status: 204, json: "")
        }
        try await makeClient().deleteAccount()
        #expect(seen.get() == ["DELETE"])
        StubURLProtocol.setHandler(forPath: "/users/me") { request in
            StubURLProtocolSupport.jsonResponse(request, status: 400, json: #"{"code":"FAILED","message":"retry"}"#)
        }
        await #expect(throws: (any Error).self) {
            try await makeClient().deleteAccount()
        }
        let refreshCalls = TokenRefreshTests.LockedBox(0)
        let client = APIClient(
            configuration: .init(baseURL: URL(string: "https://stub.local")!, deviceID: UUID()),
            session: StubURLProtocolSupport.makeSession(),
            tokenProvider: { "access-token" },
            tokenRefresher: {
                refreshCalls.withLock { $0 += 1 }
                return nil
            }
        )
        StubURLProtocol.setHandler(forPath: "/users/me") { request in
            StubURLProtocolSupport.jsonResponse(request, status: 401, json: #"{"code":"TOKEN_EXPIRED"}"#)
        }
        await #expect(throws: (any Error).self) {
            try await client.deleteAccount()
        }
        #expect(refreshCalls.get() == 0)
    }

    @Test("PracticeSet.Status：READY/IN_PROGRESS 都视为可答题（轮询终止态）")
    func statusIsAnswerable() {
        #expect(PracticeSet.Status.ready.isAnswerable)
        #expect(PracticeSet.Status.inProgress.isAnswerable)
        #expect(!PracticeSet.Status.generating.isAnswerable)
        #expect(!PracticeSet.Status.finished.isAnswerable)
    }

    @Test("PracticeResultItem 解码：is_correct=null（LLM 判分中）+ problem 完整解答")
    func resultItemDecodesNullCorrect() throws {
        let itemID = UUID()
        let problemID = UUID()
        let sourceMistakeID = UUID()
        let json = """
        {
          "item_id": "\(itemID.uuidString.lowercased())",
          "seq": 2,
          "problem": {
            "id": "\(problemID.uuidString.lowercased())",
            "mistake_id": "\(sourceMistakeID.uuidString.lowercased())",
            "content": {
              "stem_text": "求 f(3)",
              "stem_latex": "f(x)=x^2-2x",
              "answer": "3",
              "analysis": "代入计算 f(3)=9-6=3"
            },
            "confidence_score": 0.92,
            "verify_method": "CROSS_MODEL",
            "ai_generated": true,
            "created_at": "2026-10-10T12:00:00Z"
          },
          "user_answer": "5",
          "is_correct": null,
          "graded_by": "LLM",
          "duration_ms": 45000,
          "source_mistake_id": "\(sourceMistakeID.uuidString.lowercased())"
        }
        """
        let item = try JSONCoding.makeDecoder().decode(PracticeResultItem.self, from: Data(json.utf8))
        #expect(item.itemID == itemID)
        #expect(item.seq == 2)
        #expect(item.isCorrect == nil, "is_correct=null 解码为 nil（判分中）")
        #expect(item.gradedBy == .llm)
        #expect(item.durationMS == 45000)
        #expect(item.sourceMistakeID == sourceMistakeID)
        #expect(item.problem?.content?.answer == "3")
        #expect(item.problem?.content?.analysis == "代入计算 f(3)=9-6=3")
        #expect(item.problem?.aiGenerated == true)
        #expect(item.id == itemID, "Identifiable 以 item_id 为 id")
    }

    @Test("PracticeSetPage 解码：CursorPage（next_cursor + has_more）")
    func setPageDecodes() throws {
        let setID = UUID()
        let json = """
        {
          "items": [{
            "id": "\(setID.uuidString.lowercased())",
            "title": "一元二次方程专项",
            "source": "SMART",
            "subject_id": 1,
            "status": "FINISHED",
            "total_count": 5,
            "time_limit_s": 1800,
            "score": 80.0,
            "created_at": "2026-10-09T08:00:00Z",
            "finished_at": "2026-10-09T08:30:00Z"
          }],
          "next_cursor": "cursor-abc",
          "has_more": true
        }
        """
        let page = try JSONCoding.makeDecoder().decode(PracticeSetPage.self, from: Data(json.utf8))
        #expect(page.items.count == 1)
        #expect(page.items[0].id == setID)
        #expect(page.items[0].status == .finished)
        #expect(page.items[0].source == .smart)
        #expect(page.items[0].timeLimitS == 1800)
        #expect(page.items[0].score == 80.0)
        #expect(page.nextCursor == "cursor-abc")
        #expect(page.hasMore == true)
    }

    // MARK: - 答题记录器（PracticeAnswerSheet）

    @Test("PracticeAnswerSheet：多次进出累计耗时，交卷载荷按题目顺序输出")
    func answerSheetTimingAndPayload() {
        var sheet = PracticeAnswerSheet()
        let a = UUID()
        let b = UUID()
        let t0 = Date(timeIntervalSince1970: 1000)

        sheet.begin(itemID: a, at: t0)
        sheet.setAnswer(itemID: a, text: "B")
        sheet.end(itemID: a, at: t0.addingTimeInterval(2))
        // 再次回到 a 题，耗时累加
        sheet.begin(itemID: a, at: t0.addingTimeInterval(10))
        sheet.end(itemID: a, at: t0.addingTimeInterval(11.5))
        // b 题仍在计时中，payload 按 now 结算
        sheet.begin(itemID: b, at: t0.addingTimeInterval(20))

        #expect(sheet.answeredCount == 1)
        #expect(sheet.answer(for: a) == "B")

        let payload = sheet.payload(itemIDs: [b, a], at: t0.addingTimeInterval(23))
        #expect(payload.map(\.itemID) == [b, a], "载荷顺序按传入题目顺序")
        #expect(payload[0].userAnswer == "", "未作答题提交空串（user_answer 必填）")
        #expect(payload[0].durationMS == 3000, "进行中的计时按 now 结算")
        #expect(payload[1].userAnswer == "B")
        #expect(payload[1].durationMS == 3500, "2s + 1.5s 累计")
    }

    @Test("PracticeAnswerSheet：未计时的题 duration_ms 缺省为 nil")
    func answerSheetNilDuration() {
        var sheet = PracticeAnswerSheet()
        let a = UUID()
        sheet.setAnswer(itemID: a, text: "42")
        let payload = sheet.payload(itemIDs: [a])
        #expect(payload[0].durationMS == nil)
    }

    @Test("PracticeAnswerSheet.Answer wire 键为 snake_case")
    func answerWireKeys() throws {
        let itemID = UUID()
        let attemptID = UUID()
        let answer = PracticeAnswerSheet.Answer(itemID: itemID, userAnswer: "B", durationMS: 1200, attemptID: attemptID)
        let data = try JSONCoding.makeEncoder().encode(answer)
        let value = try JSONDecoder().decode(JSONValue.self, from: data)
        #expect(value["item_id"] == .string(itemID.uuidString))
        #expect(value["user_answer"] == .string("B"))
        #expect(value["duration_ms"] == .int(1200))
        #expect(value["attempt_id"] == .string(attemptID.uuidString))
    }

    @Test("PracticeAnswerSheet：attempt_id 首次作答生成，草稿存续期间稳定，清空重答不变")
    func answerSheetAttemptIDStability() {
        var sheet = PracticeAnswerSheet()
        let a = UUID()
        let b = UUID()

        sheet.setAnswer(itemID: a, text: "B")
        let first = sheet.payload(itemIDs: [a, b])
        let aAttempt = first[0].attemptID
        let bAttempt = first[1].attemptID
        #expect(aAttempt != bAttempt, "不同题目幂等锚点不同")

        // 清空重答 + 再次编辑：id 不变（服务端只认首次）
        sheet.setAnswer(itemID: a, text: "")
        sheet.setAnswer(itemID: a, text: "C")
        // 模拟交卷重试：同一草稿再次组装载荷
        let retry = sheet.payload(itemIDs: [a, b])
        #expect(retry[0].attemptID == aAttempt, "清空重答保持原 attempt_id")
        #expect(retry[1].attemptID == bAttempt, "未作答题的 attempt_id 在多次组装间稳定")
    }

    // MARK: - APIClient practice 方法

    @Test("createPracticeSet：POST /practice/sets + 请求体 source/mistake_ids/per_mistake/time_limit_s")
    func createSetRequestAndResponse() async throws {
        let setID = UUID()
        let mistakeIDs = [UUID(), UUID()]
        let observed = TokenRefreshTests.LockedBox<(method: String?, auth: String?, body: Data?)?>(nil)
        StubURLProtocol.setHandler(forPath: "/practice/sets") { request in
            if request.httpMethod == "POST" {
                observed.withLock {
                    $0 = (request.httpMethod,
                          request.value(forHTTPHeaderField: "Authorization"),
                          StubURLProtocolSupport.bodyData(request))
                }
                return StubURLProtocolSupport.jsonResponse(request, status: 202, json: """
                {"set_id": "\(setID.uuidString.lowercased())", "status": "GENERATING"}
                """)
            }
            return StubURLProtocolSupport.jsonResponse(request, status: 200, json: #"{"items":[],"has_more":false}"#)
        }
        let client = makeClient()

        let result = try await client.createPracticeSet(
            source: .manual, mistakeIDs: mistakeIDs, perMistake: 3, timeLimitS: 1800
        )

        #expect(result.setID == setID)
        #expect(result.status == .generating)

        let seen = observed.get()
        #expect(seen?.method == "POST")
        #expect(seen?.auth == "Bearer access-token")
        let body = try #require(seen?.body)
        let value = try JSONDecoder().decode(JSONValue.self, from: body)
        #expect(value["source"] == .string("MANUAL"))
        #expect(value["per_mistake"] == .int(3))
        #expect(value["time_limit_s"] == .int(1800))
        let expectedIDs: [JSONValue] = mistakeIDs.map { .string($0.uuidString) }
        #expect(value["mistake_ids"] == .array(expectedIDs))
    }

    @Test("createPracticeSet：KP 只提交 kp_id，不带错题来源字段")
    func createKnowledgePointSetRequest() async throws {
        let setID = UUID()
        let observed = TokenRefreshTests.LockedBox<Data?>(nil)
        StubURLProtocol.setHandler(forPath: "/practice/sets") { request in
            observed.withLock { $0 = StubURLProtocolSupport.bodyData(request) }
            return StubURLProtocolSupport.jsonResponse(request, status: 202, json: """
            {"set_id":"\(setID.uuidString.lowercased())","status":"GENERATING"}
            """)
        }

        _ = try await makeClient().createPracticeSet(source: .kp, kpID: 42)

        let body = try #require(observed.get())
        let value = try JSONDecoder().decode(JSONValue.self, from: body)
        #expect(value["source"] == .string("KP"))
        #expect(value["kp_id"] == .int(42))
        #expect(value["mistake_ids"] == nil)
    }

    @Test("listPracticeSets：GET + status/cursor/limit 查询参数，分页字段解码")
    func listSetsQueryAndDecode() async throws {
        let setID = UUID()
        let observed = TokenRefreshTests.LockedBox<String??>(nil)
        StubURLProtocol.setHandler(forPath: "/practice/sets") { request in
            observed.withLock { $0 = request.url?.query }
            return StubURLProtocolSupport.jsonResponse(request, status: 200, json: """
            {
              "items": [{
                "id": "\(setID.uuidString.lowercased())",
                "title": "错题变式练习",
                "source": "MANUAL",
                "status": "READY",
                "total_count": 4,
                "time_limit_s": null,
                "created_at": "2026-10-10T09:00:00Z"
              }],
              "next_cursor": "next-1",
              "has_more": true
            }
            """)
        }
        let client = makeClient()

        let page = try await client.listPracticeSets(status: .ready, cursor: "cursor-0", limit: 10)

        #expect(page.items.count == 1)
        #expect(page.items[0].status == .ready)
        #expect(page.nextCursor == "next-1")
        #expect(page.hasMore == true)

        let query = try #require(observed.get()!)
        #expect(query.contains("status=READY"))
        #expect(query.contains("cursor=cursor-0"))
        #expect(query.contains("limit=10"))
    }

    @Test("getPracticeSet：GET /practice/sets/{id}，答题视图题目不含答案")
    func getSetDetailDecode() async throws {
        let setID = UUID()
        let itemID = UUID()
        let problemID = UUID()
        StubURLProtocol.setHandler(forPath: "/practice/sets/\(setID.uuidString.lowercased())") { request in
            #expect(request.httpMethod == "GET")
            return StubURLProtocolSupport.jsonResponse(request, status: 200, json: """
            {
              "set": {
                "id": "\(setID.uuidString.lowercased())",
                "title": "错题变式练习",
                "source": "MANUAL",
                "status": "IN_PROGRESS",
                "total_count": 1,
                "created_at": "2026-10-10T09:00:00Z"
              },
              "items": [{
                "item_id": "\(itemID.uuidString.lowercased())",
                "seq": 1,
                "problem": {
                  "id": "\(problemID.uuidString.lowercased())",
                  "stem_text": "方程 x²-5x+6=0 的根是？",
                  "stem_latex": "x^2-5x+6=0",
                  "options": [
                    {"key": "A", "text": "x=1 或 x=6"},
                    {"key": "B", "text": "x=2 或 x=3"}
                  ]
                }
              }]
            }
            """)
        }
        let client = makeClient()

        let detail = try await client.getPracticeSet(id: setID)

        #expect(detail.set.id == setID)
        #expect(detail.set.status == .inProgress)
        #expect(detail.items.count == 1)
        let item = detail.items[0]
        #expect(item.itemID == itemID)
        #expect(item.seq == 1)
        #expect(item.problem?.stemText == "方程 x²-5x+6=0 的根是？")
        #expect(item.problem?.stemLatex == "x^2-5x+6=0")
        #expect(item.problem?.options?.count == 2)
        #expect(item.problem?.options?[1].key == "B")
    }

    @Test("submitPracticeAnswers：交卷 body 为 {answers:[{item_id,user_answer,duration_ms,attempt_id}]}")
    func submitAnswersBodyFormat() async throws {
        let setID = UUID()
        let itemID = UUID()
        let attemptID = UUID()
        let observed = TokenRefreshTests.LockedBox<(method: String?, body: Data?)?>(nil)
        StubURLProtocol.setHandler(forPath: "/practice/sets/\(setID.uuidString.lowercased())/answers") { request in
            observed.withLock {
                $0 = (request.httpMethod, StubURLProtocolSupport.bodyData(request))
            }
            return StubURLProtocolSupport.jsonResponse(request, status: 200, json: """
            {"graded_auto": 1, "pending_llm": 1, "preliminary_score": 50.0}
            """)
        }
        let client = makeClient()

        let result = try await client.submitPracticeAnswers(
            setID: setID,
            answers: [
                PracticeAnswerSheet.Answer(itemID: itemID, userAnswer: "B", durationMS: 12000, attemptID: attemptID),
                PracticeAnswerSheet.Answer(itemID: UUID(), userAnswer: "略"),
            ]
        )

        #expect(result.gradedAuto == 1)
        #expect(result.pendingLLM == 1)
        #expect(result.preliminaryScore == 50.0)

        let seen = observed.get()
        #expect(seen?.method == "POST")
        let body = try #require(seen?.body)
        let value = try JSONDecoder().decode(JSONValue.self, from: body)
        var answers: [JSONValue] = []
        if case .array(let list)? = value["answers"] { answers = list }
        #expect(answers.count == 2)
        #expect(answers[0]["item_id"] == .string(itemID.uuidString))
        #expect(answers[0]["user_answer"] == .string("B"))
        #expect(answers[0]["duration_ms"] == .int(12000))
        #expect(answers[0]["attempt_id"] == .string(attemptID.uuidString))
        #expect(answers[1]["user_answer"] == .string("略"))
        #expect(answers[1]["duration_ms"] == nil, "无耗时记录时缺省 duration_ms")
        if case .string(let raw)? = answers[1]["attempt_id"] {
            #expect(UUID(uuidString: raw) != nil, "attempt_id 为合法 uuid 字符串")
        } else {
            Issue.record("answers[1] 缺少 attempt_id")
        }
    }

    @Test("getPracticeResult：成绩单解码，含判分中条目（is_correct=null）")
    func getResultDecode() async throws {
        let setID = UUID()
        let itemID = UUID()
        StubURLProtocol.setHandler(forPath: "/practice/sets/\(setID.uuidString.lowercased())/result") { request in
            #expect(request.httpMethod == "GET")
            return StubURLProtocolSupport.jsonResponse(request, status: 200, json: """
            {
              "set": {
                "id": "\(setID.uuidString.lowercased())",
                "status": "FINISHED",
                "total_count": 1,
                "score": 0.0,
                "created_at": "2026-10-10T09:00:00Z"
              },
              "items": [{
                "item_id": "\(itemID.uuidString.lowercased())",
                "seq": 1,
                "problem": {
                  "id": "\(UUID().uuidString.lowercased())",
                  "content": {"stem_text": "求 f(3)", "answer": "3", "analysis": "代入计算"},
                  "ai_generated": true
                },
                "user_answer": "5",
                "is_correct": null,
                "graded_by": "LLM",
                "duration_ms": 30000
              }]
            }
            """)
        }
        let client = makeClient()

        let result = try await client.getPracticeResult(setID: setID)

        #expect(result.set.status == .finished)
        #expect(result.items.count == 1)
        #expect(result.items[0].isCorrect == nil)
        #expect(result.items[0].gradedBy == .llm)
        #expect(result.items[0].userAnswer == "5")
        #expect(result.items[0].problem?.content?.answer == "3")
    }

    @Test("reportPracticeProblem：类别与说明按契约提交，204 空响应")
    func reportProblemRequest() async throws {
        let problemID = UUID()
        let observed = TokenRefreshTests.LockedBox<(method: String?, body: Data?)?>(nil)
        StubURLProtocol.setHandler(forPath: "/practice/problems/\(problemID.uuidString.lowercased())/report") { request in
            observed.withLock { $0 = (request.httpMethod, StubURLProtocolSupport.bodyData(request)) }
            return StubURLProtocolSupport.jsonResponse(request, status: 204, json: "")
        }

        try await makeClient().reportPracticeProblem(
            problemID: problemID,
            reason: "参考答案错误",
            categories: [.wrongAnswer, .badStem]
        )

        let seen = observed.get()
        #expect(seen?.method == "POST")
        let body = try #require(seen?.body)
        let value = try JSONDecoder().decode(JSONValue.self, from: body)
        #expect(value["reason"] == .string("参考答案错误"))
        #expect(value["categories"] == .array([.string("WRONG_ANSWER"), .string("BAD_STEM")]))
    }

    @Test("reportPracticeProblem：5xx 不自动重试，非法输入不发请求")
    func reportProblemDoesNotRetryOrSendInvalidInput() async throws {
        let problemID = UUID()
        let calls = TokenRefreshTests.LockedBox<Int>(0)
        StubURLProtocol.setHandler(forPath: "/practice/problems/\(problemID.uuidString.lowercased())/report") { request in
            calls.withLock { $0 += 1 }
            return StubURLProtocolSupport.jsonResponse(request, status: 500, json: #"{"message":"failed"}"#)
        }
        let client = makeClient()

        await #expect(throws: APIClient.APIError.self) {
            try await client.reportPracticeProblem(problemID: problemID)
        }
        #expect(calls.get() == 1)
        await #expect(throws: APIClient.APIError.self) {
            try await client.reportPracticeProblem(problemID: problemID, categories: [])
        }
        await #expect(throws: APIClient.APIError.self) {
            try await client.reportPracticeProblem(problemID: problemID, reason: String(repeating: "x", count: 501))
        }
        #expect(calls.get() == 1)
    }

    @Test("practiceItemToMistake：POST /practice/items/{id}/to-mistake → 201 Mistake")
    func itemToMistakeDecode() async throws {
        let itemID = UUID()
        let mistakeID = UUID()
        let observed = TokenRefreshTests.LockedBox<String??>(nil)
        StubURLProtocol.setHandler(forPath: "/practice/items/\(itemID.uuidString.lowercased())/to-mistake") { request in
            observed.withLock { $0 = request.httpMethod }
            return StubURLProtocolSupport.jsonResponse(request, status: 201, json: """
            {
              "id": "\(mistakeID.uuidString.lowercased())",
              "subject_id": 1,
              "content": {"stem_text": "求 f(3)", "answer": "3"},
              "mastery": "UNMASTERED",
              "ocr_status": "NONE",
              "source": "practice",
              "created_at": "2026-10-10T12:00:00Z",
              "updated_at": "2026-10-10T12:00:00Z"
            }
            """)
        }
        let client = makeClient()

        let mistake = try await client.practiceItemToMistake(itemID: itemID)

        #expect(observed.get()! == "POST")
        #expect(mistake.id == mistakeID)
        #expect(mistake.source == "practice")
        #expect(mistake.content.answer == "3")
    }
}
