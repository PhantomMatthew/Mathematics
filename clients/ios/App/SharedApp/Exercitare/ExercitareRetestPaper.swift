import SwiftUI
import ExercitareClientCore

struct ExercitareRetestPaperSheet: View {
    @EnvironmentObject private var s: ExercitareStore

    var body: some View {
        ExercitareSheet(title: "错题组卷", width: 620) {
            Text(verbatim: "把错题组成一套可打印试卷。只保留题干和选项，每题都有独立留白作答区，不附答案与解析。")
                .font(ExercitareTheme.font(13)).foregroundStyle(ExercitareTheme.sub)
            ExercitareLabeled(title: "组卷范围") {
                ExercitareSelect(options: [
                    (ExercitareExportScope.all, "全部错题（\(s.mistakes.count)）"),
                    (.unmastered, "未掌握（\(s.count(.u))）"),
                    (.kp, "按知识点"),
                ], selection: $s.retestScope)
            }
            if s.retestScope == .kp {
                ExercitareLabeled(title: "知识点") {
                    ExercitareSelect(options: s.kps.map { ($0.id, $0.name) }, selection: $s.retestKP)
                }
            }
            ExercitareLabeled(title: "题目数量") {
                HStack(spacing: 12) {
                    TextField("1–500", value: $s.retestCount, format: .number)
                        .exercitareField().frame(width: 90)
                        .accessibilityLabel("题目数量")
                    Stepper("", value: $s.retestCount, in: 1...500).labelsHidden()
                    Spacer()
                    Text(verbatim: "当前范围 \(s.retestCandidates.count) 题；不足时按实际数量")
                        .font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
                }
            }
            HStack {
                Text(verbatim: "打乱题目顺序").font(ExercitareTheme.font(14))
                Spacer()
                Toggle("", isOn: $s.retestShuffle).toggleStyle(ExercitareSwitchStyle()).labelsHidden().accessibilityLabel("打乱题目顺序")
            }
            HStack(spacing: 8) {
                ExercitareChip(text: "无答案解析", symbol: "eye.slash")
                ExercitareChip(text: "每题留白", symbol: "square.dashed")
                ExercitareChip(text: "A4 打印", symbol: "printer")
            }
            if s.retestBusy {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(verbatim: statusText).font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                }
            }
            if let error = s.retestError {
                Text(verbatim: error).font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.pinkInk)
            }
            HStack {
                Spacer()
                if s.retestJob?.status == .done {
                    Button { s.openRetestPreview() } label: {
                        Label("预览 PDF", systemImage: "doc.magnifyingglass")
                    }
                    .buttonStyle(.exercitare)
                }
                Button(s.retestBusy ? "正在生成…" : "生成整卷 PDF") { s.createRetestPaper() }
                    .buttonStyle(.exercitare(.primary))
                    .disabled(s.retestBusy || s.retestCandidates.isEmpty)
            }
        }
        .sheet(item: $s.retestPreview) { job in
            if let env = s.env {
                PDFPreviewScreen(job: job, service: env.export)
            }
        }
    }

    private var statusText: String {
        switch s.retestJob?.status {
        case .pending: "任务已创建，等待渲染…"
        case .rendering: "正在排版题目和留白作答区…"
        case .done: "整卷已生成"
        case .failed: "渲染失败"
        case nil: "正在创建整卷任务…"
        }
    }
}
