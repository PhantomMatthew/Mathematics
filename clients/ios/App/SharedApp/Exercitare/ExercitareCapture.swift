import SwiftUI

// MARK: - 录入错题

struct ExercitareCapturePage: View {
    @EnvironmentObject private var s: ExercitareStore
    @State private var showHistory = false

    var body: some View {
        ExercitareScroll {
            VStack(alignment: .leading, spacing: 18) {
                ExercitareAdaptiveStack {
                    steps
                    Button {
                        showHistory = true
                    } label: {
                        Label("录入历史\(s.captureHistory.isEmpty ? "" : " \(s.captureHistory.count)")", systemImage: "clock.arrow.circlepath")
                            .font(ExercitareTheme.font(13, .semibold))
                    }
                    .buttonStyle(.exercitare)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                switch s.cap.step {
                case 1: sources
                case 3: finished
                default: working
                }
            }
        }
        .onDisappear { if Self.shouldResetCapture(s.cap) { s.resetCapture() } }
        .sheet(isPresented: $showHistory) {
            ExercitareCaptureHistoryView()
                .environmentObject(s)
                .frame(minWidth: 320, idealWidth: 680, minHeight: 420)
        }
    }

    static func shouldResetCapture(_ capture: ExercitareCapture) -> Bool {
        capture.step == 2 && capture.mode != .folder
    }

    private var steps: some View {
        HStack(spacing: 8) {
            ForEach(Array(["选择来源", "识别与校对", "完成"].enumerated()), id: \.offset) { i, t in
                let n = i + 1
                HStack(spacing: 8) {
                    ZStack {
                        Circle().fill(n == s.cap.step ? ExercitareTheme.blue : (n < s.cap.step ? ExercitareTheme.greenSoft : Color(hex: 0xEEF0F4)))
                        if n < s.cap.step { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(ExercitareTheme.greenInk) }
                        else { Text(verbatim: "\(n)").font(ExercitareTheme.font(12)).foregroundStyle(n == s.cap.step ? .white : ExercitareTheme.sub) }
                    }
                    .frame(width: 26, height: 26)
                    Text(verbatim: t).font(ExercitareTheme.font(13, n == s.cap.step ? .semibold : .medium)).foregroundStyle(n == s.cap.step ? ExercitareTheme.blueDark : ExercitareTheme.sub)
                }
                .padding(.leading, 6).padding(.trailing, 16).padding(.vertical, 6)
                .background(Capsule().fill(.white))
            }
        }
    }

    private var sources: some View {
        VStack(alignment: .leading, spacing: 14) {
            ExercitareAdaptiveStack {
                card("camera", "拍照或导入图片", "识别单道题目，自动提取题干和公式", s.isLive ? "选择照片" : "使用示例照片", .photo)
                if s.isLive {
                    card("folder", "文件夹批量导入", "扫描全部图片，按画圈、打叉或红笔批改筛选", "设置筛选条件", .folder)
                }
                card("viewfinder", "整页试卷", "检测题目区域，一次导入多道题", "使用示例试卷", .page)
                card("keyboard", "手动录入", "直接输入题干、答案和解析", "开始输入", .manual)
            }
            Text(verbatim: s.isLive ? "照片会上传到后端识别；请对照照片校对题干、答案和解析。文件夹批量导入保留单题照片，多题照片按所选批改标记筛选。"
                 : "演示原型使用内置的示例图片，识别结果为示例数据；正式版本通过相机、相册或拖入图片录入。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
        }
    }

    private func card(_ symbol: String, _ title: String, _ sub: String, _ button: String, _ mode: ExercitareCapture.Mode) -> some View {
        Button { s.startCapture(mode) } label: {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(ExercitareTheme.blueDark)
                    .frame(width: 52, height: 52).background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(ExercitareTheme.blueSoft))
                Text(verbatim: title).font(ExercitareTheme.font(17, .semibold)).foregroundStyle(ExercitareTheme.ink)
                Text(verbatim: sub).font(ExercitareTheme.font(13)).foregroundStyle(ExercitareTheme.sub).multilineTextAlignment(.leading).frame(minHeight: 40, alignment: .topLeading)
                Text(verbatim: button).font(ExercitareTheme.font(12.5, .semibold)).foregroundStyle(ExercitareTheme.blueDark)
                    .padding(.horizontal, 13).frame(height: 32).background(Capsule().fill(ExercitareTheme.blueSoft))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .exercitareCard(padding: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var working: some View {
        switch s.cap.mode {
        case .manual:
            ExercitareCaptureFormView().frame(maxWidth: 720, alignment: .leading).exercitareCard(padding: 24)
        case .folder:
            ExercitareBatchCaptureView()
        case .photo:
            ExercitareAdaptiveStack {
                VStack(spacing: 8) {
                    if let img = s.cap.image {
                        Image(exercitareImage: img).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .accessibilityLabel("你选择的照片")
                    } else {
                        ExercitarePhotoSample(kind: .photo, scanning: s.cap.progress < 100)
                    }
                    Text(verbatim: s.cap.image == nil ? "示例照片" : "你选择的照片").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                }
                .frame(maxWidth: .infinity).exercitareCard()
                Group {
                    if s.cap.progress < 100 { waiting("正在识别题干、答案和解析…") } else { ExercitareCaptureFormView() }
                }
                .frame(maxWidth: .infinity, alignment: .leading).exercitareCard()
            }
        case .page:
            ExercitareAdaptiveStack {
                VStack(spacing: 8) {
                    ExercitarePhotoSample(kind: .page, scanning: s.cap.progress < 100)
                    Text(verbatim: "示例试卷 · 点击右侧题目可以取消或重新选中").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                }
                .frame(maxWidth: .infinity).exercitareCard()
                Group {
                    if s.cap.progress < 100 { waiting("正在检测题目区域…") } else { pageList }
                }
                .frame(maxWidth: .infinity, alignment: .leading).exercitareCard()
            }
        }
    }

    private func waiting(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: text).font(ExercitareTheme.font(15, .semibold))
            ExercitareBar(value: s.cap.progress / 100, height: 6)
            Text(verbatim: s.isLive ? "识别可能需要几分钟，完成后会自动显示题干、答案和解析，请勿重复上传" : "演示：识别结果为示例数据").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
        }
        .frame(maxWidth: .infinity, minHeight: 200, alignment: .center)
    }

    private var pageList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: "检测到 \(ExercitareSeed.pageSample.count) 道题").font(ExercitareTheme.font(15.5, .semibold))
            ForEach(Array(ExercitareSeed.pageSample.enumerated()), id: \.offset) { i, q in
                Button { s.cap.regions[i].toggle() } label: {
                    HStack(alignment: .top, spacing: 12) {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(s.cap.regions[i] ? ExercitareTheme.blue : .white)
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(s.cap.regions[i] ? ExercitareTheme.blue : Color(hex: 0xC1C6D1), lineWidth: 1.5))
                            .overlay { if s.cap.regions[i] { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white) } }
                            .frame(width: 22, height: 22).padding(.top, 2)
                        VStack(alignment: .leading, spacing: 2) {
                            ExercitareMathText(q.stem, size: 14)
                            HStack(spacing: 4) {
                                Text(verbatim: "\(s.kp(q.kp).name) · 正确答案")
                                ExercitareMathText(q.answer, size: 12.5, color: ExercitareTheme.sub).fixedSize()
                            }
                            .font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(s.cap.regions[i] ? ExercitareTheme.blueSoft : ExercitareTheme.field))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(s.cap.regions[i] ? .isSelected : [])
            }
            HStack {
                Spacer()
                Button("重新选择来源") { s.resetCapture() }.buttonStyle(.exercitare)
                Button("导入所选 \(s.cap.regions.filter { $0 }.count) 题") { s.importCaptureRegions() }
                    .buttonStyle(.exercitare(.primary)).disabled(!s.cap.regions.contains(true))
            }
            .padding(.top, 6)
        }
    }

    private var finished: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark").font(.system(size: 28, weight: .bold)).foregroundStyle(ExercitareTheme.greenInk)
                .frame(width: 64, height: 64).background(Circle().fill(ExercitareTheme.greenSoft))
            Text(verbatim: "已保存 \(s.cap.saved.count) 道错题").font(ExercitareTheme.font(20, .semibold))
            Text(verbatim: "已排入今日复习，稍后会在复习队列中出现。").font(ExercitareTheme.font(14)).foregroundStyle(ExercitareTheme.sub)
            HStack(spacing: 10) {
                Button("查看错题") { if let id = s.cap.saved.first { s.openMistake(id) } }.buttonStyle(.exercitare(.primary))
                Button("去复习") { s.go(.review) }.buttonStyle(.exercitare)
                Button("继续录入") { s.resetCapture() }.buttonStyle(.exercitare)
            }
        }
        .padding(.vertical, 38).padding(.horizontal, 30)
        .frame(maxWidth: 620).exercitareCard(padding: 0).frame(maxWidth: .infinity).padding(.top, 20)
    }
}

