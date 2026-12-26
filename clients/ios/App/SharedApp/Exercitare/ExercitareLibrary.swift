import SwiftUI
import UniformTypeIdentifiers

// MARK: - 资料库

struct ExercitareLibraryPage: View {
    @EnvironmentObject private var s: ExercitareStore
    @Environment(\.exercitareCompact) private var compact

    var body: some View {
        ExercitareFit {
            VStack(alignment: .leading, spacing: 12) {
                if compact {
                    ScrollView(.horizontal, showsIndicators: false) { tabs }
                } else {
                    tabs
                }
                switch s.libTab {
                case .book: ExercitareReaderView()
                case .note: ExercitareNotesView()
                case .file: ExercitareFilesView()
                case .find: ExercitareFindView()
                }
            }
        }
    }

    private var tabs: some View {
        HStack(spacing: 10) {
            ExercitareSegmented(items: [(ExercitareLibraryTab.book, "教材"), (.note, "笔记 \(s.notes.count)"), (.file, "资料 \(s.files.count)"), (.find, "检索")], selection: Binding(
                get: { s.libTab }, set: { s.libTab = $0; if $0 != .book { s.stopSpeaking() } }))
            Spacer()
            switch s.libTab {
            case .book:
                let rd = s.sections.filter(\.read).count
                Text(verbatim: "教材 · 已读 \(rd) / \(s.sections.count) 节").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                Button { s.pickTextbooks() } label: { Label("导入教材", systemImage: "square.and.arrow.up") }.buttonStyle(.exercitare(.primary, small: true))
                ExercitareIconButton(symbol: "sparkles", label: "AI 导师面板", size: 34, active: s.aiPanelReader, bordered: true) { s.aiPanelReader.toggle() }
            case .note:
                Button { s.newNote() } label: { Label("新建笔记", systemImage: "plus") }.buttonStyle(.exercitare(.primary, small: true))
            case .file:
                Button { s.pickLibraryFiles() } label: { Label("导入资料", systemImage: "square.and.arrow.up") }.buttonStyle(.exercitare(.primary, small: true))
            case .find:
                Text(verbatim: "演示用关键词匹配；正式版本用向量检索").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
            }
        }
    }
}

// MARK: 教材阅读

struct ExercitareReaderView: View {
    @EnvironmentObject private var s: ExercitareStore
    @Environment(\.exercitareContentWidth) private var width
    @Environment(\.exercitareCompact) private var compact
    @State private var selection: (text: String, rect: CGRect)?
    @State private var clearToken = 0
    @State private var showTOC = false
    @State private var showAI = false

    var body: some View {
        let sec = s.section(s.libSection)
        let i = s.sections.firstIndex { $0.id == sec.id } ?? 0
        let inline = width >= 980
        if compact {
            VStack(spacing: 10) {
                HStack {
                    Button { showTOC = true } label: { Label("教材目录", systemImage: "list.bullet") }.buttonStyle(.exercitare(.normal, small: true))
                    Spacer()
                    Button { showAI = true } label: { Label("AI 导师", systemImage: "sparkles") }.buttonStyle(.exercitare(.soft, small: true))
                }
                ScrollViewReader { proxy in
                    ExercitarePane(padding: 0) { article(sec, i).padding(.vertical, 24).padding(.horizontal, 18) }
                        .onChange(of: s.libFlash) { _ in
                            withAnimation { proxy.scrollTo("keysentence", anchor: .center) }
                        }
                }
            }
            .sheet(isPresented: $showTOC) { toc(sec).padding(12).presentationDetents([.medium, .large]) }
            .sheet(isPresented: $showAI) {
                ExercitareAIPanel(link: ExercitareLink(kind: .section, id: sec.id)).padding(12).presentationDetents([.medium, .large])
            }
            .onChange(of: s.libSection) { _ in showTOC = false }
            .onChange(of: s.aiPanelReader) { value in if value { showAI = true } }
        } else {
            HStack(alignment: .top, spacing: 16) {
                toc(sec).frame(width: s.aiPanelReader && inline ? 210 : (width < 760 ? 180 : 230))
                ScrollViewReader { proxy in
                    ExercitarePane(padding: 0) { article(sec, i).padding(.vertical, 30).padding(.horizontal, width < 760 ? 24 : 44) }
                        .onChange(of: s.libFlash) { _ in
                            withAnimation { proxy.scrollTo("keysentence", anchor: .center) }
                        }
                        .overlay(alignment: .trailing) {
                            if s.aiPanelReader, !inline {
                                ExercitareAIPanel(link: ExercitareLink(kind: .section, id: sec.id)).frame(width: 330)
                                    .shadow(color: Color(hex: 0x1B2A5A, opacity: 0.18), radius: 22, x: -8)
                            }
                        }
                }
                .frame(maxWidth: .infinity)
                if s.aiPanelReader, inline { ExercitareAIPanel(link: ExercitareLink(kind: .section, id: sec.id)).frame(width: 320) }
            }
        }
    }

