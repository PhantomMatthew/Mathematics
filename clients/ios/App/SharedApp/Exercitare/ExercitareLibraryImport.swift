import Foundation
import PDFKit
import UniformTypeIdentifiers

enum ExercitareLibraryImportError: LocalizedError, Equatable {
    case unsupported
    case unreadable
    case encryptedPDF
    case empty
    case oversized(Int)
    case tooManyPages

    var errorDescription: String? {
        switch self {
        case .unsupported: "只支持 PDF、Markdown、纯文本和 JPG、PNG、HEIC、WebP、GIF、BMP、TIFF 图片"
        case .unreadable: "无法读取文件内容"
        case .encryptedPDF: "暂不支持加密 PDF"
        case .empty: "文件中没有可提取的文字；扫描版 PDF 请先进行 OCR"
        case .oversized(let limit): "文件超过 \(limit) MiB 上限"
        case .tooManyPages: "单个 PDF 不能超过 500 页"
        }
    }
}

enum ExercitareLibraryTextExtractor {
    static let supportedExtensions: Set<String> = ["pdf", "md", "markdown", "txt", "text"]
    static let supportedImageExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "bmp", "tif", "tiff"]

    static var supportedContentTypes: [UTType] {
        [.pdf, .plainText, .image] + [UTType(filenameExtension: "md")].compactMap { $0 }
    }

    static func supports(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased()) || isImage(url)
    }

    static func isImage(_ url: URL) -> Bool {
        supportedImageExtensions.contains(url.pathExtension.lowercased())
    }

    static func extract(from url: URL) throws -> [String] {
        let ext = url.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else { throw ExercitareLibraryImportError.unsupported }
        let paragraphs: [String]
        if ext == "pdf" {
            guard let document = PDFDocument(url: url) else { throw ExercitareLibraryImportError.unreadable }
            guard !document.isLocked else { throw ExercitareLibraryImportError.encryptedPDF }
            guard document.pageCount <= 500 else { throw ExercitareLibraryImportError.tooManyPages }
            paragraphs = (0..<document.pageCount).flatMap { index -> [String] in
                guard let text = document.page(at: index)?.string else { return [] }
                return self.paragraphs(from: text)
            }
        } else {
            let data: Data
            do { data = try Data(contentsOf: url) } catch { throw ExercitareLibraryImportError.unreadable }
            guard let text = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .utf16)
                    ?? String(data: data, encoding: .utf16LittleEndian)
                    ?? String(data: data, encoding: .utf16BigEndian) else {
                throw ExercitareLibraryImportError.unreadable
            }
            paragraphs = self.paragraphs(from: text)
        }
        guard !paragraphs.isEmpty else { throw ExercitareLibraryImportError.empty }
        return paragraphs
    }

    static func paragraphs(from source: String) -> [String] {
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var output: [String] = []
        var current = ""

        func append(_ text: String) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return }
            output.append(contentsOf: split(value))
        }
        func flush() {
            append(current)
            current = ""
        }

        for rawLine in normalized.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                flush()
                continue
            }
            if line.range(of: "^#{1,6}\\s+", options: .regularExpression) != nil {
                flush()
                let heading = line.replacingOccurrences(of: "^#{1,6}\\s+", with: "", options: .regularExpression)
                append(heading)
            } else {
                current += (current.isEmpty ? "" : "\n") + line
            }
        }
        flush()
        return output
    }

    private static func split(_ text: String, limit: Int = 1600) -> [String] {
        guard text.count > limit else { return [text] }
        var result: [String] = []
        var remainder = Substring(text)
        while remainder.count > limit {
            let end = remainder.index(remainder.startIndex, offsetBy: limit)
            let candidate = remainder[..<end]
            let breakAt = candidate.lastIndex { $0 == "\n" || $0 == "。" || $0 == "！" || $0 == "？" || $0 == ";" || $0 == "；" }
            let cut = breakAt.map { remainder.index(after: $0) } ?? end
            let part = remainder[..<cut].trimmingCharacters(in: .whitespacesAndNewlines)
            if !part.isEmpty { result.append(part) }
            remainder = remainder[cut...]
        }
        let last = remainder.trimmingCharacters(in: .whitespacesAndNewlines)
        if !last.isEmpty { result.append(last) }
        return result
    }
}


struct ExercitareLibraryArchive: Codable {
    var files: [ExercitareFile]
    var sections: [ExercitareSection]
}

enum ExercitareLibraryPersistence {
    static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Exercitare", isDirectory: true)
            .appendingPathComponent("imported-library.json")
    }

    private static func backupURL(for url: URL) -> URL {
        url.deletingPathExtension().appendingPathExtension("backup.json")
    }

    static func load(from url: URL) throws -> ExercitareLibraryArchive? {
        let manager = FileManager.default
        let backup = backupURL(for: url)
        if !manager.fileExists(atPath: url.path), manager.fileExists(atPath: backup.path) {
            try manager.copyItem(at: backup, to: url)
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try JSONDecoder().decode(ExercitareLibraryArchive.self, from: data)
    }

    static func save(_ archive: ExercitareLibraryArchive, to url: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(archive)
        let backup = backupURL(for: url)
        var coordinationError: NSError?
        var saveError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { coordinatedURL in
            do {
                if manager.fileExists(atPath: coordinatedURL.path) {
                    if manager.fileExists(atPath: backup.path) { try manager.removeItem(at: backup) }
                    try manager.copyItem(at: coordinatedURL, to: backup)
                }
                try data.write(to: coordinatedURL, options: .atomic)
                if manager.fileExists(atPath: backup.path) { try manager.removeItem(at: backup) }
            } catch {
                saveError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let saveError { throw saveError }
    }
}
