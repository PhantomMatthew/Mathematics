import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 所有弹窗的外壳：标题 + 关闭按钮 + 内容
struct ExercitareSheet<Content: View>: View {
    @EnvironmentObject private var s: ExercitareStore
    let title: String
    var width: CGFloat = 540
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(verbatim: title).font(ExercitareTheme.font(20, .semibold))
                Spacer()
                Button { s.closeModal() } label: { Image(systemName: "xmark") }.buttonStyle(ExercitareIconButtonStyle(size: 34, bordered: true)).accessibilityLabel("关闭").keyboardShortcut(.cancelAction)
            }
            content()
        }
        .padding(26)
        .frame(maxWidth: width)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white)
        .preferredColorScheme(.light)
    }
}

struct ExercitareModalHost: View {
    @EnvironmentObject private var s: ExercitareStore
    let modal: ExercitareModal

    var body: some View {
        switch modal {
        case .palette: ExercitarePalette()
        case .export: ExercitareExportSheet()
        case .tags: ExercitareTagsSheet()
        case .books: ExercitareBooksSheet()
        case .trash: ExercitareTrashSheet()
        case .sources: ExercitareSourcesSheet()
        case .addTask: ExercitareAddTaskSheet()
        case .aiPlan: ExercitareAIPlanSheet()
        case .newPaper: ExercitareNewPaperSheet()
        case .retestPaper: ExercitareRetestPaperSheet()
        case .assign: ExercitareAssignSheet()
        case .editMistake(let id): ExercitareEditSheet(id: id)
        case .redo(let id): ExercitareRedoSheet(id: id)
        case .preview(let q, let sid): ExercitarePreviewSheet(question: q, sessionID: sid)
        case .assessmentPreview: ExercitareAssessmentPreviewSheet()
        case .confirm(let c): ExercitareConfirmSheet(c: c)
        case .adjust(let id): ExercitareAdjustSheet(id: id)
        case .restore(let b): ExercitareRestoreSheet(backup: b)
        }
    }
}

struct ExercitareConfirmSheet: View {
    @EnvironmentObject private var s: ExercitareStore
    let c: ExercitareConfirm

    var body: some View {
        ExercitareSheet(title: c.title, width: 440) {
            Text(verbatim: c.message).font(ExercitareTheme.font(14)).foregroundStyle(ExercitareTheme.sub)
            HStack { Spacer(); Button("取消") { s.closeModal() }.buttonStyle(.exercitare); Button(c.label) { s.closeModal(); c.action() }.buttonStyle(.exercitare(c.danger ? .danger : .primary)).keyboardShortcut(.defaultAction) }
        }
    }
}

// MARK: 搜索

struct ExercitarePalette: View {
    @EnvironmentObject private var s: ExercitareStore
    @State private var q = ""
    @FocusState private var focused: Bool

    private struct Item: Identifiable { let id = UUID(); let group: String; let symbol: String; let title: String; let action: () -> Void }

    private var items: [Item] {
        var all: [Item] = ExercitarePage.allCases.filter { $0 != .models || true }.map { p in Item(group: "页面", symbol: p.symbol, title: p.title) { s.go(p) } }
        let needle = q.trimmingCharacters(in: .whitespaces).lowercased()
        if needle.isEmpty { return Array(all.filter { $0.group == "页面" }.prefix(9)) }
        all += s.mistakes.map { m in Item(group: "错题", symbol: "book.closed", title: ExercitareText.plain(m.stem)) { s.openMistake(m.id) } }
        all += s.kps.map { k in Item(group: "知识点", symbol: "point.3.connected.trianglepath.dotted", title: k.name) { s.openKP(k.id) } }
        all += s.notes.map { n in Item(group: "笔记", symbol: "doc.text", title: n.title.isEmpty ? "未命名笔记" : n.title) { s.openNote(n.id) } }
        all += s.sections.map { x in Item(group: "教材", symbol: "books.vertical", title: "\(x.no) \(x.title)") { s.openSection(x.id) } }
        return Array(all.filter { $0.title.lowercased().contains(needle) }.prefix(9))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(ExercitareTheme.sub)
                TextField("搜索页面、错题、知识点、笔记、教材", text: $q).textFieldStyle(.plain).font(ExercitareTheme.font(15)).focused($focused)
                    .onSubmit { if let f = items.first { choose(f) } }.accessibilityLabel("全局搜索")
            }
            .padding(.horizontal, 16).frame(height: 50).background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(hex: 0xF3F5F9)))
            VStack(spacing: 2) {
                if items.isEmpty { Text(verbatim: "没有找到「\(q)」。试试知识点名称，或题干里的词。").font(ExercitareTheme.font(13)).foregroundStyle(ExercitareTheme.sub).padding(14).frame(maxWidth: .infinity, alignment: .leading) }
                ForEach(Array(items.enumerated()), id: \.element.id) { i, it in
                    Button { choose(it) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: it.symbol).frame(width: 20)
                            Text(verbatim: it.title).font(ExercitareTheme.font(14)).foregroundStyle(ExercitareTheme.ink).lineLimit(1)
                            Spacer()
                            Text(verbatim: it.group).font(ExercitareTheme.font(11.5)).foregroundStyle(ExercitareTheme.faint)
                        }
                        .foregroundStyle(i == 0 ? ExercitareTheme.blueDark : ExercitareTheme.sub)
                        .padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(i == 0 ? ExercitareTheme.blueSoft : .clear)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(minHeight: 60, alignment: .top)
            Text(verbatim: "回车打开第一项 · Esc 关闭").font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
        }
        .padding(24).frame(maxWidth: 560).background(Color.white).preferredColorScheme(.light)
        .onAppear { focused = true }
        .background(Button("") { s.closeModal() }.keyboardShortcut(.cancelAction).opacity(0))
    }

    private func choose(_ it: Item) { s.closeModal(); it.action() }
}