    private func toc(_ sec: ExercitareSection) -> some View {
        let rd = s.sections.filter(\.read).count
        return ExercitarePane(padding: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: sec.isImported ? "导入教材" : "第三章　函数与图像").font(ExercitareTheme.font(13.5, .bold))
                ExercitareBar(value: Double(rd) / Double(s.sections.count), height: 6).padding(.vertical, 8)
                ForEach(s.sections) { x in
                    Button { s.openSection(x.id) } label: {
                        HStack(spacing: 10) {
                            Text(verbatim: x.no).font(ExercitareTheme.font(12).monospacedDigit()).foregroundStyle(x.id == sec.id ? ExercitareTheme.blueDark : ExercitareTheme.sub)
                            Text(verbatim: x.title).font(ExercitareTheme.font(13.5, x.id == sec.id ? .semibold : .regular)).multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                            if x.read { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(ExercitareTheme.green) }
                        }
                        .foregroundStyle(x.id == sec.id ? ExercitareTheme.blueDark : ExercitareTheme.ink)
                        .padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(x.id == sec.id ? ExercitareTheme.blueSoft : .clear)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func article(_ sec: ExercitareSection, _ i: Int) -> some View {
        let speaking = s.speaking == sec.id
        let importedImage = sec.fileID.flatMap { id in s.files.first { $0.id == id }?.imageData }.flatMap { ExercitareImage(data: $0) }
        let paras: [ExercitareReaderText.Paragraph] =
            [ExercitareReaderText.Paragraph(text: sec.lead, size: 16, color: Color(hex: 0x4A4E59), hit: s.libHit == -1, spacingAfter: 16)]
            + sec.paras.enumerated().map { ExercitareReaderText.Paragraph(text: $1, size: 16, hit: s.libHit == $0, spacingAfter: 12) }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(verbatim: sec.isImported ? "本地导入教材" : "第三章　函数与图像").font(ExercitareTheme.font(12, .semibold)).tracking(1).foregroundStyle(ExercitareTheme.blueDark)
                Spacer()
                ExercitareIconButton(symbol: speaking ? "stop.fill" : "speaker.wave.2", label: speaking ? "停止朗读" : "朗读本节", size: 34, active: speaking, bordered: true) { s.toggleSpeaking(sec.id) }
                ExercitareIconButton(symbol: "flag", label: "收藏本节", size: 34, active: s.marked.contains(sec.id), bordered: true) { s.toggleMark(sec.id) }
            }
            Text(verbatim: "\(sec.no)　\(sec.title)").font(.system(size: 28, weight: .semibold)).padding(.bottom, 4)
            if let importedImage {
                Image(exercitareImage: importedImage).resizable().scaledToFit().frame(maxWidth: .infinity)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(ExercitareTheme.field))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(ExercitareTheme.line))
                    .accessibilityLabel("导入教材图片：\(sec.title)")
            }
            if !sec.lead.isEmpty {
                ZStack(alignment: .topLeading) {
                    ExercitareReaderText(paragraphs: [paras[0]], onSelect: { selection = $0.map { ($0.0, $0.1) } }, clearToken: clearToken)
                }
            }
            if sec.figure { ExercitareParabolaFigure().padding(.vertical, 8) }
            if !sec.paras.isEmpty {
                ExercitareReaderText(paragraphs: Array(paras.dropFirst()), onSelect: { selection = $0.map { ($0.0, $0.1) } }, clearToken: clearToken)
                    .id("keysentence")
            }
            if importedImage != nil && sec.lead.isEmpty && sec.paras.isEmpty {
                Text(verbatim: "图片已导入，未识别到可检索的文字。").font(ExercitareTheme.font(13)).foregroundStyle(ExercitareTheme.sub)
            }
            if let sel = selection {
                HStack(spacing: 4) {
                    Text(verbatim: "已选中：\(sel.text.prefix(30))\(sel.text.count > 30 ? "…" : "")").font(ExercitareTheme.font(12)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                    Button { s.aiPanelReader = true; s.sendTutor("这句话我没看懂：「\(sel.text)」", to: s.contextSession(ExercitareLink(kind: .section, id: sec.id))); selection = nil; clearToken += 1 } label: {
                        Label("问导师", systemImage: "sparkles").font(ExercitareTheme.font(12.5, .semibold)).foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                    Button { s.excerpt(sel.text, from: sec.id); selection = nil; clearToken += 1 } label: {
                        Label("摘到笔记", systemImage: "doc.text").font(ExercitareTheme.font(12.5, .semibold)).foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(Capsule().fill(ExercitareTheme.navy))
                .padding(.top, 6)
                .transition(.opacity)
            }
            ExercitareFlow(spacing: 8, lineSpacing: 8) {
                if !s.aiPanelReader { Button { s.aiPanelReader = true } label: { Label("问导师这一节", systemImage: "sparkles") }.buttonStyle(.exercitare(.soft)) }
                Button { s.addNote(forSection: sec.id) } label: { Label("记笔记", systemImage: "doc.text") }.buttonStyle(.exercitare)
                Button { s.toggleRead(sec.id) } label: { Label(sec.read ? "标为未读" : "标为已读", systemImage: "checkmark") }.buttonStyle(.exercitare)
                Button { s.openSection(s.sections[i - 1].id) } label: { Label("上一节", systemImage: "chevron.left") }.buttonStyle(.exercitare).disabled(i == 0)
                Button { s.openSection(s.sections[i + 1].id) } label: { Label("下一节", systemImage: "chevron.right") }.buttonStyle(.exercitare).disabled(i >= s.sections.count - 1)
            }
            .padding(.top, 12)
            HStack { Text(verbatim: sec.isImported ? (importedImage != nil ? "本地图片教材 · OCR 文字可以提问或摘到笔记" : "本地导入 · 选中文字可以提问或摘到笔记") : "高中数学 · 必修第一册 · 示例内容 · 选中文字可以提问或摘到笔记"); Spacer(); if !sec.isImported { Text(verbatim: "第 \(sec.page) 页") } }
                .font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub).padding(.top, 12)
                .overlay(alignment: .top) { Rectangle().fill(ExercitareTheme.line).frame(height: 1) }
        }
    }
}

/// 教材配图：抛物线 y = (x−2)² − 1
struct ExercitareParabolaFigure: View {
    var body: some View {
        VStack(spacing: 6) {
            Canvas { ctx, size in
                let sx = size.width / 600, sy = size.height / 300
                func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * sx, y: y * sy) }
                for i in stride(from: 68.0, through: 600.0, by: 29.0) { var l = Path(); l.move(to: P(i, 7)); l.addLine(to: P(i, 300)); ctx.stroke(l, with: .color(Color(hex: 0xDDE5F3)), lineWidth: 0.85) }
                for j in stride(from: 7.0, through: 300.0, by: 29.0) { var l = Path(); l.move(to: P(68, j)); l.addLine(to: P(600, j)); ctx.stroke(l, with: .color(Color(hex: 0xDDE5F3)), lineWidth: 0.85) }
                var wash = Path(); wash.move(to: P(184, 7)); wash.addQuadCurve(to: P(416, 7), control: P(300, 471)); wash.closeSubpath()
                ctx.fill(wash, with: .linearGradient(Gradient(colors: [ExercitareTheme.cyan.opacity(0.04), ExercitareTheme.cyan.opacity(0.3)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                var axes = Path(); axes.move(to: P(43, 181)); axes.addLine(to: P(561, 181)); axes.move(to: P(184, 272)); axes.addLine(to: P(184, 12))
                ctx.stroke(axes, with: .color(Color(hex: 0x9AA3B5)), lineWidth: 1)
                var axis = Path(); axis.move(to: P(300, 11)); axis.addLine(to: P(300, 276))
                ctx.stroke(axis, with: .color(ExercitareTheme.pink), style: StrokeStyle(lineWidth: 1.6, dash: [5, 5]))
                var curve = Path(); curve.move(to: P(184, 7)); curve.addQuadCurve(to: P(416, 7), control: P(300, 471))
                ctx.stroke(curve, with: .color(ExercitareTheme.blue), lineWidth: 3.3)
                for x in [242.0, 358.0] { ctx.fill(Path(ellipseIn: CGRect(x: x * sx - 4, y: 181 * sy - 4, width: 8, height: 8)), with: .color(ExercitareTheme.blue)) }
                ctx.fill(Path(ellipseIn: CGRect(x: 300 * sx - 12, y: 239 * sy - 12, width: 24, height: 24)), with: .color(Color(hex: 0xF5B83D, opacity: 0.3)))
                ctx.fill(Path(ellipseIn: CGRect(x: 300 * sx - 6, y: 239 * sy - 6, width: 12, height: 12)), with: .color(Color(hex: 0xF0A81C)))
                ctx.draw(Text(verbatim: "x = 2").font(.system(size: 15, design: .serif).italic()).foregroundColor(Color(hex: 0xC22560)), at: P(330, 30))
                ctx.draw(Text(verbatim: "y = (x − 2)² − 1").font(.system(size: 15, design: .serif).italic()).foregroundColor(Color(hex: 0x1C5AD9)), at: P(500, 70))
                ctx.draw(Text(verbatim: "顶点 (2, −1)").font(.system(size: 13)).foregroundColor(Color(hex: 0x8A5A00)), at: P(440, 250))
            }
            .frame(height: 260)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(hex: 0xF9FAFC)))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(ExercitareTheme.line))
            .accessibilityLabel("抛物线 y 等于 x 减 2 的平方减 1，对称轴 x 等于 2，顶点坐标为 2、负 1")
            Text(verbatim: "图 3.2　抛物线上的对称点与最低点").font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
        }
    }
}

// MARK: 笔记

struct ExercitareNotesView: View {
    @EnvironmentObject private var s: ExercitareStore
    @Environment(\.exercitareCompact) private var compact
    @State private var showNoteList = false