struct ExercitareCaptureHistoryView: View {
    @EnvironmentObject private var s: ExercitareStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if s.captureHistory.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "clock.arrow.circlepath").font(.system(size: 34)).foregroundStyle(ExercitareTheme.sub)
                        Text(verbatim: "还没有录入记录").font(ExercitareTheme.font(17, .semibold))
                        Text(verbatim: "拍照、手动录入和文件夹批量导入的结果会显示在这里。")
                            .font(ExercitareTheme.font(13)).foregroundStyle(ExercitareTheme.sub).multilineTextAlignment(.center)
                    }
                    .padding(30)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(s.captureHistory) { entry in
                        row(entry)
                            .listRowInsets(EdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16))
                            .listRowSeparator(.hidden)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("录入历史")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func row(_ entry: ExercitareCaptureHistoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: entry.mode == .folder ? "folder" : (entry.mode == .manual ? "keyboard" : "photo"))
                    .font(.system(size: 20)).foregroundStyle(ExercitareTheme.blueDark)
                    .frame(width: 42, height: 42)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ExercitareTheme.blueSoft))
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: entry.title).font(ExercitareTheme.font(15, .semibold)).lineLimit(2)
                    Text(verbatim: entry.createdAt.formatted(date: .abbreviated, time: .shortened))
                        .font(ExercitareTheme.font(11.5)).foregroundStyle(ExercitareTheme.sub)
                }
                Spacer(minLength: 4)
                Text(verbatim: statusLabel(entry.status))
                    .font(ExercitareTheme.font(11.5, .medium)).foregroundStyle(statusColor(entry.status))
            }
            Text(verbatim: summary(entry)).font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
            if let failure = entry.failure, !failure.isEmpty {
                Text(verbatim: failure).font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.pinkInk)
            }
            HStack(spacing: 10) {
                if entry.canRetry {
                    Button(retryLabel(entry)) {
                        dismiss()
                        s.go(.capture)
                        s.retryCaptureHistory(entry.id)
                    }
                    .buttonStyle(.exercitare(.primary))
                }
                if let saved = entry.savedIDs.first {
                    Button("查看错题") {
                        dismiss()
                        s.openMistake(saved)
                    }
                    .buttonStyle(.exercitare)
                }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(ExercitareTheme.field))
    }

    private func summary(_ entry: ExercitareCaptureHistoryEntry) -> String {
        if entry.mode == .folder {
            return "共 \(entry.total) 题 · 已保存 \(entry.savedIDs.count) · 未成功 \(entry.failedCount)"
        }
        if !entry.savedIDs.isEmpty { return "已保存 1 道错题" }
        switch entry.status {
        case .processing: return "正在识别或保存"
        case .awaitingImport: return "识别完成，等待校对保存"
        case .completed: return "已完成"
        case .partial, .failed: return "没有导入成功，可以重新导入"
        case .cancelled: return "本次录入已取消，可以重新开始"
        }
    }

    private func retryLabel(_ entry: ExercitareCaptureHistoryEntry) -> String {
        if entry.status == .awaitingImport { return "继续校对" }
        if entry.mode == .folder && !entry.savedIDs.isEmpty { return "重试未成功项" }
        return entry.mode == .folder ? "继续导入" : "重新导入"
    }

    private func statusLabel(_ status: ExercitareCaptureHistoryEntry.Status) -> String {
        switch status {
        case .processing: "处理中"
        case .awaitingImport: "待导入"
        case .completed: "已完成"
        case .partial: "部分成功"
        case .failed: "未成功"
        case .cancelled: "已取消"
        }
    }

    private func statusColor(_ status: ExercitareCaptureHistoryEntry.Status) -> Color {
        switch status {
        case .completed: ExercitareTheme.greenInk
        case .failed: ExercitareTheme.pinkInk
        case .processing, .awaitingImport, .partial: ExercitareTheme.blueDark
        case .cancelled: ExercitareTheme.sub
        }
    }
}