// MARK: 错题编辑与重做

struct ExercitareEditSheet: View {
    @EnvironmentObject private var s: ExercitareStore
    let id: String
    @State private var stem = ""
    @State private var mine = ""
    @State private var answer = ""
    @State private var solution = ""
    @State private var kp = "kp3"
    @State private var difficulty = 1
    @State private var error = ""

    var body: some View {
        ExercitareSheet(title: "编辑错题", width: 580) {
            ExercitareLabeled(title: "题干（公式写在 $ $ 之间）") { TextEditor(text: $stem).exercitareEditor(minHeight: 70).frame(height: 86) }
            HStack(spacing: 12) {
                ExercitareLabeled(title: "我的答案") { TextField("", text: $mine).exercitareField() }
                ExercitareLabeled(title: "正确答案") { TextField("", text: $answer).exercitareField() }
            }
            ExercitareLabeled(title: "解析") { TextEditor(text: $solution).exercitareEditor(minHeight: 60).frame(height: 76) }
            HStack(spacing: 12) {
                ExercitareLabeled(title: "知识点") { ExercitareSelect(options: s.kps.map { ($0.id, $0.name) }, selection: $kp) }
                ExercitareLabeled(title: "难度") { ExercitareSelect(options: [1, 2, 3].map { ($0, String(repeating: "★", count: $0)) }, selection: $difficulty) }
            }
            if !error.isEmpty { Text(verbatim: error).font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.pinkInk) }
            HStack { Spacer(); Button("取消") { s.closeModal() }.buttonStyle(.exercitare); Button("保存") {
                guard !stem.trimmingCharacters(in: .whitespaces).isEmpty, !answer.trimmingCharacters(in: .whitespaces).isEmpty else { error = "题干和正确答案不能为空。"; return }
                s.saveEdit(id, stem: stem.trimmingCharacters(in: .whitespaces), mine: mine.trimmingCharacters(in: .whitespaces), answer: answer.trimmingCharacters(in: .whitespaces), solution: solution.trimmingCharacters(in: .whitespaces), kp: kp, difficulty: difficulty)
                s.closeModal()
            }.buttonStyle(.exercitare(.primary)) }
        }
        .onAppear { if let m = s.mistake(id) { stem = m.stem; mine = m.mine; answer = m.answer; solution = m.solution; kp = m.kp; difficulty = m.difficulty } }
    }
}

struct ExercitareRedoSheet: View {
    @EnvironmentObject private var s: ExercitareStore
    let id: String
    @State private var text = ""
    @State private var fix = ""
    @State private var checked = false