    var body: some View {
        if compact {
            VStack(spacing: 10) {
                HStack {
                    Button { showNoteList = true } label: { Label("全部笔记", systemImage: "list.bullet") }.buttonStyle(.exercitare(.normal, small: true))
                    Spacer()
                }
                noteEditor
            }
            .sheet(isPresented: $showNoteList) {
                noteList.padding(12).presentationDetents([.medium, .large])
            }
            .onChange(of: s.libNote) { _ in showNoteList = false }
        } else {
            HStack(alignment: .top, spacing: 16) {
                noteList.frame(width: 250)
                noteEditor
            }
        }
    }

    private var noteList: some View {
        ExercitarePane(padding: 10) {
            VStack(spacing: 4) {
                if s.notes.isEmpty { Text(verbatim: "还没有笔记。").font(ExercitareTheme.font(13)).foregroundStyle(ExercitareTheme.sub).padding(14) }
                ForEach(s.notes) { n in
                    Button { s.libNote = n.id } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: n.title.isEmpty ? "未命名笔记" : n.title).font(ExercitareTheme.font(14, .semibold)).lineLimit(1)
                            Text(verbatim: ExercitareText.plain(n.body.components(separatedBy: "\n").first ?? "").isEmpty ? "空白" : ExercitareText.plain(n.body.components(separatedBy: "\n").first ?? "")).font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub).lineLimit(1)
                            Text(verbatim: n.at).font(ExercitareTheme.font(11)).foregroundStyle(ExercitareTheme.faint)
                        }
                        .padding(.horizontal, 13).padding(.vertical, 11).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(n.id == s.libNote ? ExercitareTheme.blueSoft : .clear)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var noteEditor: some View {
        ExercitarePane {
            if let id = s.libNote, let n = s.note(id) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        TextField("笔记标题", text: Binding(get: { n.title }, set: { s.updateNote(id, title: $0) })).textFieldStyle(.plain).font(ExercitareTheme.font(22, .semibold)).accessibilityLabel("笔记标题")
                        ExercitareIconButton(symbol: "trash", label: "移到回收站", size: 34, bordered: true) {
                            s.confirm("删除这条笔记？", "它会移到回收站，之后可以在「设置 → 数据与同步」里恢复。", label: "移到回收站") { s.deleteNote(id) }
                        }
                    }
                    if let l = n.link, let info = s.sourceInfo(l) {
                        Button { s.open(l) } label: {
                            Label("关联：\(info.name)", systemImage: info.symbol).font(ExercitareTheme.font(12, .semibold)).foregroundStyle(ExercitareTheme.blueDark)
                                .padding(.horizontal, 11).frame(height: 26).background(Capsule().fill(Color(hex: 0xF1F6FE))).overlay(Capsule().stroke(Color(hex: 0xD3E4FD)))
                        }
                        .buttonStyle(.plain)
                    }
                    TextEditor(text: Binding(get: { n.body }, set: { s.updateNote(id, body: $0) })).exercitareEditor(minHeight: 150).frame(height: 170)
                        .overlay(alignment: .topLeading) { if n.body.isEmpty { Text(verbatim: "写下你的理解。公式写在 $ $ 之间。").font(ExercitareTheme.font(14)).foregroundStyle(ExercitareTheme.faint).padding(15).allowsHitTesting(false) } }
                        .accessibilityLabel("笔记内容")
                    Text(verbatim: "预览").font(ExercitareTheme.font(12.5, .semibold)).foregroundStyle(ExercitareTheme.sub)
                    VStack(alignment: .leading, spacing: 6) {
                        if n.body.isEmpty { Text(verbatim: "这里显示排版后的笔记").foregroundStyle(ExercitareTheme.faint) }
                        ForEach(Array(n.body.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in ExercitareMathText(line, size: 15) }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color(hex: 0xD5D9E2), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                }
            } else {
                ExercitareEmpty(symbol: "doc.text", text: "新建一条笔记，记下自己的理解").frame(minHeight: 300)
            }
        }
    }
}

// MARK: 资料

struct ExercitareFilesView: View {
    @EnvironmentObject private var s: ExercitareStore