/// 题干、答案、知识点、错因、标签表单（录入与校对共用）
struct ExercitareCaptureFormView: View {
    @EnvironmentObject private var s: ExercitareStore
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ExercitareLabeled(title: "题干（公式写在 $ $ 之间，如 $x^2$）") {
                TextEditor(text: $s.cap.form.stem).exercitareEditor(minHeight: 70).frame(height: 86)
            }
            VStack(alignment: .leading) {
                if s.cap.form.stem.isEmpty { Text(verbatim: "题干预览").foregroundStyle(ExercitareTheme.faint).font(ExercitareTheme.font(13)) }
                else { ExercitareMathText(s.cap.form.stem, size: 15) }
            }
            .padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color(hex: 0xD5D9E2), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            ExercitareAdaptiveStack(spacing: 12) {
                ExercitareLabeled(title: "我的答案") { TextField("", text: $s.cap.form.mine).exercitareField() }
                ExercitareLabeled(title: "正确答案") { TextField("", text: $s.cap.form.answer).exercitareField() }
            }
            ExercitareLabeled(title: "解析（可选）") { TextEditor(text: $s.cap.form.solution).exercitareEditor(minHeight: 50).frame(height: 62) }
            ExercitareAdaptiveStack(spacing: 12) {
                ExercitareLabeled(title: "知识点") { ExercitareSelect(options: s.captureKPs.map { ($0.id, $0.name) }, selection: $s.cap.form.kp) }
                ExercitareLabeled(title: "难度") { ExercitareSelect(options: [1, 2, 3].map { ($0, String(repeating: "★", count: $0)) }, selection: $s.cap.form.difficulty) }
            }
            ExercitareLabeled(title: "错因") {
                ExercitareFlow { ForEach(s.causes, id: \.self) { c in
                    ExercitareChipButton(text: c, isOn: s.cap.form.causes.contains(c)) {
                        if let k = s.cap.form.causes.firstIndex(of: c) { s.cap.form.causes.remove(at: k) } else { s.cap.form.causes.append(c) }
                    }
                } }
            }
            ExercitareLabeled(title: "标签") {
                ExercitareFlow { ForEach(s.tags) { t in
                    ExercitareChipButton(text: t.name, isOn: s.cap.form.tags.contains(t.id)) {
                        if let k = s.cap.form.tags.firstIndex(of: t.id) { s.cap.form.tags.remove(at: k) } else { s.cap.form.tags.append(t.id) }
                    }
                } }
            }
            if !error.isEmpty { Text(verbatim: error).font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.pinkInk) }
            HStack {
                Spacer()
                Button("重新选择来源") { s.resetCapture() }.buttonStyle(.exercitare)
                Button("保存到错题本") { if !s.saveCapture() { error = "请填写题干和正确答案。" } }.buttonStyle(.exercitare(.primary))
            }
        }
    }
}

