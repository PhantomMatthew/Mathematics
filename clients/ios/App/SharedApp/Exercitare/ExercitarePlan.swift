import SwiftUI

// MARK: - 学习计划

struct ExercitarePlanPage: View {
    @EnvironmentObject private var s: ExercitareStore
    @Environment(\.exercitareCompact) private var compact
    private let days = Array(-2...4)

    var body: some View {
        ExercitareScroll {
            VStack(spacing: 16) {
                HStack(spacing: compact ? 4 : 10) {
                    ForEach(days, id: \.self) { d in
                        let date = ExercitareDate.offset(d), n = s.events(on: d).count, on = s.planDay == d
                        Button { s.planDay = d } label: {
                            VStack(spacing: 1) {
                                Text(verbatim: d == 0 ? "今天" : ExercitareDate.weekday(date)).font(ExercitareTheme.font(12)).opacity(on ? 0.85 : 1).foregroundStyle(on ? .white : ExercitareTheme.sub)
                                Text(verbatim: "\(Calendar.current.component(.day, from: date))").font(ExercitareTheme.font(22, .bold)).foregroundStyle(on ? .white : ExercitareTheme.ink)
                                Text(verbatim: n > 0 ? "\(n) 项" : "空闲").font(ExercitareTheme.font(11)).foregroundStyle(on ? .white.opacity(0.85) : ExercitareTheme.faint)
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(on ? ExercitareTheme.blue : .white))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                let ev = s.events(on: s.planDay), done = ev.filter(\.done).count
                ExercitareAdaptiveStack {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(verbatim: "\(ExercitareDate.md(s.planDay)) · \(ExercitareDate.weekday(ExercitareDate.offset(s.planDay)))").font(ExercitareTheme.font(15.5, .semibold))
                            Spacer()
                            Button { s.modal = .addTask } label: { Label("添加任务", systemImage: "plus") }.buttonStyle(.exercitare(.primary, small: true))
                        }
                        if ev.isEmpty { ExercitareEmpty(symbol: "calendar", text: "这一天还没有安排").frame(minHeight: 180) }
                        ForEach(ev) { e in
                            HStack(spacing: 12) {
                                Button { s.toggleEvent(e.id) } label: {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(e.done ? e.type.accent : .white)
                                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(e.type.accent, lineWidth: 1.5))
                                        .overlay { if e.done { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white) } }
                                        .frame(width: 24, height: 24)
                                }
                                .buttonStyle(.plain).accessibilityLabel("完成「\(e.title)」").accessibilityAddTraits(e.done ? .isSelected : [])
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(verbatim: e.title).font(ExercitareTheme.font(14, .semibold)).strikethrough(e.done).opacity(e.done ? 0.6 : 1)
                                    Text(verbatim: "\(e.start)–\(e.end) · \(e.type.label)").font(ExercitareTheme.font(12.5)).foregroundStyle(Color(hex: 0x4B4F5B))
                                }
                                Spacer()
                                Button("开始") { s.openEvent(e) }.buttonStyle(.exercitare(.normal, small: true))
                                Button { s.deleteEvent(e.id) } label: { Image(systemName: "trash") }.buttonStyle(ExercitareIconButtonStyle(size: 34, bordered: true)).accessibilityLabel("删除任务")
                            }
                            .padding(.leading, 20).padding(.trailing, 14).padding(.vertical, 12)
                            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(e.type.fill))
                            .overlay(alignment: .leading) { Capsule().fill(e.type.accent).frame(width: 4).padding(.vertical, 12).padding(.leading, 8) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).exercitareCard()
                    VStack(spacing: 16) {
                        VStack(spacing: 8) {
                            Text(verbatim: "当日进度").font(ExercitareTheme.font(15.5, .semibold)).frame(maxWidth: .infinity, alignment: .leading)
                            ExercitareRing(value: ev.isEmpty ? 0 : Int((Double(done) / Double(ev.count) * 100).rounded()), size: 96)
                            Text(verbatim: ev.isEmpty ? "没有任务" : "已完成 \(done) / \(ev.count) 项").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                        }
                        .exercitareCard()
                        VStack(alignment: .leading, spacing: 10) {
                            Text(verbatim: "让导师帮你排计划").font(ExercitareTheme.font(15.5, .semibold))
                            Text(verbatim: "根据最薄弱的知识点，生成一天的学习安排，由你决定是否采纳。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                            Button { if s.useAI(.plan) { s.modal = .aiPlan } } label: { Label("生成建议（示例）", systemImage: "sparkles") }.buttonStyle(.exercitare(.soft))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).exercitareCard()
                    }
                    .frame(width: compact ? nil : 280)
                }
            }
        }
    }
}

// MARK: - 学习报告

struct ExercitareStatsPage: View {
    @EnvironmentObject private var s: ExercitareStore
    @Environment(\.exercitareCompact) private var compact
    @State private var week = 0