    var body: some View {
        ExercitareSheet(title: "重做一遍", width: 560) {
            if let m = s.mistake(id) {
                ExercitareMathText(m.stem, size: 16, lineSpacing: 6)
                ExercitareLabeled(title: "写下你的解答") { TextEditor(text: $text).exercitareEditor(minHeight: 80).frame(height: 96).disabled(checked) }
                if checked {
                    ExercitareNoticeBox(title: "正确答案", tone: .green) { VStack(alignment: .leading, spacing: 4) { ExercitareMathText(m.answer, size: 16, weight: .bold); if !m.solution.isEmpty { ExercitareMathText(m.solution, color: Color(hex: 0x3C4A41)) } } }
                    ExercitareLabeled(title: "订正说明（可选）") { TextField("这次错在哪里，或者这次为什么做对了", text: $fix).exercitareField() }
                    Text(verbatim: "对照答案，这次做对了吗？").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                    HStack { Spacer(); Button("还是做错了") { finish(false) }.buttonStyle(.exercitare); Button("这次做对了") { finish(true) }.buttonStyle(.exercitare(.primary)) }
                } else {
                    HStack { Spacer(); Button("取消") { s.closeModal() }.buttonStyle(.exercitare); Button("核对答案") { checked = true }.buttonStyle(.exercitare(.primary)) }
                }
            }
        }
    }

    private func finish(_ ok: Bool) { s.closeModal(); s.recordRedo(id, correct: ok, fix: fix.trimmingCharacters(in: .whitespaces)) }
}

// MARK: 标签、笔记本、回收站

struct ExercitareTagsSheet: View {
    @EnvironmentObject private var s: ExercitareStore
    @State private var new = ""

    var body: some View {
        ExercitareSheet(title: "标签管理") {
            VStack(spacing: 8) {
                if s.tags.isEmpty { Text(verbatim: "还没有标签。").foregroundStyle(ExercitareTheme.sub) }
                ForEach(s.tags) { t in
                    HStack(spacing: 10) {
                        TextField("", text: Binding(get: { t.name }, set: { s.renameTag(t.id, $0) })).exercitareField().accessibilityLabel("标签名称")
                        Text(verbatim: "\(s.mistakes.filter { $0.tags.contains(t.id) }.count) 题").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub).fixedSize()
                        Button { s.deleteTag(t.id) } label: { Image(systemName: "trash") }.buttonStyle(ExercitareIconButtonStyle(size: 34, bordered: true)).accessibilityLabel("删除标签「\(t.name)」")
                    }
                }
            }
            HStack(spacing: 10) {
                TextField("新标签名称", text: $new).exercitareField().onSubmit(add).accessibilityLabel("新标签名称")
                Button("添加", action: add).buttonStyle(.exercitare(.primary))
            }
        }
    }

    private func add() { s.addTag(new); new = "" }
}

struct ExercitareBooksSheet: View {
    @EnvironmentObject private var s: ExercitareStore
    @State private var name = ""
    @State private var smart = false
    @State private var status: ExercitareStatus?
    @State private var kp: String?

    var body: some View {
        ExercitareSheet(title: "笔记本") {
            VStack(spacing: 8) {
                if s.books.isEmpty { Text(verbatim: "还没有笔记本。").foregroundStyle(ExercitareTheme.sub) }
                ForEach(s.books) { b in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: b.name).font(ExercitareTheme.font(14, .semibold))
                            Text(verbatim: (b.smart ? "智能 · " + [b.ruleStatus?.label, b.ruleKP.map { s.kp($0).name }].compactMap { $0 }.joined(separator: " + ") : "手动") + " · \(s.mistakes.filter { s.inBook($0, b) }.count) 题").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                        }
                        Spacer()
                        Button { s.deleteBook(b.id) } label: { Image(systemName: "trash") }.buttonStyle(ExercitareIconButtonStyle(size: 34, bordered: true)).accessibilityLabel("删除笔记本「\(b.name)」")
                    }
                    .padding(12).background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(ExercitareTheme.field))
                }
            }
            Text(verbatim: "新建").font(ExercitareTheme.font(12.5, .semibold)).foregroundStyle(ExercitareTheme.sub)
            ExercitareSegmented(items: [(false, "手动挑选"), (true, "按规则自动收录")], selection: $smart)
            TextField("笔记本名称", text: $name).exercitareField().accessibilityLabel("笔记本名称")
            if smart {
                HStack(spacing: 12) {
                    ExercitareLabeled(title: "掌握状态") { ExercitareSelect(options: [(nil, "不限")] + ExercitareStatus.allCases.map { ($0 as ExercitareStatus?, $0.label) }, selection: $status) }
                    ExercitareLabeled(title: "知识点") { ExercitareSelect(options: [(nil, "不限")] + s.kps.map { ($0.id as String?, $0.name) }, selection: $kp) }
                }
            } else {
                Text(verbatim: "创建后，在错题详情里把题目加进这个笔记本。同一道题可以放进多个笔记本。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
            }
            HStack { Spacer(); Button("创建笔记本") { s.addBook(name: name, smart: smart, status: status, kp: kp); name = "" }.buttonStyle(.exercitare(.primary)) }
        }
    }
}

