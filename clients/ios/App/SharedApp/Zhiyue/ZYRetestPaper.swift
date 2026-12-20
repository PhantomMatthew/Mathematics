import SwiftUI
import ExercitareClientCore

struct ZYRetestPaperSheet: View {
    @EnvironmentObject private var s: ZYStore

    var body: some View {
        ZYSheet(title: "错题组卷", width: 620) {
            Text(verbatim: "把错题组成一套可打印试卷。只保留题干和选项，每题都有独立留白作答区，不附答案与解析。")
                .font(ZY.font(13)).foregroundStyle(ZY.sub)
            ZYLabeled(title: "组卷范围") {
                ZYSelect(options: [
                    (ZYExportScope.all, "全部错题（\(s.mistakes.count)）"),
                    (.unmastered, "未掌握（\(s.count(.u))）"),
                    (.kp, "按知识点"),
                ], selection: $s.retestScope)
            }
            if s.retestScope == .kp {
                ZYLabeled(title: "知识点") {
                    ZYSelect(options: s.kps.map { ($0.id, $0.name) }, selection: $s.retestKP)
                }
            }
            ZYLabeled(title: "题目数量") {
                HStack(spacing: 12) {
                    TextField("1–500", value: $s.retestCount, format: .number)
                        .zyField().frame(width: 90)
                        .accessibilityLabel("题目数量")
                    Stepper("", value: $s.retestCount, in: 1...500).labelsHidden()
                    Spacer()
                    Text(verbatim: "当前范围 \(s.retestCandidates.count) 题；不足时按实际数量")
                        .font(ZY.font(12)).foregroundStyle(ZY.sub)
                }
            }
            HStack {
                Text(verbatim: "打乱题目顺序").font(ZY.font(14))
                Spacer()
                Toggle("", isOn: $s.retestShuffle).toggleStyle(ZYSwitchStyle()).labelsHidden().accessibilityLabel("打乱题目顺序")
            }
            HStack(spacing: 8) {
                ZYChip(text: "无答案解析", symbol: "eye.slash")
                ZYChip(text: "每题留白", symbol: "square.dashed")
                ZYChip(text: "A4 打印", symbol: "printer")
            }
            if s.retestBusy {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(verbatim: statusText).font(ZY.font(12.5)).foregroundStyle(ZY.sub)
                }
            }
            if let error = s.retestError {
                Text(verbatim: error).font(ZY.font(12.5)).foregroundStyle(ZY.pinkInk)
            }
            HStack {
                Spacer()
                if s.retestJob?.status == .done {
                    Button { s.openRetestPreview() } label: {
                        Label("预览 PDF", systemImage: "doc.magnifyingglass")
                    }
                    .buttonStyle(.zy)
                }
                Button(s.retestBusy ? "正在生成…" : "生成整卷 PDF") { s.createRetestPaper() }
                    .buttonStyle(.zy(.primary))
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
