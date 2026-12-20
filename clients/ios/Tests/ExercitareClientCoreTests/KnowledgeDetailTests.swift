import Foundation
import Testing
@testable import ExercitareClientCore

@Suite(.serialized)
struct KnowledgeDetailTests {
    private func makeClient() -> APIClient {
        APIClient(
            configuration: .init(baseURL: URL(string: "https://stub.local")!, deviceID: UUID()),
            session: StubURLProtocolSupport.makeSession(),
            tokenProvider: { "access-token" }
        )
    }

    @Test("知识点详情：路径与 my_stats / 关联数据解码")
    func detailRoundTrip() async throws {
        StubURLProtocol.setHandler(forPath: "/knowledge/points/11") { request in
            StubURLProtocolSupport.jsonResponse(request, json: """
            {"kp":{"id":11,"name":"求根公式"},"summary":"公式摘要","formulas":["x=1"],"examples":["例1"],"prereqs":[{"id":10,"name":"方程"}],"successors":[],"my_stats":{"mistake_count":3,"unmastered_count":2,"status":"WEAK"}}
            """)
        }

        let detail = try await makeClient().getKnowledgePoint(id: 11)

        #expect(detail.id == 11)
        #expect(detail.summary == "公式摘要")
        #expect(detail.formulas == ["x=1"])
        #expect(detail.prereqs.single?.id == 10)
        #expect(detail.successors.isEmpty)
        #expect(detail.myStats.status == .weak)
        #expect(detail.myStats.unmasteredCount == 2)
    }

    @Test("知识脉络：direction 与 max_depth 查询及节点解码")
    func lineageRoundTrip() async throws {
        let observed = TokenRefreshTests.LockedBox<String?>(nil)
        StubURLProtocol.setHandler(forPath: "/knowledge/points/11/lineage") { request in
            observed.withLock { $0 = request.url?.query }
            return StubURLProtocolSupport.jsonResponse(request, json: """
            {"root_id":11,"prereq_chain":[{"kp":{"id":10,"name":"方程"},"depth":1,"edge_type":"PREREQUISITE","my_status":"WEAK"}],"successors":[]}
            """)
        }

        let lineage = try await makeClient().getKnowledgeLineage(id: 11, direction: .prereq, maxDepth: 4)

        #expect(observed.get()?.contains("direction=prereq") == true)
        #expect(observed.get()?.contains("max_depth=4") == true)
        #expect(lineage.rootID == 11)
        #expect(lineage.prereqChain.single?.kp.id == 10)
        #expect(lineage.prereqChain.single?.myStatus == .weak)
        #expect(lineage.successors.isEmpty)
    }

    @Test("薄弱诊断：weak_prereqs 解码；非法深度不发请求")
    func diagnosisAndDepthValidation() async throws {
        StubURLProtocol.setHandler(forPath: "/knowledge/points/11/diagnosis") { request in
            StubURLProtocolSupport.jsonResponse(request, json: """
            {"kp_id":11,"weak_prereqs":[{"kp":{"id":10,"name":"方程"},"depth":1,"unmastered_count":2,"total_lapses":3}],"advice":"先补前置"}
            """)
        }

        let client = makeClient()
        let diagnosis = try await client.getKnowledgeDiagnosis(id: 11)

        #expect(diagnosis.kpID == 11)
        #expect(diagnosis.weakPrereqs.single?.totalLapses == 3)
        #expect(diagnosis.advice == "先补前置")
        await #expect(throws: APIClient.APIError.self) {
            _ = try await client.getKnowledgeLineage(id: 11, maxDepth: 7)
        }
    }
}

private extension Collection {
    var single: Element? { count == 1 ? first : nil }
}