struct ExercitareTrashSheet: View {
    @EnvironmentObject private var s: ExercitareStore

    var body: some View {
        ExercitareSheet(title: "回收站") {
            Text(verbatim: "删除的错题和笔记都在这里，可以随时恢复。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
            VStack(spacing: 8) {
                if s.trash.isEmpty { Text(verbatim: "回收站是空的。").foregroundStyle(ExercitareTheme.sub) }
                ForEach(s.trash) { t in
                    HStack(spacing: 12) {
                        Image(systemName: t.mistake != nil ? "book.closed" : "doc.text").foregroundStyle(ExercitareTheme.blueDark).frame(width: 40, height: 40).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ExercitareTheme.blueSoft))
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: t.mistake.map { ExercitareText.plain($0.stem) } ?? (t.note?.title.isEmpty == false ? t.note!.title : "未命名笔记")).font(ExercitareTheme.font(14, .semibold)).lineLimit(1)
                            Text(verbatim: "\(t.mistake != nil ? "错题" : "笔记") · 删除于 \(t.at)").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                        }
                        Spacer()
                        Button { s.restoreFromTrash(t) } label: { Label("恢复", systemImage: "arrow.counterclockwise") }.buttonStyle(.exercitare(.normal, small: true))
                    }
                    .padding(12).background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(ExercitareTheme.field))
                }
            }
        }
    }
}

struct ExercitareRestoreSheet: View {
    @EnvironmentObject private var s: ExercitareStore
    let backup: ExercitareBackup

    var body: some View {
        ExercitareSheet(title: "从备份恢复？", width: 460) {
            Text(verbatim: "备份时间：\(backup.exportedAt.prefix(16).replacingOccurrences(of: "T", with: " "))。其中有 \(backup.mistakes.count) 道错题、\(backup.notes.count) 条笔记。恢复会替换当前的错题、笔记、标签、笔记本、整卷和计划。").font(ExercitareTheme.font(14)).foregroundStyle(ExercitareTheme.sub)
            HStack { Spacer(); Button("取消") { s.closeModal() }.buttonStyle(.exercitare); Button("恢复") { s.apply(backup); s.closeModal(); s.toast("已从备份恢复") }.buttonStyle(.exercitare(.danger)) }
        }
    }
}

// MARK: AI 相关

struct ExercitareSourcesSheet: View {
    @EnvironmentObject private var s: ExercitareStore
    @State private var tab = ExercitareSourceKind.mistake

    var body: some View {
        let ss = s.currentSession
        let items: [(ExercitareLink, String, String)] = {
            switch tab {
            case .mistake: return s.mistakes.map { (ExercitareLink(kind: .mistake, id: $0.id), s.kp($0.kp).name, $0.stem) }
            case .section: return s.sections.map { (ExercitareLink(kind: .section, id: $0.id), "\($0.no) \($0.title)", $0.keySentence) }
            default: return s.notes.map { (ExercitareLink(kind: .note, id: $0.id), $0.title.isEmpty ? "未命名" : $0.title, $0.body.components(separatedBy: "\n").first ?? "") }
            }
        }()
        return ExercitareSheet(title: "添加来源") {
            ExercitareSegmented(items: [(ExercitareSourceKind.mistake, "错题"), (.section, "教材"), (.note, "笔记")], selection: $tab)
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                        let has = ss.sources.contains(it.0)
                        Button { s.addSource(session: ss.id, it.0); s.closeModal() } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 0) { Text(verbatim: it.1).font(ExercitareTheme.font(14, .semibold)); ExercitareMathText(it.2, size: 12.5, color: ExercitareTheme.sub).lineLimit(1) }
                                Spacer()
                                if has { Text(verbatim: "已添加").font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.faint) } else { Image(systemName: "plus") }
                            }
                            .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ExercitareTheme.field)).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(has)
                    }
                }
            }
            .frame(maxHeight: 360)
        }
    }
}

struct ExercitarePreviewSheet: View {
    @EnvironmentObject private var s: ExercitareStore
    let question: String
    let sessionID: String

