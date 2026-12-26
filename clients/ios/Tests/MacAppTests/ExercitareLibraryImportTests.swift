import AppKit
import ExercitareClientCore
import XCTest
@testable import ExercitareMac

private struct ExercitareStubTextRecognizer: OnDeviceTextRecognizing {
    let text: String
    func recognizeText(in imageData: Data) async throws -> String { text }
}

@MainActor
final class ExercitareLibraryImportTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func pngData() throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 180, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    private func waitForImport(_ store: ExercitareStore, named name: String) async throws -> ExercitareFile {
        for _ in 0..<100 {
            if let file = store.files.first(where: { $0.name == name }), file.progress == 100 { return file }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("等待导入完成超时：\(name)")
        return try XCTUnwrap(store.files.first { $0.name == name })
    }

    func testCompetitionIsADefaultTag() {
        XCTAssertTrue(ExercitareStore().tags.contains { $0.name == "竞赛" })
        XCTAssertTrue(MockServices.Tags.sampleTags.contains { $0.name == "竞赛" && $0.isSystem })
    }

    func testMarkdownParagraphsKeepMathAndSplitHeadings() {
        let paragraphs = ExercitareLibraryTextExtractor.paragraphs(from: """
        # 第一章 函数

        二次函数 $y=x^2$ 的图像是一条抛物线。
        对称轴是 $x=0$。

        ## 1.1 顶点

        顶点坐标是 $(0,0)$。
        """)
        XCTAssertEqual(paragraphs, [
            "第一章 函数",
            "二次函数 $y=x^2$ 的图像是一条抛物线。\n对称轴是 $x=0$。",
            "1.1 顶点",
            "顶点坐标是 $(0,0)$。"
        ])
    }

    func testImportMarkdownTextbookCanBeReadSearchedAndRemoved() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("竞赛教程.md")
        try "# 容斥原理\n\n两个集合并集的元素个数使用容斥原理计算。\n\n公式为 $|A\\cup B|=|A|+|B|-|A\\cap B|$。"
            .write(to: url, atomically: true, encoding: .utf8)
        let store = ExercitareStore()
        let originalSectionCount = store.sections.count

        store.importFiles([url], asTextbook: true)
        let file = try await waitForImport(store, named: "竞赛教程.md")

        XCTAssertNil(file.failure)
        XCTAssertTrue(file.isTextbook)
        XCTAssertEqual(file.paragraphs.count, 3)
        let section = try XCTUnwrap(store.sections.first { $0.fileID == file.id })
        XCTAssertEqual(store.sections.count, originalSectionCount + 1)
        XCTAssertEqual(section.title, "竞赛教程")
        XCTAssertEqual(store.libSection, section.id)
        XCTAssertEqual(store.libTab, .book)
        XCTAssertTrue(store.kbSearch("容斥原理").contains { $0.kind == .section && $0.refID == section.id })
        XCTAssertFalse(store.kbSearch("容斥原理").contains { $0.kind == .file }, "教材正文只在教材目录中索引一次")

