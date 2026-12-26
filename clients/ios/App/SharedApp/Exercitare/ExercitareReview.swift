import SwiftUI

// MARK: - 今日复习

struct ExercitareReviewPage: View {
    @EnvironmentObject private var s: ExercitareStore
    @Environment(\.exercitareCompact) private var compact

    var body: some View {
        ExercitareScroll {
            if let m = s.currentReview {
                ExercitareAdaptiveStack {
                    main(m).frame(maxWidth: .infinity)
                    side(m).frame(width: compact ? nil : 270)
                }
                .frame(maxWidth: 1080)
            } else {
                done.frame(maxWidth: .infinity)
            }
        }
    }

    private func main(_ m: ExercitareMistake) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            ExercitareBar(value: Double(s.review.index) / Double(max(1, s.review.queue.count)), height: 6)
                .accessibilityLabel("已复习 \(s.review.index) / \(s.review.queue.count)")
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    ExercitareChipButton(text: s.kp(m.kp).name, symbol: "point.3.connected.trianglepath.dotted", showsToggle: false) { s.openKP(m.kp) }
                    ExercitareChip(text: m.status.label, tone: m.status.tone)
                    Spacer()
                    Text(verbatim: m.source).font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                }
                ExercitareMathText(m.stem, size: 17, lineSpacing: 7)
                ExercitareMistakePhotos(keys: m.images)
                ExercitareNoticeBox(title: "我当时的答案", tone: .pink) { ExercitareMathText(m.mine.isEmpty ? "未填写" : m.mine) }
                if s.review.shown {
                    ExercitareNoticeBox(title: "正确答案", tone: .green) {
                        VStack(alignment: .leading, spacing: 4) {
                            ExercitareMathText(m.answer, size: 16, weight: .bold)
                            if !m.solution.isEmpty { ExercitareMathText(m.solution, color: Color(hex: 0x3C4A41)) }
                        }
                    }
                } else {
                    Button { s.showAnswer() } label: {
                        HStack(spacing: 8) {
                            Text(verbatim: "显示答案")
                            Text(verbatim: "空格").font(ExercitareTheme.font(11)).padding(.horizontal, 7).background(Capsule().fill(.white.opacity(0.22)))
                        }
                    }
                    .buttonStyle(.exercitare(.primary, wide: true))
                    .keyboardShortcut(.space, modifiers: [])
                }
            }
            .exercitareCard(padding: 24)

            if s.review.shown {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: compact ? 2 : 4), spacing: 10) {
                    ForEach(Array(ExercitareGrade.allCases.enumerated()), id: \.element) { i, g in
                        Button { s.grade(g) } label: {
                            ZStack(alignment: .topTrailing) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: g.label).font(ExercitareTheme.font(14.5, .bold))
                                    Text(verbatim: s.nextInterval(g, for: m)).font(ExercitareTheme.font(12)).opacity(0.8)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Text(verbatim: "\(i + 1)").font(ExercitareTheme.font(11)).padding(.horizontal, 6).background(Capsule().fill(.white.opacity(0.7)))
                            }
                            .foregroundStyle(g.tone.foreground)
                            .padding(.horizontal, 14).padding(.vertical, 12)
                            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(g.tone.background))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [])
                    }
                }
            } else {
                Text(verbatim: "先在心里或草稿纸上做一遍，再看答案。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub).frame(maxWidth: .infinity)
            }
        }
    }

    private func side(_ m: ExercitareMistake) -> some View {
        VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: "今日队列").font(ExercitareTheme.font(15.5, .semibold))
                ForEach(Array(s.review.queue.enumerated()), id: \.offset) { i, id in
                    let current = i == s.review.index
                    HStack(spacing: 10) {
                        ZStack {
                            Circle().fill(current ? ExercitareTheme.blue : (i < s.review.index ? ExercitareTheme.greenSoft : Color(hex: 0xEEF0F4)))
                            if i < s.review.index { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(ExercitareTheme.greenInk) }
                            else { Text(verbatim: "\(i + 1)").font(ExercitareTheme.font(11)).foregroundStyle(current ? .white : ExercitareTheme.sub) }
                        }
                        .frame(width: 22, height: 22)
                        Text(verbatim: s.mistake(id).map { s.kp($0.kp).name } ?? "").font(ExercitareTheme.font(13, current ? .semibold : .regular)).lineLimit(1)
                        Spacer()
                        Text(verbatim: i < s.review.index && i < s.review.log.count ? s.review.log[i].grade.label : (current ? "进行中" : ""))
                            .font(ExercitareTheme.font(11.5))
                    }
                    .foregroundStyle(current ? ExercitareTheme.blueDark : ExercitareTheme.sub)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(current ? ExercitareTheme.blueSoft : .clear))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .exercitareCard()
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: "需要帮助？").font(ExercitareTheme.font(15.5, .semibold))
                Button { s.askAbout(ExercitareLink(kind: .mistake, id: m.id)) } label: { Label("问 AI 导师", systemImage: "sparkles").frame(maxWidth: .infinity) }
                    .buttonStyle(.exercitare(.soft, wide: true))
                Button { s.openMistake(m.id) } label: { Label("查看错题详情", systemImage: "book.closed").frame(maxWidth: .infinity) }
                    .buttonStyle(.exercitare(.normal, wide: true))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .exercitareCard()
        }
    }

    private var done: some View {
        let log = s.review.log
        let c: (ExercitareGrade) -> Int = { g in log.filter { $0.grade == g }.count }
        return VStack(spacing: 14) {
            Image(systemName: "checkmark").font(.system(size: 28, weight: .bold)).foregroundStyle(ExercitareTheme.greenInk)
                .frame(width: 64, height: 64).background(Circle().fill(ExercitareTheme.greenSoft))
            Text(verbatim: log.isEmpty ? "今天没有到期的错题" : "今天的复习完成了").font(ExercitareTheme.font(20, .semibold))
            Text(verbatim: log.isEmpty ? "新录入的错题会自动排进复习计划。"
                 : "共评分 \(log.count) 次：很熟练 \(c(.easy)) · 想起来了 \(c(.good)) · 有点模糊 \(c(.hard)) · 忘记了 \(c(.again))")
                .font(ExercitareTheme.font(14)).foregroundStyle(ExercitareTheme.sub).multilineTextAlignment(.center)
            ExercitareFlow(spacing: 10, lineSpacing: 10) {
                if let weakest = s.weakKPs.first {
                    Button("做一组专项练习") { s.startPractice(kp: weakest.id) }.buttonStyle(.exercitare(.primary))
                } else {
                    Button("录入错题") { s.go(.capture) }.buttonStyle(.exercitare(.primary))
                }
                Button("查看错题本") { s.go(.mistakes) }.buttonStyle(.exercitare)
                Button("回到首页") { s.go(.home) }.buttonStyle(.exercitare)
            }
        }
        .frame(maxWidth: 620)
        .padding(.vertical, 38).padding(.horizontal, 30)
        .exercitareCard(padding: 0)
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }
}

/// 带标题的彩色说明框（我的答案、正确答案、提示等）
struct ExercitareNoticeBox<Content: View>: View {
    let title: String
    var tone: ExercitareTone = .neutral
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: title).font(ExercitareTheme.font(11.5, .semibold)).tracking(0.4).foregroundStyle(tone.foreground)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(tone.background))
    }
}