    var body: some View {
        let ss = s.session(sessionID)
        let previewProvider = s.tutorPreview?.familyText("provider") ?? ""
        let previewModel = s.tutorPreview?.familyText("model") ?? ""
        let previewRoute = s.tutorPreview?.familyText("model_label") ?? ""
        let modelSummary = previewRoute.isEmpty ? "" : previewRoute + " · " + previewProvider + "/" + previewModel
        ExercitareSheet(title: "发送前预览") {
            if s.isLive, !modelSummary.isEmpty {
                Label("本次模型：\(modelSummary)", systemImage: "cloud")
                    .font(ExercitareTheme.font(12.5, .medium)).foregroundStyle(ExercitareTheme.blueDark)
            }
            Text(verbatim: s.isLive ? "以下是服务器生成的本次实际外发内容，确认后仅发送这一次。" : "以下是本次发送给「\(s.route(.tutor).label)」的全部内容，不含图片和没有关联的资料。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
            ScrollView {
                if s.isLive {
                    Text(s.tutorPreview?.pretty ?? "正在生成预览…")
                        .font(ExercitareTheme.font(12)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(14)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        label("你的问题"); ExercitareMathText(question)
                        ForEach(Array((ss?.sources ?? []).enumerated()), id: \.offset) { _, l in
                            if let i = s.sourceInfo(l) { label(i.name); ExercitareMathText(i.excerpt) }
                        }
                        label("回答方式"); Text(verbatim: (ss?.reveal ?? false) ? "允许给出完整答案" : "只给提示，不直接给答案")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }
            }
            .frame(maxHeight: 300).background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(ExercitareTheme.field))
            HStack { Spacer(); Button("取消") { s.closeModal() }.buttonStyle(.exercitare); Button("确认发送") { s.closeModal(); s.sendTutor(question, to: sessionID, confirmed: true) }.buttonStyle(.exercitare(.primary)).keyboardShortcut(.defaultAction).disabled(s.isLive && s.tutorPreview == nil) }
        }
    }

    private func label(_ t: String) -> some View { Text(verbatim: t).font(ExercitareTheme.font(11.5, .semibold)).foregroundStyle(ExercitareTheme.sub).padding(.top, 6) }
}

struct ExercitareAssessmentPreviewSheet: View {
    @EnvironmentObject private var s: ExercitareStore

    var body: some View {
        ExercitareSheet(title: "评分发送前预览") {
            Text(verbatim: "以下是服务器生成的实际评分载荷，包含本人确认文字和声明量规。确认后仅调用一次模型。")
                .font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
            ScrollView {
                Text(s.assessmentPreview?.pretty ?? "正在生成预览…")
                    .font(ExercitareTheme.font(12)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
            .frame(maxHeight: 340).background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(ExercitareTheme.field))
            HStack {
                Spacer()
                Button("取消") { s.closeModal() }.buttonStyle(.exercitare)
                Button("确认并评分") {
                    s.closeModal()
                    s.confirmAssessmentPreview()
                }
                .buttonStyle(.exercitare(.primary)).keyboardShortcut(.defaultAction)
                .disabled(s.assessmentPreview == nil)
            }
        }
    }
}

// MARK: 计划、整卷、作业

struct ExercitareAddTaskSheet: View {
    @EnvironmentObject private var s: ExercitareStore
    @State private var title = ""
    @State private var day = 0
    @State private var type = ExercitareEventType.review
    @State private var start = ExercitareAddTaskSheet.date("19:00")
    @State private var end = ExercitareAddTaskSheet.date("19:30")
    @State private var error = ""

    static func date(_ hm: String) -> Date { Calendar.current.date(bySettingHour: ExercitareDate.minutes(hm) / 60, minute: ExercitareDate.minutes(hm) % 60, second: 0, of: Date()) ?? Date() }

    var body: some View {
        ExercitareSheet(title: "添加任务") {
            ExercitareLabeled(title: "任务名称") { TextField("例如：复习三角函数错题", text: $title).exercitareField().onSubmit(save) }
            HStack(spacing: 12) {
                ExercitareLabeled(title: "日期") { ExercitareSelect(options: Array(-2...4).map { ($0, "\(ExercitareDate.md($0)) \($0 == 0 ? "今天" : ExercitareDate.weekday(ExercitareDate.offset($0)))") }, selection: $day) }
                ExercitareLabeled(title: "类型") { ExercitareSelect(options: ExercitareEventType.allCases.map { ($0, $0.label) }, selection: $type) }
            }
            HStack(spacing: 12) {
                ExercitareLabeled(title: "开始") { DatePicker("", selection: $start, displayedComponents: .hourAndMinute).labelsHidden() }
                ExercitareLabeled(title: "结束") { DatePicker("", selection: $end, displayedComponents: .hourAndMinute).labelsHidden() }
            }
            if !error.isEmpty { Text(verbatim: error).font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.pinkInk) }
            HStack { Spacer(); Button("取消") { s.closeModal() }.buttonStyle(.exercitare); Button("添加", action: save).buttonStyle(.exercitare(.primary)) }
        }
        .onAppear { day = s.planDay }
    }

