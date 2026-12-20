import Foundation
import Testing
@testable import ExercitareClientCore

/// 导出链路的 API 用例（openapi.yaml /exports）：
/// createExport 请求体 snake_case + 202 解码 / listExports CursorPage 分页 /
/// getExport 状态与 download_url（null 与预签名两种）。
/// /exports 是固定路径且各用例 handler 不同，故本套件串行执行。
@Suite(.serialized)
struct ExportTests {

    private func makeClient() -> APIClient {
        APIClient(
            configuration: .init(baseURL: URL(string: "https://stub.local")!, deviceID: UUID()),
            session: StubURLProtocolSupport.makeSession(),
            tokenProvider: { "access-token" }
        )
    }

    @Test("createExport：POST /exports 请求体 type/filters/options + 202 受理解码")
    func createExportRoundTrip() async throws {
        let exportID = UUID()
        let observed = TokenRefreshTests.LockedBox<(method: String?, auth: String?, body: Data?)?>(nil)
        StubURLProtocol.setHandler(forPath: "/exports") { request in
            observed.withLock {
                $0 = (request.httpMethod,
                      request.value(forHTTPHeaderField: "Authorization"),
                      StubURLProtocolSupport.bodyData(request))
            }
            return StubURLProtocolSupport.jsonResponse(request, status: 202, json: """
            {"export_id": "\(exportID.uuidString.lowercased())", "status": "PENDING"}
            """)
        }
        let client = makeClient()

        let result = try await client.createExport(
            type: .retestPaper,
            filters: ExportFilters(subjectID: 1, kpIDs: [11, 12], mastery: ["UNMASTERED"],
                                   dateFrom: "2026-09-01", dateTo: "2026-10-01"),
            options: ExportOptions(includeAnswers: true, shuffle: false, questionLimit: 25)
        )

        #expect(result.exportID == exportID)
        #expect(result.status == .pending)

        let seen = observed.get()
        #expect(seen?.method == "POST")
        #expect(seen?.auth == "Bearer access-token")
        let body = try JSONDecoder().decode(JSONValue.self, from: try #require(seen?.body))
        #expect(body["type"] == .string("RETEST_PAPER"))
        #expect(body["filters"]?["subject_id"] == .int(1))
        #expect(body["filters"]?["kp_ids"] == .array([.int(11), .int(12)]))
        #expect(body["filters"]?["mastery"] == .array([.string("UNMASTERED")]))
        #expect(body["filters"]?["date_from"] == .string("2026-09-01"))
        #expect(body["filters"]?["date_to"] == .string("2026-10-01"))
        #expect(body["options"]?["include_answers"] == .bool(true))
        #expect(body["options"]?["shuffle"] == .bool(false))
        #expect(body["options"]?["question_limit"] == .int(25))
    }

    @Test("createExport：不带 filters/options 时请求体只含 type")
    func createExportMinimalBody() async throws {
        let observed = TokenRefreshTests.LockedBox<Data??>(nil)
        StubURLProtocol.setHandler(forPath: "/exports") { request in
            observed.withLock { $0 = StubURLProtocolSupport.bodyData(request) }
            return StubURLProtocolSupport.jsonResponse(request, status: 202, json: """
            {"export_id": "\(UUID().uuidString.lowercased())", "status": "PENDING"}
            """)
        }
        let client = makeClient()

        _ = try await client.createExport(type: .workbook)

        let body = try JSONDecoder().decode(JSONValue.self, from: try #require(observed.get()!))
        #expect(body["type"] == .string("WORKBOOK"))
        #expect(body["filters"] == nil, "可选字段缺省不输出")
        #expect(body["options"] == nil, "可选字段缺省不输出")
    }

    @Test("listExports：GET /exports?cursor= 分页解码（download_url 为 null）")
    func listExportsDecodesCursorPage() async throws {
        let jobID = UUID()
        let observed = TokenRefreshTests.LockedBox<(method: String?, query: String?)?>(nil)
        StubURLProtocol.setHandler(forPath: "/exports") { request in
            observed.withLock {
                $0 = (request.httpMethod, request.url?.query)
            }
            return StubURLProtocolSupport.jsonResponse(request, status: 200, json: """
            {
              "items": [
                {
                  "id": "\(jobID.uuidString.lowercased())",
                  "type": "WORKBOOK",
                  "status": "RENDERING",
                  "download_url": null,
                  "page_count": null,
                  "created_at": "2026-10-10T12:00:00Z"
                }
              ],
              "next_cursor": "cursor-abc",
              "has_more": true
            }
            """)
        }
        let client = makeClient()

        let page = try await client.listExports(cursor: "cursor-prev", limit: 20)

        #expect(page.items.count == 1)
        #expect(page.items[0].id == jobID)
        #expect(page.items[0].type == .workbook)
        #expect(page.items[0].status == .rendering)
        #expect(page.items[0].status?.isTerminal == false)
        #expect(page.items[0].downloadURL == nil, "download_url null 解码为 nil")
        #expect(page.items[0].pageCount == nil)
        #expect(page.items[0].createdAt != nil)
        #expect(page.nextCursor == "cursor-abc")
        #expect(page.hasMore == true)

        let seen = observed.get()
        #expect(seen?.method == "GET")
        #expect(seen?.query?.contains("cursor=cursor-prev") == true)
        #expect(seen?.query?.contains("limit=20") == true)
    }

    @Test("getExport：GET /exports/{id} 解码 DONE 任务（预签名 download_url + page_count）")
    func getExportDecodesDoneJob() async throws {
        let jobID = UUID()
        let path = "/exports/\(jobID.uuidString.lowercased())"
        let downloadURL = "https://stub.local/exports/u1/\(jobID.uuidString.lowercased()).pdf?X-Amz-Signature=abc123&X-Amz-Expires=3600"
        let observed = TokenRefreshTests.LockedBox<(method: String?, auth: String?)?>(nil)
        StubURLProtocol.setHandler(forPath: path) { request in
            observed.withLock {
                $0 = (request.httpMethod, request.value(forHTTPHeaderField: "Authorization"))
            }
            return StubURLProtocolSupport.jsonResponse(request, status: 200, json: """
            {
              "id": "\(jobID.uuidString.lowercased())",
              "type": "RETEST_PAPER",
              "status": "DONE",
              "download_url": "\(downloadURL)",
              "page_count": 6,
              "created_at": "2026-10-10T12:00:00Z"
            }
            """)
        }
        let client = makeClient()

        let job = try await client.getExport(id: jobID)

        #expect(job.id == jobID)
        #expect(job.type == .retestPaper)
        #expect(job.status == .done)
        #expect(job.status?.isTerminal == true)
        #expect(job.downloadURL == downloadURL, "预签名 URL 原样返回（含 X-Amz-Signature query）")
        #expect(job.pageCount == 6)

        let seen = observed.get()
        #expect(seen?.method == "GET")
        // 状态查询走网关需 Bearer；免鉴权的是 download_url 本身的打开（客户端不经 APIClient）
        #expect(seen?.auth == "Bearer access-token")
    }

    @Test("getExport：FAILED 终态解码")
    func getExportDecodesFailedJob() async throws {
        let jobID = UUID()
        StubURLProtocol.setHandler(forPath: "/exports/\(jobID.uuidString.lowercased())") { request in
            StubURLProtocolSupport.jsonResponse(request, status: 200, json: """
            {
              "id": "\(jobID.uuidString.lowercased())",
              "type": "WORKBOOK",
              "status": "FAILED",
              "download_url": null,
              "page_count": null,
              "created_at": "2026-10-10T12:00:00Z"
            }
            """)
        }
        let client = makeClient()

        let job = try await client.getExport(id: jobID)

        #expect(job.status == .failed)
        #expect(job.status?.isTerminal == true, "FAILED 是终态，轮询停止")
        #expect(job.downloadURL == nil)
    }

    @Test("ExportFilters.isEmpty：全空为 true，任一字段有值即非空")
    func filtersIsEmpty() {
        #expect(ExportFilters().isEmpty)
        #expect(ExportFilters(kpIDs: [], mastery: []).isEmpty, "空数组视为无筛选")
        #expect(!ExportFilters(subjectID: 1).isEmpty)
        #expect(!ExportFilters(kpIDs: [11]).isEmpty)
        #expect(!ExportFilters(mastery: ["UNMASTERED"]).isEmpty)
        #expect(!ExportFilters(dateFrom: "2026-10-01").isEmpty)
        #expect(!ExportFilters(dateTo: "2026-10-11").isEmpty)
    }

    @Test("ExportFilters.dayString：yyyy-MM-dd，按传入时区取日历日")
    func filtersDayString() {
        // 2026-10-11T16:00:00Z：GMT 是 10-11，东八区已是 10-12
        let date = Date(timeIntervalSince1970: 1_791_734_400)
        let gmt = TimeZone(secondsFromGMT: 0)!
        let gmtPlus8 = TimeZone(secondsFromGMT: 8 * 3600)!
        #expect(ExportFilters.dayString(date, timeZone: gmt) == "2026-10-11")
        #expect(ExportFilters.dayString(date, timeZone: gmtPlus8) == "2026-10-12")
    }
}
