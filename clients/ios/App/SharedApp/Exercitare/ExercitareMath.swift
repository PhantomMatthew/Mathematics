import SwiftUI
import SwiftMath
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 公式与文字混排。
/// 数据里的公式写在 `$ $` 之间，内容是 LaTeX；`[[ ]]` 标出教材里的关键句。
/// 公式用 SwiftMath 渲染成图片后嵌入文字行，基线与正文对齐。
enum ExercitareText {
    /// 去掉标记，得到可读的纯文字（用于搜索、提示、朗读）
    static func plain(_ s: String) -> String {
        var out = ""
        for (i, seg) in ExercitareLatex.normalize(s).replacingOccurrences(of: "[[", with: "").replacingOccurrences(of: "]]", with: "")
            .components(separatedBy: "$").enumerated() {
            out += i % 2 == 1 ? latexToPlain(seg) : seg
        }
        return out
    }

    static func latexToPlain(_ l: String) -> String {
        var s = l
        while let r = s.range(of: #"\\d?frac\{([^{}]*)\}\{([^{}]*)\}"#, options: .regularExpression) {
            let body = String(s[r])
            let parts = body.replacingOccurrences(of: #"\\d?frac"#, with: "", options: .regularExpression)
                .dropFirst().dropLast().components(separatedBy: "}{")
            s.replaceSubrange(r, with: "(\(parts.first ?? ""))/(\(parts.last ?? ""))")
        }
        let map: [(String, String)] = [
            (#"\sqrt"#, "√"), (#"\cdot"#, "·"), (#"\times"#, "×"), (#"\cap"#, "∩"), (#"\infty"#, "∞"),
            (#"\geq"#, "≥"), (#"\leq"#, "≤"), (#"\pm"#, "±"), (#"\circ"#, "°"), (#"\alpha"#, "α"),
            (#"\sin"#, "sin"), (#"\cos"#, "cos"), (#"\tan"#, "tan"), (#"\log"#, "log"), (#"\prime"#, "′"),
            (#"\{"#, "{"), (#"\}"#, "}"), (#"\left"#, ""), (#"\right"#, ""), ("{", ""), ("}", ""), ("^", "")
        ]
        for (a, b) in map { s = s.replacingOccurrences(of: a, with: b) }
        return s
    }

    /// 取出 `[[ ]]` 里的第一句关键句（不含标记）
    static func keySentence(in paragraphs: [String]) -> String {
        for p in paragraphs {
            if let r = p.range(of: #"\[\[(.+?)\]\]"#, options: .regularExpression) {
                return String(p[r]).replacingOccurrences(of: "[[", with: "").replacingOccurrences(of: "]]", with: "")
            }
        }
        return ""
    }
}

@MainActor
enum ExercitareMathRenderer {
    struct Piece {
        let image: ExercitareImage
        let descent: CGFloat
        let size: CGSize
    }

    private static var cache: [String: Piece] = [:]

    static func piece(_ latex: String, size: CGFloat, color: Color, display: Bool = false) -> Piece? {
        let ns = ExercitareNativeColor(color)
        let key = "\(latex)|\(size)|\(exercitareColorKey(color))|\(display)"
        if let hit = cache[key] { return hit }

        let mode: MTMathUILabelMode = display ? .display : .text
        let label = MTMathUILabel()
        label.latex = latex
        label.fontSize = size
        label.labelMode = mode
        label.textAlignment = .left
        #if os(macOS)
        let fit = label.fittingSize
        #else
        let fit = label.intrinsicContentSize
        #endif
        guard label.error == nil, fit.width > 0, fit.height > 0 else { return nil }
        label.frame = CGRect(origin: .zero, size: fit)
        #if os(macOS)
        label.layout()
        #else
        label.layoutIfNeeded()
        #endif
        let descent = label.displayList?.descent ?? 0

        let renderer = MTMathImage(latex: latex, fontSize: size, textColor: ns, labelMode: mode, textAlignment: .left)
        let (error, image) = renderer.asImage()
        guard error == nil, let image else { return nil }
        let piece = Piece(image: image, descent: descent, size: image.size)
        cache[key] = piece
        return piece
    }
}

// MARK: - SwiftUI 行内混排

/// 文字与公式拼成一个 Text，自动换行，公式基线与文字对齐。
@MainActor
func exercitareRichText(_ source: String, size: CGFloat = 15, weight: Font.Weight = .regular, color: Color = ExercitareTheme.ink) -> Text {
    let cleaned = ExercitareLatex.normalize(source).replacingOccurrences(of: "[[", with: "").replacingOccurrences(of: "]]", with: "")
    var parts: [Text] = []
    for (i, seg) in cleaned.components(separatedBy: "$").enumerated() where !seg.isEmpty {
        if i % 2 == 1, let p = ExercitareMathRenderer.piece(seg, size: size, color: color) {
            parts.append(Text(Image(exercitareImage: p.image)).baselineOffset(-p.descent))
        } else {
            parts.append(Text(verbatim: i % 2 == 1 ? ExercitareText.latexToPlain(seg) : seg)
                .font(.system(size: size, weight: weight)).foregroundColor(color))
        }
    }
    return joined(parts)
}

@MainActor
private func joined(_ parts: [Text]) -> Text {
    parts.reduce(Text(verbatim: "")) { $0 + $1 }
}

struct ExercitareMathText: View {
    let text: String
    var size: CGFloat = 15
    var weight: Font.Weight = .regular
    var color: Color = ExercitareTheme.ink
    var lineSpacing: CGFloat = 5

    init(_ text: String, size: CGFloat = 15, weight: Font.Weight = .regular, color: Color = ExercitareTheme.ink, lineSpacing: CGFloat = 5) {
        self.text = text
        self.size = size
        self.weight = weight
        self.color = color
        self.lineSpacing = lineSpacing
    }

    var body: some View {
        exercitareRichText(text, size: size, weight: weight, color: color)
            .lineSpacing(lineSpacing)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(ExercitareText.plain(text))
    }
}

/// 单独成行的大公式
struct ExercitareMathBlock: View {
    let latex: String
    var size: CGFloat = 20
    var color: Color = ExercitareTheme.blueDark

    var body: some View {
        if let p = ExercitareMathRenderer.piece(latex, size: size, color: color, display: true) {
            Image(exercitareImage: p.image).accessibilityLabel(ExercitareText.latexToPlain(latex))
        } else {
            Text(verbatim: latex).font(.system(size: size, design: .serif)).foregroundStyle(color)
        }
    }
}

// MARK: - 可选中的教材正文（NSTextView）

final class ExercitareMathAttachment: NSTextAttachment {
    var latex = ""
}

@MainActor
func exercitareAttributed(_ source: String, size: CGFloat, color: Color, highlight: ExercitareNativeColor?, lineSpacing: CGFloat = 8) -> NSAttributedString {
    let out = NSMutableAttributedString()
    let ns = ExercitareNativeColor(color)
    let style = NSMutableParagraphStyle()
    style.lineSpacing = lineSpacing
    let font = ExercitareNativeFont.systemFont(ofSize: size)
    var inHighlight = false
    for chunk in ExercitareLatex.normalize(source).replacingOccurrences(of: "]]", with: "[[").components(separatedBy: "[[") {
        // 每遇到一次 [[ 或 ]] 就翻转高亮状态（`]]` 已统一替换成 `[[`）
        defer { inHighlight.toggle() }
        let hl = inHighlight
        for (i, seg) in chunk.components(separatedBy: "$").enumerated() where !seg.isEmpty {
            let piece: NSAttributedString
            if i % 2 == 1, let p = ExercitareMathRenderer.piece(seg, size: size, color: color) {
                let att = ExercitareMathAttachment()
                att.latex = seg
                att.image = p.image
                att.bounds = CGRect(x: 0, y: -p.descent, width: p.size.width, height: p.size.height)
                piece = NSAttributedString(attachment: att)
            } else {
                piece = NSAttributedString(string: i % 2 == 1 ? ExercitareText.latexToPlain(seg) : seg)
            }
            let m = NSMutableAttributedString(attributedString: piece)
            let range = NSRange(location: 0, length: m.length)
            m.addAttributes([.font: font, .foregroundColor: ns, .paragraphStyle: style], range: range)
            if hl, let highlight { m.addAttribute(.backgroundColor, value: highlight, range: range) }
            out.append(m)
        }
    }
    return out
}

#if os(macOS)
final class ExercitareSelectableTextView: NSTextView {
    override var acceptsFirstResponder: Bool { true }
}

struct ExercitareReaderText: NSViewRepresentable {
    struct Paragraph: Equatable {
        var text: String
        var size: CGFloat = 16
        var color: Color = ExercitareTheme.ink
        var hit = false
        var spacingAfter: CGFloat = 10
    }

    let paragraphs: [Paragraph]
    /// 选中文字后回调：选中的纯文字与它在视图内的矩形；取消选中时为 nil
    var onSelect: ((String, CGRect)?) -> Void
    /// 每改变一次就清除当前选区
    var clearToken = 0

    func makeNSView(context: Context) -> ExercitareSelectableTextView {
        let view = ExercitareSelectableTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.delegate = context.coordinator
        view.selectedTextAttributes = [.backgroundColor: ExercitareNativeColor(ExercitareTheme.blue).withAlphaComponent(0.25)]
        return view
    }

    func updateNSView(_ view: ExercitareSelectableTextView, context: Context) {
        context.coordinator.parent = self
        let key = paragraphs.map { "\($0.text)|\($0.hit)|\($0.size)" }.joined(separator: "\n")
        if context.coordinator.key != key {
            context.coordinator.key = key
            let all = NSMutableAttributedString()
            for (i, p) in paragraphs.enumerated() {
                let a = NSMutableAttributedString(attributedString: exercitareAttributed(
                    p.text, size: p.size, color: p.color, highlight: ExercitareNativeColor(ExercitareTheme.yellow), lineSpacing: p.size * 0.55))
                let style = NSMutableParagraphStyle()
                style.lineSpacing = p.size * 0.55
                style.paragraphSpacing = i == paragraphs.count - 1 ? 0 : p.spacingAfter
                a.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: a.length))
                if p.hit {
                    a.addAttribute(.backgroundColor, value: ExercitareNativeColor(ExercitareTheme.yellowSoft), range: NSRange(location: 0, length: a.length))
                }
                all.append(a)
                if i < paragraphs.count - 1 { all.append(NSAttributedString(string: "\n")) }
            }
            view.textStorage?.setAttributedString(all)
        }
        if context.coordinator.clearToken != clearToken {
            context.coordinator.clearToken = clearToken
            view.setSelectedRange(NSRange(location: 0, length: 0))
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ExercitareSelectableTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 640
        guard let container = nsView.textContainer, let layout = nsView.layoutManager else { return nil }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: ceil(layout.usedRect(for: container).height) + 2)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ExercitareReaderText
        var key = ""
        var clearToken = 0

        init(_ parent: ExercitareReaderText) { self.parent = parent }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView, let layout = view.layoutManager, let container = view.textContainer else { return }
            let range = view.selectedRange()
            guard range.length > 0 else { parent.onSelect(nil); return }
            var text = ""
            view.attributedString().enumerateAttributes(in: range) { attrs, r, _ in
                if let att = attrs[.attachment] as? ExercitareMathAttachment {
                    text += ExercitareText.latexToPlain(att.latex)
                } else {
                    text += (view.string as NSString).substring(with: r)
                }
            }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            parent.onSelect((text.trimmingCharacters(in: .whitespacesAndNewlines), rect))
        }
    }
}
#else
struct ExercitareReaderText: UIViewRepresentable {
    struct Paragraph: Equatable {
        var text: String
        var size: CGFloat = 16
        var color: Color = ExercitareTheme.ink
        var hit = false
        var spacingAfter: CGFloat = 10
    }

    let paragraphs: [Paragraph]
    var onSelect: ((String, CGRect)?) -> Void
    var clearToken = 0

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        let key = paragraphs.map { "\($0.text)|\($0.hit)|\($0.size)" }.joined(separator: "\n")
        if context.coordinator.key != key {
            context.coordinator.key = key
            let all = NSMutableAttributedString()
            for (i, p) in paragraphs.enumerated() {
                let a = NSMutableAttributedString(attributedString: exercitareAttributed(
                    p.text, size: p.size, color: p.color, highlight: ExercitareNativeColor(ExercitareTheme.yellow), lineSpacing: p.size * 0.55))
                let style = NSMutableParagraphStyle()
                style.lineSpacing = p.size * 0.55
                style.paragraphSpacing = i == paragraphs.count - 1 ? 0 : p.spacingAfter
                a.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: a.length))
                if p.hit {
                    a.addAttribute(.backgroundColor, value: ExercitareNativeColor(ExercitareTheme.yellowSoft), range: NSRange(location: 0, length: a.length))
                }
                all.append(a)
                if i < paragraphs.count - 1 { all.append(NSAttributedString(string: "\n")) }
            }
            view.textStorage.setAttributedString(all)
        }
        if context.coordinator.clearToken != clearToken {
            context.coordinator.clearToken = clearToken
            view.selectedRange = NSRange(location: 0, length: 0)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 640
        let fit = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(fit.height) + 2)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ExercitareReaderText
        var key = ""
        var clearToken = 0

        init(_ parent: ExercitareReaderText) { self.parent = parent }

        func textViewDidChangeSelection(_ view: UITextView) {
            let range = view.selectedRange
            guard range.length > 0 else { parent.onSelect(nil); return }
            var text = ""
            view.attributedText.enumerateAttributes(in: range) { attrs, r, _ in
                if let att = attrs[.attachment] as? ExercitareMathAttachment {
                    text += ExercitareText.latexToPlain(att.latex)
                } else {
                    text += (view.text as NSString).substring(with: r)
                }
            }
            let glyphs = view.layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let rect = view.layoutManager.boundingRect(forGlyphRange: glyphs, in: view.textContainer)
            parent.onSelect((text.trimmingCharacters(in: .whitespacesAndNewlines), rect))
        }
    }
}
#endif