    private func save() {
        if let e = s.addEvent(day: day, start: ExercitareDate.hm(start), end: ExercitareDate.hm(end), title: title, type: type) { error = e } else { s.closeModal(); s.toast("已添加任务") }
    }
}

struct ExercitareAIPlanSheet: View {
    @EnvironmentObject private var s: ExercitareStore
    @State private var picks = [true, true, true]

    var body: some View {
        let list = s.planSuggestions(), dt = ExercitareDate.offset(4)
        ExercitareSheet(title: "学习安排建议") {
            Text(verbatim: "根据掌握度最低的三个知识点，为 \(ExercitareDate.md(dt))（\(ExercitareDate.weekday(dt))）生成。这是示例建议，勾选后才会加入计划。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
            ForEach(Array(list.enumerated()), id: \.offset) { i, e in
                Button { picks[i].toggle() } label: {
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(picks[i] ? ExercitareTheme.blue : .white).overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(picks[i] ? ExercitareTheme.blue : Color(hex: 0xC1C6D1), lineWidth: 1.5))
                            .overlay { if picks[i] { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white) } }.frame(width: 22, height: 22)
                        VStack(alignment: .leading, spacing: 0) { Text(verbatim: e.title).font(ExercitareTheme.font(14)); Text(verbatim: "\(e.start)–\(e.end) · \(e.type.label)").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub) }
                        Spacer()
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12).background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(picks[i] ? ExercitareTheme.blueSoft : ExercitareTheme.field)).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(picks[i] ? .isSelected : [])
            }
            HStack { Spacer(); Button("取消") { s.closeModal() }.buttonStyle(.exercitare); Button("加入计划") { s.acceptSuggestions(list.enumerated().filter { picks[$0.offset] }.map(\.element)); s.closeModal() }.buttonStyle(.exercitare(.primary)).disabled(!picks.contains(true)) }
        }
    }
}

struct ExercitareNewPaperSheet: View {
    @EnvironmentObject private var s: ExercitareStore
    @State private var name = ""
    @State private var kind = "作业"
    @State private var error = ""

    var body: some View {
        ExercitareSheet(title: "新建整卷") {
            ExercitareLabeled(title: "名称") { TextField("例如：第四章单元测验", text: $name).exercitareField().onSubmit(save) }
            ExercitareLabeled(title: "类型") { ExercitareSelect(options: ["作业", "测验", "考试"].map { ($0, $0) }, selection: $kind) }
            Text(verbatim: "演示原型会从题库里随机放入 5 道题，由你逐题标记做对、做错或漏答。正式版本通过拍照导入整卷。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
            if !error.isEmpty { Text(verbatim: error).font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.pinkInk) }
            HStack { Spacer(); Button("取消") { s.closeModal() }.buttonStyle(.exercitare); Button("创建", action: save).buttonStyle(.exercitare(.primary)) }
        }
    }

    private func save() {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { error = "请填写名称。"; return }
        s.newPaper(name: name, kind: kind); s.closeModal()
    }
}

struct ExercitareAssignSheet: View {
    @EnvironmentObject private var s: ExercitareStore
    @State private var title = ""
    @State private var kp = "kp3"
    @State private var due = ExercitareDate.offset(3)
    @State private var error = ""

    var body: some View {
        let kps = s.kps.filter { k in s.bank.contains { $0.kp == k.id } }
        ExercitareSheet(title: "布置作业") {
            ExercitareLabeled(title: "作业名称") { TextField("例如：二次函数专项", text: $title).exercitareField().onSubmit(save) }
            HStack(spacing: 12) {
                ExercitareLabeled(title: "知识点") { ExercitareSelect(options: kps.map { k in (k.id, "\(k.name)（\(s.bank.filter { $0.kp == k.id }.count) 题）") }, selection: $kp) }
                ExercitareLabeled(title: "截止日期") { DatePicker("", selection: $due, displayedComponents: .date).labelsHidden() }
            }
            Text(verbatim: "会把题库里这个知识点的题目布置给全班 5 名学生。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
            if !error.isEmpty { Text(verbatim: error).font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.pinkInk) }
            HStack { Spacer(); Button("取消") { s.closeModal() }.buttonStyle(.exercitare); Button("布置", action: save).buttonStyle(.exercitare(.primary)) }
        }
    }