    var body: some View {
        ExercitareScroll {
            let h = s.practiceHistory, ok = h.reduce(0) { $0 + $1.correct }, n = h.reduce(0) { $0 + $1.count }
            let fs = s.focusLog.reduce(0) { $0 + $1.seconds }
            VStack(spacing: 16) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: compact ? 2 : 4), spacing: 12) {
                    kpi("book.closed", "错题总数", "\(s.mistakes.count)", "道")
                    kpi("checkmark.circle", "已掌握", "\(s.count(.m))", "道")
                    kpi("pencil", "练习正确率", "\(n > 0 ? Int((Double(ok) / Double(n) * 100).rounded()) : 0)", "%")
                    kpi("scope", "累计专注", "\(Int((Double(fs) / 60).rounded()))", "分钟")
                }
                ExercitareAdaptiveStack {
                    line.frame(maxWidth: .infinity).exercitareCard()
                    donut.frame(width: compact ? nil : 360).exercitareCard()
                }
                ExercitareAdaptiveStack {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack { Text(verbatim: "知识点掌握度").font(ExercitareTheme.font(15.5, .semibold)); Spacer(); Button("打开知识图谱") { s.go(.graph) }.buttonStyle(.plain).font(ExercitareTheme.font(12.5, .semibold)).foregroundStyle(ExercitareTheme.blueDark) }
                        ForEach(s.weakKPs) { k in
                            Button { s.openKP(k.id) } label: {
                                HStack(spacing: 12) {
                                    Text(verbatim: k.name).font(ExercitareTheme.font(13.5, .medium)).frame(width: 130, alignment: .leading)
                                    ExercitareBar(value: Double(k.mastery) / 100, tone: k.status.tone)
                                    Text(verbatim: "\(k.mastery)%").font(ExercitareTheme.font(12.5).monospacedDigit()).foregroundStyle(ExercitareTheme.sub).frame(width: 44, alignment: .trailing)
                                }
                                .padding(.vertical, 5).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).exercitareCard()
                    VStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(verbatim: "专注记录").font(ExercitareTheme.font(15.5, .semibold))
                            if s.focusLog.isEmpty { Text(verbatim: "还没有专注记录。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub) }
                            ForEach(s.focusLog) { f in
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(verbatim: "专注 \(f.seconds >= 60 ? "\(Int((Double(f.seconds) / 60).rounded())) 分钟" : "\(f.seconds) 秒")").font(ExercitareTheme.font(14, .semibold))
                                    Text(verbatim: f.at).font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
                                }
                                .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(ExercitareTheme.field))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).exercitareCard()
                        VStack(alignment: .leading, spacing: 10) {
                            Text(verbatim: "导出").font(ExercitareTheme.font(15.5, .semibold))
                            Text(verbatim: "生成可打印的学习报告或错题集。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                            HStack {
                                Button { s.exportKind = .report; s.modal = .export } label: { Label("学习报告", systemImage: "printer") }.buttonStyle(.exercitare(.primary))
                                Button { s.exportKind = .mistakes; s.modal = .export } label: { Label("错题集", systemImage: "book.closed") }.buttonStyle(.exercitare)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).exercitareCard()
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func kpi(_ symbol: String, _ title: String, _ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(verbatim: title).font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                Spacer()
                Image(systemName: symbol).foregroundStyle(ExercitareTheme.blueDark).frame(width: 38, height: 38).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ExercitareTheme.blueSoft))
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(verbatim: value).font(.system(size: 34, weight: .semibold))
                Text(verbatim: unit).font(ExercitareTheme.font(13, .medium)).foregroundStyle(ExercitareTheme.sub)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).exercitareCard()
    }

