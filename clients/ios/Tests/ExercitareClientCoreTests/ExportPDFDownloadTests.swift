import Foundation
import Testing
@testable import ExercitareClientCore

@Suite(.serialized)
struct ExportPDFDownloadTests {
    private func job(_ url: String?, status: ExportStatus = .done, id: UUID = UUID()) -> ExportJob {
        ExportJob(id: id, type: .workbook, status: status, downloadURL: url)
    }

    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("pdf-\(UUID().uuidString)")
    }

    @Test("状态机：start→succeeded/failed，下载中重复 start 无效，失败可重试")
    func stateMachine() {
        var state = ExportDownloadState.idle.reduce(.start)
        #expect(state == .downloading)
        #expect(state.reduce(.start) == .downloading)
        #expect(ExportDownloadState.idle.reduce(.succeeded(URL(fileURLWithPath: "/x"))) == .idle)
        state = state.reduce(.failed(.expired))
        #expect(state == .failed(.expired))
        #expect(state.reduce(.start) == .downloading)
        let ok = URL(fileURLWithPath: "/a.pdf")
        #expect(ExportDownloadState.downloading.reduce(.succeeded(ok)) == .ready(ok))
        #expect(ExportDownloadState.ready(ok).reduce(.reset) == .idle)
    }

    @Test("URL 解析与状态码映射")
    func mapping() throws {
        #expect(throws: ExportDownloadError.notReady) { try ExportPDFDownloader.resolveURL(job(nil)) }
        #expect(throws: ExportDownloadError.notReady) {
            try ExportPDFDownloader.resolveURL(job("https://x/a.pdf", status: .rendering))
        }
        #expect(throws: ExportDownloadError.localPath("/srv/a.pdf")) {
            try ExportPDFDownloader.resolveURL(job("/srv/a.pdf"))
        }
        #expect(try ExportPDFDownloader.resolveURL(job("https://x/a.pdf")).host == "x")
        #expect(ExportPDFDownloader.mapStatus(200) == nil)
        #expect(ExportPDFDownloader.mapStatus(403) == .expired)
        #expect(ExportPDFDownloader.mapStatus(410) == .expired)
        #expect(ExportPDFDownloader.mapStatus(404) == .notFound)
        #expect(ExportPDFDownloader.mapStatus(503) == .server(status: 503))
        #expect(ExportPDFDownloader.mapStatus(418) == .http(status: 418))
    }

    @Test("下载成功写文件、无效内容被拒")
    func downloadAndValidate() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        StubURLProtocol.setHandler(forPath: "/dl/ok.pdf") { req in
            (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
             Data("%PDF-1.7 body".utf8))
        }
        StubURLProtocol.setHandler(forPath: "/dl/bad.pdf") { req in
            StubURLProtocolSupport.jsonResponse(req, json: "<html/>")
        }
        let session = StubURLProtocolSupport.makeSession()
        let file = try await ExportPDFDownloader.download(job: job("https://s3.local/dl/ok.pdf"), to: dir, session: session)
        #expect(try Data(contentsOf: file).starts(with: Data("%PDF-".utf8)))
        await #expect(throws: ExportDownloadError.invalidPDF) {
            try await ExportPDFDownloader.download(job: job("https://s3.local/dl/bad.pdf"), to: dir, session: session)
        }
    }

    @Test("过期（403）后刷新任务并重试一次；刷新失败报 expired")
    func expiryRefresh() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        StubURLProtocol.setHandler(forPath: "/dl/old.pdf") { req in
            StubURLProtocolSupport.jsonResponse(req, status: 403, json: "Request has expired")
        }
        StubURLProtocol.setHandler(forPath: "/dl/new.pdf") { req in
            (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
             Data("%PDF-1.4 new".utf8))
        }
        let session = StubURLProtocolSupport.makeSession()
        let id = UUID()
        let file = try await ExportPDFDownloader.downloadRefreshingOnExpiry(
            job: job("https://s3.local/dl/old.pdf", id: id), to: dir, session: session
        ) { refreshedID in
            #expect(refreshedID == id)
            return self.job("https://s3.local/dl/new.pdf", id: id)
        }
        #expect(FileManager.default.fileExists(atPath: file.path))
        await #expect(throws: ExportDownloadError.expired) {
            try await ExportPDFDownloader.downloadRefreshingOnExpiry(
                job: job("https://s3.local/dl/old.pdf"), to: dir, session: session
            ) { _ in throw URLError(.notConnectedToInternet) }
        }
    }
}
