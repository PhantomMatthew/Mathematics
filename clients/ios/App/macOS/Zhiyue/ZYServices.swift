import SwiftUI
import AppKit
import AVFoundation
import UniformTypeIdentifiers

/// 朗读（系统语音）
@MainActor
final class ZYSpeaker: NSObject, AVSpeechSynthesizerDelegate {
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

/// 文件选择与保存面板
@MainActor
enum ZYFiles {
    static func pickFiles(multiple: Bool, types: [UTType]) -> [URL] {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = multiple
        p.canChooseDirectories = false
        p.allowedContentTypes = types
        return p.runModal() == .OK ? p.urls : []
    }

    static func save(suggestedName: String, type: UTType, data: Data) -> Bool {
        let p = NSSavePanel()
        p.nameFieldStringValue = suggestedName
        p.allowedContentTypes = [type]
        guard p.runModal() == .OK, let url = p.url else { return false }
        return (try? data.write(to: url)) != nil
    }
}

extension ZYStore {
    func exportBackup() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(makeBackup()) else { return }
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let name = String(format: "zhiyue-backup-%04d%02d%02d.json", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        if ZYFiles.save(suggestedName: name, type: .json, data: data) { toast("备份文件已生成") }
    }

    func importBackup() {
        guard let url = ZYFiles.pickFiles(multiple: false, types: [.json]).first, let data = try? Data(contentsOf: url) else { return }
        let (b, err) = decodeBackup(data)
        if let err { toast(err); return }
        if let b { modal = .restore(b) }
    }

    func pickAvatar() {
        guard let url = ZYFiles.pickFiles(multiple: false, types: [.image]).first, let img = NSImage(contentsOf: url) else { return }
        user.image = img
        touch()
        toast("头像已更新")
    }

    func pickLibraryFiles() {
        importFiles(ZYFiles.pickFiles(multiple: true, types: [.pdf, .image, .plainText, .data]))
    }
}