    var body: some View {
        ExercitarePane {
            VStack(alignment: .leading, spacing: 8) {
                if s.files.isEmpty { Text(verbatim: "还没有导入资料。").foregroundStyle(ExercitareTheme.sub) }
                ForEach(s.files) { f in
                    let n = f.paragraphs.isEmpty ? ExercitareSeed.chunks[f.id]?.count ?? 0 : f.paragraphs.count
                    HStack(spacing: 14) {
                        Image(systemName: f.isImage ? "photo" : "doc").foregroundStyle(ExercitareTheme.blueDark).frame(width: 40, height: 40).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ExercitareTheme.blueSoft))
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: f.name).font(ExercitareTheme.font(14, .semibold)).lineLimit(1)
                            Text(verbatim: "\(f.size) · " + (n > 0 ? "\(n) 个段落可检索" : (f.failure ?? (f.isImage ? "图片已导入，未识别到文字" : "没有提取内容")))).font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
                        }
                        Spacer()
                        if f.failure != nil { Label("导入失败", systemImage: "exclamationmark.triangle").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.pinkInk) }
                        else if f.progress < 100 { ProgressView().controlSize(.small); Text(verbatim: "正在提取文字").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub) }
                        else { Label("已建立索引", systemImage: "checkmark").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.greenInk) }
                        Button { s.removeFile(f.id) } label: { Image(systemName: "trash") }.buttonStyle(ExercitareIconButtonStyle(size: 34, bordered: true)).accessibilityLabel("移除「\(f.name)」")
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12).background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(ExercitareTheme.field))
                }
                Text(verbatim: "支持 PDF、Markdown、纯文本和 JPG、PNG、HEIC、WebP、GIF、BMP、TIFF 图片。文字在本机分段并建立关键词索引，图片使用系统 OCR；内容保存在本机，供检索和 AI 导师引用。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub).padding(.top, 6)
            }
        }
    }
}