        store.removeFile(file.id)
        XCTAssertNil(store.files.first { $0.id == file.id })
        XCTAssertNil(store.sections.first { $0.fileID == file.id })
        XCTAssertTrue(store.kbSearch("容斥原理").isEmpty)
    }

    func testImportPlainTextAsReferenceMaterial() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("课堂讲义.txt")
        try "换元法\n\n求复合函数导数时可以使用换元法。".write(to: url, atomically: true, encoding: .utf8)
        let store = ExercitareStore()
        let originalSectionCount = store.sections.count

        store.importFiles([url])
        let file = try await waitForImport(store, named: "课堂讲义.txt")

        XCTAssertNil(file.failure)
        XCTAssertFalse(file.isTextbook)
        XCTAssertEqual(store.sections.count, originalSectionCount)
        XCTAssertTrue(store.kbSearch("换元法").contains { $0.kind == .file && $0.refID == file.id })
    }

    func testExtractsRealPDFText() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("PDF教材.pdf")
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
        view.string = "PDF 教材\n二次函数的对称轴是 x = -b / 2a。"
        try view.dataWithPDF(inside: view.bounds).write(to: url)

        let paragraphs = try ExercitareLibraryTextExtractor.extract(from: url)
        XCTAssertTrue(paragraphs.joined(separator: "\n").contains("二次函数的对称轴"))
    }

    func testRejectsUnsupportedAndEmptyDocuments() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let unsupported = directory.appendingPathComponent("讲义.docx")
        try Data("not a supported document".utf8).write(to: unsupported)
        XCTAssertThrowsError(try ExercitareLibraryTextExtractor.extract(from: unsupported)) { error in
            XCTAssertEqual(error as? ExercitareLibraryImportError, .unsupported)
        }

        let empty = directory.appendingPathComponent("空白.md")
        try Data(" \n\n".utf8).write(to: empty)
        XCTAssertThrowsError(try ExercitareLibraryTextExtractor.extract(from: empty)) { error in
            XCTAssertEqual(error as? ExercitareLibraryImportError, .empty)
        }
    }

    func testImportedTextbookAndIndexRestoreAfterReopeningStore() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("持久化教材.md")
        let storage = directory.appendingPathComponent("library.json")
        try "# 数论\n\n最大公因数可以使用辗转相除法计算。".write(to: source, atomically: true, encoding: .utf8)
        let store = ExercitareStore(libraryStorageURL: storage)
        store.importFiles([source], asTextbook: true)
        let file = try await waitForImport(store, named: "持久化教材.md")
        XCTAssertNil(file.failure)

        let restored = ExercitareStore(libraryStorageURL: storage)
        XCTAssertTrue(restored.files.contains { $0.id == file.id && $0.paragraphs.count == 2 })
        XCTAssertTrue(restored.sections.contains { $0.fileID == file.id && $0.title == "持久化教材" })
        XCTAssertTrue(restored.kbSearch("辗转相除法").contains { $0.kind == .section })

        restored.removeFile(file.id)
        let removed = ExercitareStore(libraryStorageURL: storage)
        XCTAssertFalse(removed.files.contains { $0.id == file.id })
        XCTAssertFalse(removed.sections.contains { $0.fileID == file.id })
    }

    func testImportPNGTextbookUsesOCRAndRestoresOriginalImage() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("三角函数.png")
        let storage = directory.appendingPathComponent("library.json")
        try pngData().write(to: source)
        let recognizer = ExercitareStubTextRecognizer(text: "图片教材\n\n三角函数研究角度与边长之间的关系。")
        let store = ExercitareStore(libraryStorageURL: storage, libraryTextRecognizer: recognizer)

        store.importFiles([source], asTextbook: true)
        let file = try await waitForImport(store, named: "三角函数.png")

        XCTAssertNil(file.failure)
        XCTAssertTrue(file.isImage)
        XCTAssertEqual(file.paragraphs, ["图片教材", "三角函数研究角度与边长之间的关系。"])
        XCTAssertNotNil(file.imageData)
        XCTAssertTrue(store.kbSearch("三角函数").contains { $0.kind == .section && $0.refID == "textbook-\(file.id)" })
        try FileManager.default.removeItem(at: source)

        let restored = ExercitareStore(libraryStorageURL: storage, libraryTextRecognizer: nil)
        let restoredFile = try XCTUnwrap(restored.files.first { $0.id == file.id })
        XCTAssertEqual(restoredFile.imageData, file.imageData)
        XCTAssertNotNil(ExercitareImage(data: try XCTUnwrap(restoredFile.imageData)))
        XCTAssertTrue(restored.sections.contains { $0.fileID == file.id && $0.title == "三角函数" })
    }

    func testClearImportedLibraryDeletesArchiveAndCancelsSelection() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = directory.appendingPathComponent("library.json")
        let store = ExercitareStore(libraryStorageURL: storage)
        let file = ExercitareFile(id: "imported", name: "教材.txt", isImage: false, size: "1 KB", progress: 100, paragraphs: ["正文"], isTextbook: true)
        let section = ExercitareSection(id: "textbook-imported", no: "导入", title: "教材", page: 1,
                                read: false, lead: "正文", paras: [], figure: false, asks: [], coach: "", fileID: file.id)
        store.files.insert(file, at: 0)
        store.sections.append(section)
        store.libSection = section.id
        try store.persistImportedLibrary()
        XCTAssertTrue(FileManager.default.fileExists(atPath: storage.path))

        store.clearImportedLibrary()
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.path))
        XCTAssertFalse(store.files.contains { $0.id == file.id })
        XCTAssertFalse(store.sections.contains { $0.fileID == file.id })
        XCTAssertNotEqual(store.libSection, section.id)
    }

    func testCorruptArchiveIsReported() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = directory.appendingPathComponent("library.json")
        try Data("broken".utf8).write(to: storage)
        let store = ExercitareStore(libraryStorageURL: storage)
        XCTAssertNotNil(store.liveError)
    }

    func testOversizedDocumentIsRejectedBeforeStartingImport() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("oversized.pdf")
        FileManager.default.createFile(atPath: source.path, contents: Data())
        let handle = try FileHandle(forWritingTo: source)
        try handle.truncate(atOffset: 201 * 1024 * 1024)
        try handle.close()
        let store = ExercitareStore(libraryStorageURL: directory.appendingPathComponent("library.json"))
        let originalCount = store.files.count

        store.importFiles([source], asTextbook: true)
        XCTAssertEqual(store.files.count, originalCount)
        XCTAssertTrue(store.libraryImportTasks.isEmpty)
    }

    func testImageTextbookRendering() throws {
        let data = try pngData()
        let file = ExercitareFile(id: "image-book", name: "图片教材.png", isImage: true, size: "10 KB", progress: 100,
                          paragraphs: ["图片教材", "三角函数研究角度与边长之间的关系。"], isTextbook: true, imageData: data)
        let section = ExercitareSection(id: "textbook-image-book", no: "导入", title: "图片教材", page: 1,
                                read: false, lead: file.paragraphs[0], paras: Array(file.paragraphs.dropFirst()),
                                figure: false, asks: [], coach: "", fileID: file.id)
        try ExercitareSnapshotTests().assertDrawn("library-image-textbook") { store in
            store.files.insert(file, at: 0)
            store.sections.append(section)
            store.libSection = section.id
            store.go(.library)
        }
    }
}