    private func save() {
        if title.trimmingCharacters(in: .whitespaces).isEmpty { error = "请填写作业名称。"; return }
        s.teachAssign(title: title, kp: kp, due: due); s.closeModal()
    }
}

struct ExercitareAdjustSheet: View {
    @EnvironmentObject private var s: ExercitareStore
    let id: String
    @State private var minutes = 30

    var body: some View {
        ExercitareSheet(title: "调整提议", width: 460) {
            Text(verbatim: s.family.proposals.first { $0.id == id }?.text ?? "").font(ExercitareTheme.font(14))
            ExercitareLabeled(title: "每天的时长") { ExercitareSelect(options: [15, 20, 30, 45].map { ($0, "\($0) 分钟") }, selection: $minutes) }
            HStack { Spacer(); Button("取消") { s.closeModal() }.buttonStyle(.exercitare); Button("按调整后的时长采纳") { s.closeModal(); s.acceptProposal(id, minutes: minutes) }.buttonStyle(.exercitare(.primary)) }
        }
        .onAppear { minutes = s.family.proposals.first { $0.id == id }?.minutes ?? 30 }
    }
}

// MARK: 导出与打印

struct ExercitareExportSheet: View {
    @EnvironmentObject private var s: ExercitareStore

    var body: some View {
        ExercitareSheet(title: "导出与打印", width: 940) {
            ExercitareAdaptiveStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    ExercitareSegmented(items: [(ExercitareExportKind.mistakes, "错题集"), (.report, "学习报告")], selection: $s.exportKind)
                    if s.exportKind == .mistakes {
                        ExercitareLabeled(title: "范围") {
                            ExercitareSelect(options: [(ExercitareExportScope.all, "全部错题（\(s.mistakes.count)）"), (.unmastered, "未掌握（\(s.count(.u))）"), (.due, "今日待复习（\(s.dueCount)）"), (.kp, "按知识点")], selection: $s.exportScope)
                        }
                        if s.exportScope == .kp { ExercitareLabeled(title: "知识点") { ExercitareSelect(options: s.kps.map { ($0.id, $0.name) }, selection: $s.exportKP) } }
                        toggle("附答案与解析", $s.exportAnswers)
                        toggle("留出订正空白", $s.exportBlank)
                    } else {
                        Text(verbatim: "报告包含错题概况、练习正确率、知识点掌握度与错因分布。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                    }
                    Spacer()
                    Button { ExercitarePrinter.print(s) } label: { Label("打印 / 存为 PDF", systemImage: "printer").frame(maxWidth: .infinity) }.buttonStyle(.exercitare(.primary, wide: true))
                }
                .frame(maxWidth: 250)
                ScrollView { ExercitareSheetPreview().padding(16) }
                    .frame(height: 440).background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(hex: 0xECEEF2)))
            }
        }
    }

    private func toggle(_ t: String, _ b: Binding<Bool>) -> some View {
        HStack { Text(verbatim: t).font(ExercitareTheme.font(14)); Spacer(); Toggle("", isOn: b).toggleStyle(ExercitareSwitchStyle()).labelsHidden().accessibilityLabel(t) }
    }
}