/// 示例照片与示例试卷（用矢量绘制，不依赖图片文件）
struct ExercitarePhotoSample: View {
    enum Kind { case photo, page }
    let kind: Kind
    let scanning: Bool
    @State private var phase = false

    var body: some View {
        ZStack {
            Rectangle().fill(kind == .photo ? Color(hex: 0xE9E4D8) : Color(hex: 0xFFFDF7))
            if kind == .photo {
                RoundedRectangle(cornerRadius: 3).fill(Color(hex: 0xFFFDF7)).overlay(RoundedRectangle(cornerRadius: 3).stroke(Color(hex: 0xDDD6C4)))
                    .padding(22).rotationEffect(.degrees(-2))
                VStack(alignment: .leading, spacing: 16) {
                    Text(verbatim: "7. 已知函数 f(x)=2x²−8x+5，\n    求 f(x) 的最小值。").font(.system(size: 15, design: .serif)).lineSpacing(8)
                    Text(verbatim: "解：最小值为 5").font(.custom("Kaiti SC", size: 19)).foregroundStyle(Color(hex: 0x2948A8)).rotationEffect(.degrees(-3))
                    HStack(spacing: 16) {
                        Image(systemName: "xmark").font(.system(size: 26, weight: .bold)).foregroundStyle(Color(hex: 0xE0393F))
                        Text(verbatim: "−3 分").font(.custom("Kaiti SC", size: 15)).foregroundStyle(Color(hex: 0xE0393F))
                    }
                    .padding(.leading, 150)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(48)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: "高二数学 · 周测（节选）").font(.system(size: 17, weight: .semibold, design: .serif)).frame(maxWidth: .infinity).padding(.top, 26)
                    ForEach(Array(["1. 函数 y=−x²+4x 的最大值是多少？|答：2", "2. 已知 tan α=2，求 sin α·cos α 的值。|答：2", "3. 求曲线 y=x² 在点 (1,1) 处的切线方程。|答：y=x"].enumerated()), id: \.offset) { i, t in
                        let p = t.components(separatedBy: "|")
                        VStack(alignment: .leading, spacing: 22) {
                            Text(verbatim: p[0]).font(.system(size: 14, design: .serif))
                            HStack(spacing: 40) {
                                Text(verbatim: p[1]).font(.custom("Kaiti SC", size: 17)).foregroundStyle(Color(hex: 0x2948A8))
                                Image(systemName: "xmark").font(.system(size: 20, weight: .bold)).foregroundStyle(Color(hex: 0xE0393F))
                            }
                        }
                        .padding(.top, i == 0 ? 54 : 70).padding(.horizontal, 34)
                    }
                    Spacer()
                }
            }
            if scanning {
                GeometryReader { g in
                    Rectangle().fill(ExercitareTheme.blue).frame(height: 3).shadow(color: ExercitareTheme.blue.opacity(0.5), radius: 9)
                        .offset(y: phase ? g.size.height * 0.94 : g.size.height * 0.04)
                }
            }
        }
        .aspectRatio(kind == .photo ? 1.4 : 0.81, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(ExercitareTheme.line))
        .onAppear { withAnimation(.easeInOut(duration: 1.3).repeatForever()) { phase = true } }
        .accessibilityLabel(kind == .photo ? "示例照片：一道二次函数最小值的题目和手写的错误答案" : "示例试卷：三道题目")
    }
}