// MARK: 检索

struct ExercitareFindView: View {
    @EnvironmentObject private var s: ExercitareStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                TextField("在教材、笔记、错题和导入的资料里检索", text: $s.libQuery).textFieldStyle(.plain).accessibilityLabel("检索知识库")
            }
            .font(ExercitareTheme.font(13.5)).foregroundStyle(ExercitareTheme.sub).padding(.horizontal, 16).frame(maxWidth: 460).frame(height: 40).background(Capsule().fill(.white))
            let q = s.libQuery
            let results = s.kbSearch(q)
            ExercitarePane {
                VStack(alignment: .leading, spacing: 4) {
                    if q.trimmingCharacters(in: .whitespaces).isEmpty {
                        ExercitareEmpty(symbol: "magnifyingglass", text: "输入关键词，在 \(s.kbChunks().count) 个段落里检索。\n试试「对称轴」「象限」「离心率」。").frame(minHeight: 260)
                    } else if results.isEmpty {
                        Text(verbatim: "没有找到包含「\(q)」的段落。换一个更短的词试试。").foregroundStyle(ExercitareTheme.sub).padding(14)
                    } else {
                        ForEach(results) { c in
                            Button { openChunk(c) } label: {
                                HStack(alignment: .top, spacing: 12) {
                                    Image(systemName: c.symbol).font(.system(size: 13)).foregroundStyle(ExercitareTheme.blueDark).frame(width: 30, height: 30).background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ExercitareTheme.blueSoft))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: c.name).font(ExercitareTheme.font(11.5, .semibold)).foregroundStyle(ExercitareTheme.sub)
                                        Text(highlight(c.text, q)).font(ExercitareTheme.font(14)).multilineTextAlignment(.leading)
                                    }
                                    Spacer(minLength: 0)
                                    if c.kind != .file { Image(systemName: "arrow.up.right").foregroundStyle(ExercitareTheme.faint).padding(.top, 8) }
                                }
                                .padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).disabled(c.kind == .file)
                        }
                        Text(verbatim: "按关键词出现的次数排序，最多显示 8 条。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub).padding(14)
                    }
                }
            }
        }
    }

    private func openChunk(_ c: ExercitareChunk) {
        switch c.kind {
        case .section: s.openSection(c.refID, hit: c.paragraph)
        case .mistake: s.openMistake(c.refID)
        case .note: s.openNote(c.refID)
        case .file: break
        }
    }

    private func highlight(_ text: String, _ q: String) -> AttributedString {
        var a = AttributedString(text)
        for t in s.kbTerms(q) {
            var from = a.startIndex
            while from < a.endIndex, let r = a[from...].range(of: t, options: .caseInsensitive) {
                a[r].backgroundColor = ExercitareTheme.yellow
                from = r.upperBound
            }
        }
        return a
    }
}