/// 打印与导出的纸面内容（预览和打印共用）
struct ExercitareSheetPreview: View {
    @EnvironmentObject private var s: ExercitareStore
    var width: CGFloat?
    var mistakeOverride: [ExercitareMistake]?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: s.exportKind == .report ? "学习报告" : "错题集").font(.system(size: 20, weight: .bold, design: .serif))
                Spacer()
                Text(verbatim: "\(s.user.name) · \(s.user.grade) · \(ExercitareDate.md(0))").font(.system(size: 12, design: .serif))
            }
            .padding(.bottom, 6).overlay(alignment: .bottom) { Rectangle().fill(.black).frame(height: 2) }
            if s.exportKind == .report { report } else { questions }
        }
        .foregroundStyle(.black)
        .padding(28)
        .frame(width: width, alignment: .topLeading)
        .frame(maxWidth: width == nil ? .infinity : nil, alignment: .topLeading)
        .background(Color.white)
    }

    private var report: some View {
        let h = s.practiceHistory, ok = h.reduce(0) { $0 + $1.correct }, n = h.reduce(0) { $0 + $1.count }
        var cs: [String: Int] = [:]
        for m in s.mistakes { for c in m.causes { cs[c, default: 0] += 1 } }
        return VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "错题共 \(s.mistakes.count) 道：未掌握 \(s.count(.u)) 道，复习中 \(s.count(.r)) 道，已掌握 \(s.count(.m)) 道。").font(.system(size: 13, design: .serif))
            Text(verbatim: "练习 \(h.count) 组，共 \(n) 题，答对 \(ok) 题" + (n > 0 ? "，正确率 \(Int((Double(ok) / Double(n) * 100).rounded()))%" : "") + "。").font(.system(size: 13, design: .serif))
            Text(verbatim: "知识点掌握度").font(.system(size: 14, weight: .bold, design: .serif)).padding(.top, 8)
            ForEach(s.weakKPs) { k in HStack { Text(verbatim: k.name); Spacer(); Text(verbatim: "\(k.mastery)%"); Text(verbatim: k.status.label).frame(width: 56, alignment: .trailing) }.font(.system(size: 12.5, design: .serif)).padding(.vertical, 2).overlay(alignment: .bottom) { Rectangle().fill(Color(hex: 0xBBBBBB)).frame(height: 1) } }
            Text(verbatim: "错因分布").font(.system(size: 14, weight: .bold, design: .serif)).padding(.top, 8)
            Text(verbatim: cs.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value) 次" }.joined(separator: "　").isEmpty ? "暂无记录" : cs.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value) 次" }.joined(separator: "　")).font(.system(size: 13, design: .serif))
        }
    }

    private var questions: some View {
        let list = mistakeOverride ?? s.exportMistakes
        return VStack(alignment: .leading, spacing: 12) {
            if list.isEmpty { Text(verbatim: "所选范围内没有错题。") }
            ForEach(Array(list.enumerated()), id: \.element.id) { i, m in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 4) {
                        Text(verbatim: "\(i + 1).").font(.system(size: 13.5, weight: .bold, design: .serif))
                        ExercitareMathText(m.stem, size: 13.5, color: .black)
                        Text(verbatim: "〔\(s.kp(m.kp).name)〕").font(.system(size: 11.5, design: .serif)).foregroundStyle(Color(hex: 0x666666)).fixedSize()
                    }
                    if s.exportBlank { RoundedRectangle(cornerRadius: 4).stroke(Color(hex: 0xBBBBBB), style: StrokeStyle(lineWidth: 1, dash: [4, 3])).frame(height: 64) }
                    if s.exportAnswers {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) { Text(verbatim: "答案："); ExercitareMathText(m.answer, size: 12.5, color: Color(hex: 0x333333)) }
                            if !m.solution.isEmpty { HStack(alignment: .top, spacing: 4) { Text(verbatim: "解析："); ExercitareMathText(m.solution, size: 12.5, color: Color(hex: 0x333333)) } }
                        }
                        .font(.system(size: 12.5, design: .serif)).padding(.leading, 10).overlay(alignment: .leading) { Rectangle().fill(Color(hex: 0x999999)).frame(width: 3) }
                    }
                }
            }
        }
    }
}

@MainActor
enum ExercitarePrinter {
    static func print(_ s: ExercitareStore, mistakes: [ExercitareMistake]? = nil) {
        #if os(macOS)
        let view = ExercitareSheetPreview(width: 540, mistakeOverride: mistakes).environmentObject(s)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 540, height: 800)
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: NSSize(width: 540, height: max(size.height, 200)))
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.topMargin = 36; info.bottomMargin = 36; info.leftMargin = 36; info.rightMargin = 36
        info.horizontalPagination = .fit
        let op = NSPrintOperation(view: host, printInfo: info)
        op.showsPrintPanel = true
        op.run()
        #else
        let host = UIHostingController(rootView: ExercitareSheetPreview(width: 540, mistakeOverride: mistakes).environmentObject(s))
        host.view.frame = CGRect(x: 0, y: 0, width: 540, height: 800)
        host.view.layoutIfNeeded()
        let printer = UIPrintInteractionController.shared
        printer.printingItem = host.view
        printer.present(animated: true)
        #endif
    }
}
