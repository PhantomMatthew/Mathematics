import Foundation

/// PDF 下载错误（面向 UI 的稳定分类）
public enum ExportDownloadError: Error, Equatable, Sendable, LocalizedError {
    /// 预签名链接过期/被拒（403/410）：可刷新任务获取新链接后重试
    case expired
    /// 任务未完成或没有下载地址
    case notReady
    /// local dev：download_url 是服务器本地路径，无法下载
    case localPath(String)
    case notFound
    case server(status: Int)
    case http(status: Int)
    /// 响应不是有效 PDF（缺 %PDF 头或为空）
    case invalidPDF
    case network(String)
    case storage(String)

    public var errorDescription: String? {
        switch self {
        case .expired: return "下载链接已过期，请重新获取"
        case .notReady: return "导出文件尚未生成完成"
        case .localPath(let path): return "开发模式：文件位于服务器本地路径\n\(path)"
        case .notFound: return "导出文件不存在或已被清理，请重新导出"
        case .server(let status): return "服务器暂时不可用（\(status)），请稍后重试"
        case .http(let status): return "下载失败（HTTP \(status)）"
        case .invalidPDF: return "下载内容不是有效的 PDF 文件"
        case .network(let message): return "网络异常：\(message)"
        case .storage(let message): return "保存文件失败：\(message)"
        }
    }

    /// 是否值得「刷新任务取新链接」再试一次
    public var isRefreshable: Bool { self == .expired }
}

/// 下载状态机（UI 驱动：idle → downloading → ready / failed）
public enum ExportDownloadState: Equatable, Sendable {
    case idle
    case downloading
    case ready(URL)
    case failed(ExportDownloadError)

    public enum Event: Equatable, Sendable {
        case start
        case succeeded(URL)
        case failed(ExportDownloadError)
        case reset
    }

    /// 纯转移函数：下载中不接受重复 start；ready/failed 可再次 start（重试）
    public func reduce(_ event: Event) -> ExportDownloadState {
        switch (self, event) {
        case (.downloading, .start): return self
        case (_, .start): return .downloading
        case (.downloading, .succeeded(let url)): return .ready(url)
        case (.downloading, .failed(let error)): return .failed(error)
        case (_, .reset): return .idle
        default: return self
        }
    }

    public var isBusy: Bool { self == .downloading }
}

public enum ExportPDFDownloader {
    /// 校验并解析下载地址：仅 http(s) 可下载，其它视为 local dev 路径
    public static func resolveURL(_ job: ExportJob) throws -> URL {
        guard job.status == .done, let text = job.downloadURL, !text.isEmpty else {
            throw ExportDownloadError.notReady
        }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw ExportDownloadError.localPath(text)
        }
        return url
    }

    public static func mapStatus(_ status: Int) -> ExportDownloadError? {
        switch status {
        case 200..<300: return nil
        case 403, 410: return .expired
        case 404: return .notFound
        case 500..<600: return .server(status: status)
        default: return .http(status: status)
        }
    }

    public static func isPDF(_ data: Data) -> Bool {
        data.count > 5 && data.prefix(5) == Data("%PDF-".utf8)
    }

    /// 下载到 directory/<exportID>.pdf。预签名 URL 自带签名，不附 Authorization。
    public static func download(
        job: ExportJob, to directory: URL, session: URLSession = .shared
    ) async throws -> URL {
        let url = try resolveURL(job)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: URLRequest(url: url))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ExportDownloadError.network(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, let error = mapStatus(http.statusCode) { throw error }
        guard isPDF(data) else { throw ExportDownloadError.invalidPDF }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("\(job.id.uuidString.lowercased()).pdf")
            try data.write(to: file, options: .atomic)
            return file
        } catch {
            throw ExportDownloadError.storage(error.localizedDescription)
        }
    }

    /// 带过期处理的下载：遇到 expired 时调用 refresh 取新任务（新预签名链接）并重试一次。
    public static func downloadRefreshingOnExpiry(
        job: ExportJob, to directory: URL, session: URLSession = .shared,
        refresh: @Sendable (UUID) async throws -> ExportJob
    ) async throws -> URL {
        do {
            return try await download(job: job, to: directory, session: session)
        } catch let error as ExportDownloadError where error.isRefreshable {
            let fresh: ExportJob
            do { fresh = try await refresh(job.id) } catch { throw ExportDownloadError.expired }
            return try await download(job: fresh, to: directory, session: session)
        }
    }
}
