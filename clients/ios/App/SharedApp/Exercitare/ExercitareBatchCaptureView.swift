import SwiftUI

struct ExercitareBatchCaptureView: View {
    @EnvironmentObject private var s: ExercitareStore

    private var started: Bool { s.cap.folderName != nil }
    private var selectedCount: Int { s.cap.batchItems.filter { $0.status == .ready && $0.selected }.count }
    private var readyCount: Int { s.cap.batchItems.filter { $0.status == .ready }.count }
    private var excludedCount: Int { s.cap.batchItems.filter { $0.status == .excluded }.count }
    private var failedCount: Int { s.cap.batchItems.filter { $0.status == .failed }.count }
    private var imageCount: Int { Set(s.cap.batchItems.map(\.groupID)).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            conditions
            if started {
                summary
                ForEach(s.cap.batchItems) { item in row(item) }
                actions
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: "folder.badge.plus").font(.system(size: 30)).foregroundStyle(ExercitareTheme.blueDark)
                    Text(verbatim: "选择包含错题照片的文件夹").font(ExercitareTheme.font(17, .semibold))
                    Text(verbatim: "支持 JPG、PNG、HEIC、WebP、BMP 和 GIF，子文件夹中的图片也会按文件名顺序逐张识别。")
                        .font(ExercitareTheme.font(13)).foregroundStyle(ExercitareTheme.sub)
                    Button("选择文件夹并开始") { s.liveChooseCaptureFolder() }
                        .buttonStyle(.exercitare(.primary))
                        .disabled(!s.cap.hasBatchFilter)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .exercitareCard(padding: 24)
            }
        }
    }

    private var conditions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: "错题筛选条件").font(ExercitareTheme.font(16, .semibold))
            Text(verbatim: "单题图片直接导入；多题图片满足任一已选条件即可导入。LLM 只放行明确答错的题，无法判断时不会猜测。")
                .font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
            ExercitareFlow {
                ForEach(ExercitareMistakeMark.allCases) { mark in
                    ExercitareChipButton(text: mark.label, isOn: s.cap.markFilter.contains(mark)) {
                        s.toggleBatchMark(mark)
                    }
                    .disabled(started)
                }
                ExercitareChipButton(text: "LLM 判断错题", isOn: s.cap.aiJudgeEnabled) {
                    s.toggleBatchAIJudge()
                }
                .disabled(started)
            }
            if !s.cap.hasBatchFilter {
                Text(verbatim: "至少选择一个条件才能开始").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.pinkInk)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .exercitareCard()
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(s.cap.folderName ?? "", systemImage: "folder")
                    .font(ExercitareTheme.font(15, .semibold)).lineLimit(1)
                Spacer()
                Text(verbatim: "共 \(imageCount) 张 · \(s.cap.batchItems.count) 题").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
            }
            if s.cap.batchRunning {
                ExercitareBar(value: s.cap.progress / 100, height: 6)
                Text(verbatim: s.cap.batchPaused
                     ? "已暂停。不会上传下一张；已提交的图片可在服务端完成识别，点击继续后接着处理。"
                     : "正在逐张上传和识别，切换到其他页面也会继续，回来时进度保留。")
                    .font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
            } else {
                Text(verbatim: "符合 \(readyCount) · 排除 \(excludedCount) · 失败 \(failedCount) · 已保存 \(s.cap.saved.count)")
                    .font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .exercitareCard()
    }

    private func row(_ item: ExercitareBatchCaptureItem) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Button { s.toggleBatchItemSelection(item.id) } label: {
                Image(systemName: item.selected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 20)).foregroundStyle(item.selected ? ExercitareTheme.blue : ExercitareTheme.faint)
            }
            .buttonStyle(.plain)
            .disabled(item.status != .ready || s.cap.batchRunning || s.cap.batchImporting)
            .padding(.top, 4)
            .accessibilityLabel(item.selected ? "取消导入 \(item.name)" : "选择导入 \(item.name)")

            if let image = item.image {
                Image(exercitareImage: image).resizable().scaledToFill()
                    .frame(width: 88, height: 70)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                Image(systemName: "photo").font(.system(size: 23)).foregroundStyle(ExercitareTheme.sub)
                    .frame(width: 88, height: 70)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ExercitareTheme.field))
            }

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(verbatim: item.name + (item.questionNumber.map { " · 第 \($0) 题" } ?? "")).font(ExercitareTheme.font(14, .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    Label(statusLabel(item.status), systemImage: statusSymbol(item.status))
                        .font(ExercitareTheme.font(11.5, .medium)).foregroundStyle(statusColor(item.status))
                }
                if !item.marks.isEmpty {
                    HStack(spacing: 5) {
                        ForEach(item.marks.sorted(by: { $0.rawValue < $1.rawValue })) { mark in
                            Label(mark.label, systemImage: mark.symbol)
                                .font(ExercitareTheme.font(11.5)).foregroundStyle(ExercitareTheme.blueDark)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Capsule().fill(ExercitareTheme.blueSoft))
                        }
                    }
                }
                if s.cap.aiJudgeEnabled, item.content?.llmIncorrect == true {
                    Label("LLM 判断作答明确错误", systemImage: "sparkles")
                        .font(ExercitareTheme.font(11.5, .medium)).foregroundStyle(ExercitareTheme.pinkInk)
                    if let reason = item.content?.incorrectReason, !reason.isEmpty {
                        Text(verbatim: reason).font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
                    }
                }
                if let stem = item.content?.stemLatex ?? item.content?.stemText, !stem.isEmpty {
                    ExercitareMathText(stem, size: 13, color: ExercitareTheme.sub).lineLimit(2)
                }
                if item.status == .ready, !item.splitCandidate, (item.content?.questionCount ?? 1) <= 1 {
                    Text(verbatim: "单题图片，无需标记也可导入")
                        .font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
                }
                if item.status == .excluded {
                    Text(verbatim: item.marks.isEmpty
                         ? (s.cap.aiJudgeEnabled ? "未检测到错题标记，LLM 也未明确判定作答错误" : "多题图片未检测到清晰的错题标记")
                         : "检测到的标记不在本次筛选条件中")
                        .font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
                }
                if let failure = item.failure {
                    Text(verbatim: failure).font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.pinkInk)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(item.selected ? ExercitareTheme.blueSoft : .white))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(item.selected ? ExercitareTheme.blue.opacity(0.35) : ExercitareTheme.line))
    }

    private var actions: some View {
        HStack {
            if s.cap.batchRunning {
                Button(s.cap.batchPaused ? "继续识别" : "暂停识别") { s.toggleBatchPause() }.buttonStyle(.exercitare)
            }
            Button("取消导入") { s.resetCapture() }.buttonStyle(.exercitare)
                .disabled(s.cap.batchImporting)
            Spacer()
            if s.cap.batchImporting {
                ProgressView().controlSize(.small)
            }
            Button("导入所选 \(selectedCount) 道错题") { s.liveImportBatch() }
                .buttonStyle(.exercitare(.primary))
                .disabled(selectedCount == 0 || s.cap.batchRunning || s.cap.batchImporting)
        }
    }

    private func statusLabel(_ status: ExercitareBatchCaptureItem.Status) -> String {
        switch status {
        case .waiting: "等待"
        case .recognizing: "识别中"
        case .ready: "可导入"
        case .excluded: "已排除"
        case .failed: "失败"
        case .saving: "导入中"
        case .saved: "已保存"
        }
    }

    private func statusSymbol(_ status: ExercitareBatchCaptureItem.Status) -> String {
        switch status {
        case .waiting: "clock"
        case .recognizing: "sparkle.magnifyingglass"
        case .ready: "checkmark.circle"
        case .excluded: "minus.circle"
        case .failed: "exclamationmark.triangle"
        case .saving: "arrow.up.circle"
        case .saved: "checkmark.circle.fill"
        }
    }

    private func statusColor(_ status: ExercitareBatchCaptureItem.Status) -> Color {
        switch status {
        case .ready, .saved: ExercitareTheme.greenInk
        case .failed: ExercitareTheme.pinkInk
        case .recognizing, .saving: ExercitareTheme.blueDark
        case .waiting, .excluded: ExercitareTheme.sub
        }
    }
}
