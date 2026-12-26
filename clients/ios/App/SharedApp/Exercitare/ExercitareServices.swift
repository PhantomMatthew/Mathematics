import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 朗读（系统语音）
@MainActor
final class ExercitareSpeaker: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var onFinish: (() -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        u.rate = 0.5
        synthesizer.speak(u)
    }

    func stop() {
        onFinish = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            let done = self.onFinish
            self.onFinish = nil
            done?()
        }
    }
}

@MainActor
enum ExercitareFiles {
    #if os(macOS)
    static func pickFiles(multiple: Bool, types: [UTType]) -> [URL] {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = multiple
        p.canChooseDirectories = false
        p.allowedContentTypes = types
        return p.runModal() == .OK ? p.urls : []
    }

    static func pickFolder() -> URL? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.prompt = "扫描文件夹"
        return p.runModal() == .OK ? p.url : nil
    }
    #endif

    static func save(suggestedName: String, type: UTType, data: Data) -> Bool {
        #if os(macOS)
        let p = NSSavePanel()
        p.nameFieldStringValue = suggestedName
        p.allowedContentTypes = [type]
        guard p.runModal() == .OK, let url = p.url else { return false }
        return (try? data.write(to: url)) != nil
        #else
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(suggestedName)
        guard (try? data.write(to: url)) != nil,
              let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let controller = scene.windows.first(where: \.isKeyWindow)?.rootViewController else { return false }
        let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.present(share, animated: true)
        return true
        #endif
    }
}

extension ExercitareStore {
    func exportBackup() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(makeBackup()) else { return }
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let name = String(format: "exercitare-backup-%04d%02d%02d.json", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        if ExercitareFiles.save(suggestedName: name, type: .json, data: data) { toast("备份文件已生成") }
    }

    func importBackup() {
        #if os(macOS)
        guard let url = ExercitareFiles.pickFiles(multiple: false, types: [.json]).first, let data = try? Data(contentsOf: url) else { return }
        let (b, err) = decodeBackup(data)
        if let err { toast(err); return }
        if let b { modal = .restore(b) }
        #else
        fileRequest = .backup
        #endif
    }

    func pickAvatar() {
        #if os(macOS)
        guard let url = ExercitareFiles.pickFiles(multiple: false, types: [.image]).first, let img = ExercitareImage(contentsOf: url) else { return }
        user.image = img
        touch()
        toast("头像已更新")
        #else
        fileRequest = .avatar
        #endif
    }

    func pickLibraryFiles() {
        #if os(macOS)
        importFiles(ExercitareFiles.pickFiles(multiple: true, types: ExercitareLibraryTextExtractor.supportedContentTypes))
        #else
        fileRequest = .library
        #endif
    }

    func pickTextbooks() {
        #if os(macOS)
        importFiles(ExercitareFiles.pickFiles(multiple: true, types: ExercitareLibraryTextExtractor.supportedContentTypes), asTextbook: true)
        #else
        fileRequest = .textbook
        #endif
    }

    #if os(iOS)
    func handleImportedFiles(_ result: Result<[URL], Error>) {
        guard let request = fileRequest else { return }
        fileRequest = nil
        switch result {
        case .failure:
            toast("没有读到所选文件")
        case .success(let urls):
            if request == .library || request == .textbook {
                importFiles(urls, asTextbook: request == .textbook)
                return
            }
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                switch request {
                case .avatar:
                    guard let data = try? Data(contentsOf: url), let image = ExercitareImage(data: data) else { continue }
                    user.image = image
                    touch()
                    toast("头像已更新")
                case .library, .textbook:
                    break
                case .backup:
                    guard let data = try? Data(contentsOf: url) else { continue }
                    let (backup, error) = decodeBackup(data)
                    if let error { toast(error); return }
                    if let backup { modal = .restore(backup) }
                case .capture:
                    guard let data = try? Data(contentsOf: url) else { continue }
                    liveCapture(photo: data, name: url.deletingPathExtension().lastPathComponent)
                case .captureFolder:
                    liveCaptureFolder(url)
                }
            }
        }
    }
    #endif
}