    private var line: some View {
        let data = s.timeData[week], tot = data.map(\.total)
        let np = week == 1 ? 7 : ExercitareDate.todayIndex + 1
        let mx = Double(max(60, tot.max() ?? 60))
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: "每日学习时长").font(ExercitareTheme.font(15.5, .semibold))
                Spacer()
                ExercitareSegmented(items: [(0, "本周"), (1, "上周")], selection: $week, small: true)
            }
            GeometryReader { g in
                let W = g.size.width, H = g.size.height
                let px: (Int) -> CGFloat = { 34 + CGFloat($0) * (W - 68) / 6 }
                let py: (Int) -> CGFloat = { H - 30 - CGFloat(Double($0) / mx) * (H - 60) }
                ZStack {
                    Path { p in
                        p.move(to: CGPoint(x: px(0), y: H - 30))
                        for i in 0..<np { p.addLine(to: CGPoint(x: px(i), y: py(tot[i]))) }
                        p.addLine(to: CGPoint(x: px(np - 1), y: H - 30))
                    }.fill(ExercitareTheme.blue.opacity(0.08))
                    Path { p in
                        for i in 0..<np { i == 0 ? p.move(to: CGPoint(x: px(i), y: py(tot[i]))) : p.addLine(to: CGPoint(x: px(i), y: py(tot[i]))) }
                    }.stroke(ExercitareTheme.blue, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
                    ForEach(0..<7, id: \.self) { i in
                        if i < np {
                            Circle().fill(.white).overlay(Circle().stroke(ExercitareTheme.blue, lineWidth: 2.2)).frame(width: 8, height: 8).position(x: px(i), y: py(tot[i]))
                            Text(verbatim: "\(tot[i])").font(ExercitareTheme.font(11, .semibold)).position(x: px(i), y: py(tot[i]) - 12)
                        } else {
                            Circle().fill(Color(hex: 0xD5D9E2)).frame(width: 6, height: 6).position(x: px(i), y: H - 30)
                        }
                        Text(verbatim: "周" + "一二三四五六日".map(String.init)[i]).font(ExercitareTheme.font(11, .medium)).foregroundStyle(ExercitareTheme.sub).position(x: px(i), y: H - 8)
                    }
                }
            }
            .frame(height: 190)
            .accessibilityLabel("\(week == 1 ? "上周" : "本周")每日学习时长，单位分钟：" + tot.prefix(np).map(String.init).joined(separator: "、"))
            Text(verbatim: "单位：分钟。" + (week == 1 ? "" : "本周还没到的日子用灰点表示。")).font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
        }
    }

    /// 环形图各段的起止比例（段与段之间留一点缝）
    private func arcs(_ values: [Int], total: Int) -> [(CGFloat, CGFloat)] {
        var start = 0.0
        return values.map { v in
            let frac = Double(v) / Double(max(1, total))
            defer { start += frac }
            return (CGFloat(start + 0.004), CGFloat(max(start + 0.005, start + frac - 0.004)))
        }
    }

    private var donut: some View {
        var counts: [String: Int] = [:]
        for m in s.mistakes { for c in m.causes { counts[c, default: 0] += 1 } }
        let entries = counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        let total = entries.reduce(0) { $0 + $1.value }
        let colors: [Color] = [ExercitareTheme.blue, ExercitareTheme.cyan, ExercitareTheme.pink, Color(hex: 0xF5B83D), Color(hex: 0x2FD65B)]
        return VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: "错因分布").font(ExercitareTheme.font(15.5, .semibold))
            if total == 0 { Text(verbatim: "还没有标记错因。").foregroundStyle(ExercitareTheme.sub) }
            else {
                HStack(spacing: 22) {
                    ZStack {
                        ForEach(Array(arcs(entries.map(\.value), total: total).enumerated()), id: \.offset) { i, a in
                            Circle().trim(from: a.0, to: a.1).stroke(colors[i % 5], style: StrokeStyle(lineWidth: 16)).frame(width: 96, height: 96).rotationEffect(.degrees(-90))
                        }
                        VStack(spacing: 0) { Text(verbatim: "\(total)").font(.system(size: 24, weight: .semibold)); Text(verbatim: "次标记").font(ExercitareTheme.font(10.5)).foregroundStyle(ExercitareTheme.sub) }
                    }
                    .frame(width: 112, height: 112).padding(8)
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(Array(entries.enumerated()), id: \.offset) { i, e in
                            HStack(spacing: 8) { Circle().fill(colors[i % 5]).frame(width: 9, height: 9); Text(verbatim: e.key).font(ExercitareTheme.font(13)); Spacer(); Text(verbatim: "\(e.value)").font(ExercitareTheme.font(13, .bold)) }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 竞赛

struct ExercitareCompetePage: View {
    @EnvironmentObject private var s: ExercitareStore
    @Environment(\.exercitareCompact) private var compact

    var body: some View {
        let c = s.comps.first { $0.id == s.compSelected } ?? s.comps[0]
        let hn = s.compHints[c.id] ?? 0, sol = s.compSolution.contains(c.id)
        ExercitareFit {
            if compact {
                VStack(spacing: 10) {
                    Menu {
                        ForEach(s.comps) { x in Button(x.title) { s.compSelected = x.id } }
                    } label: {
                        HStack {
                            Text(c.title).font(ExercitareTheme.font(14, .semibold)).lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.down")
                        }
                        .padding(.horizontal, 14).frame(height: 42)
                        .background(RoundedRectangle(cornerRadius: 14).fill(.white))
                    }
                    detail(c, hn: hn, sol: sol)
                }
            } else {
                HStack(alignment: .top, spacing: 16) {
                    competitionList(current: c).frame(width: 330)
                    detail(c, hn: hn, sol: sol)
                }
            }
        }
    }

    private func competitionList(current c: ExercitareComp) -> some View {
        ExercitarePane(padding: 10) {
            VStack(spacing: 4) {
                ForEach(s.comps) { x in
                    Button { s.compSelected = x.id } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(verbatim: x.category).font(ExercitareTheme.font(11.5, .semibold)).foregroundStyle(ExercitareTheme.sub)
                                Spacer()
                                Text(verbatim: String(repeating: "★", count: x.level) + String(repeating: "☆", count: 3 - x.level)).font(.system(size: 12)).foregroundStyle(Color(hex: 0xF0A81C))
                                if x.done { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(ExercitareTheme.greenInk) }
                            }
                            Text(verbatim: x.title).font(ExercitareTheme.font(14, .semibold))
                            ExercitareMathText(x.question, size: 13, lineSpacing: 3).lineLimit(2)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(x.id == c.id ? ExercitareTheme.blueSoft : .clear)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func detail(_ c: ExercitareComp, hn: Int, sol: Bool) -> some View {
        ExercitarePane {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    ExercitareChip(text: c.category)
                    ExercitareChip(text: String(repeating: "★", count: c.level) + String(repeating: "☆", count: 3 - c.level))
                    ExercitareChip(text: c.done ? "已解决" : "未解决", tone: c.done ? .green : .yellow)
                }
                Text(verbatim: c.title).font(.system(size: 28, weight: .semibold)).padding(.top, 4)
                ExercitareMathText(c.question, size: 17, lineSpacing: 7).padding(.vertical, 6)
                ForEach(0..<min(hn, c.hints.count), id: \.self) { i in ExercitareNoticeBox(title: "提示 \(i + 1) / \(c.hints.count)", tone: .yellow) { ExercitareMathText(c.hints[i]) } }
                if sol { ExercitareNoticeBox(title: "参考解答", tone: .green) { ExercitareMathText(c.solution) } }
                ExercitareFlow(spacing: 8, lineSpacing: 8) {
                    if hn < c.hints.count { Button { s.compHints[c.id, default: 0] += 1 } label: { Label(hn > 0 ? "再看一条提示" : "看一条提示", systemImage: "lightbulb") }.buttonStyle(.exercitare) }
                    Button { if sol { s.compSolution.remove(c.id) } else { s.compSolution.insert(c.id) } } label: { Label(sol ? "收起解答" : "查看解答", systemImage: "eye") }.buttonStyle(.exercitare)
                    Button { s.toggleCompDone(c.id) } label: { Label(c.done ? "标为未解决" : "我解出来了", systemImage: "checkmark") }.buttonStyle(.exercitare(c.done ? .normal : .primary))
                }
                .padding(.top, 8)
                Text(verbatim: "演示原型内置 \(s.comps.count) 道示例题。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
            }
        }
    }
}
