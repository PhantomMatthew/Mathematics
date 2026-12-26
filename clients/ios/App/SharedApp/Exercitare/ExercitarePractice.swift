import SwiftUI

// MARK: - 智能练习

struct ExercitarePracticePage: View {
    @EnvironmentObject private var s: ExercitareStore

    var body: some View {
        ExercitareScroll {
            switch s.practice.mode {
            case .setup: setup
            case .loading: loading
            case .running: running
            case .done: done
            }
        }
    }

    private var setup: some View {
        ExercitareAdaptiveStack {
            VStack(alignment: .leading, spacing: 14) {
                Text(verbatim: "生成一组练习").font(ExercitareTheme.font(15.5, .semibold))
                ExercitareLabeled(title: "出题依据") {
                    ExercitareSegmented(items: [(false, "薄弱知识点"), (true, "未掌握的错题")], selection: Binding(get: { s.practice.fromMistakes }, set: { s.setPracticeSource(fromMistakes: $0) }))
                }
                ExercitareLabeled(title: "知识点") {
                    if s.practiceKPs.isEmpty { Text(verbatim: "没有未掌握的错题").font(ExercitareTheme.font(13)).foregroundStyle(ExercitareTheme.sub) }
                    else {
                        ExercitareSelect(options: s.practiceKPs.map { k in
                            (k.id, "\(k.name) · 掌握度 \(k.mastery)%" + (s.practice.fromMistakes ? " · \(s.mistakes.filter { $0.kp == k.id && $0.status != .m }.count) 道错题" : ""))
                        }, selection: $s.practice.kp)
                    }
                }
                ExercitareLabeled(title: "题量") { ExercitareSegmented(items: [(3, "3 题"), (5, "5 题")], selection: $s.practice.count) }
                Button { s.generatePractice() } label: { Label("生成练习", systemImage: "sparkles") }.buttonStyle(.exercitare(.primary)).disabled(s.practiceKPs.isEmpty)
                let have = s.bank.filter { $0.kp == s.practice.kp }.count
                Text(verbatim: "演示题库共 \(s.bank.count) 题，「\(s.kp(s.practice.kp).name)」有 \(have) 题" + (have < s.practice.count ? "，不足的部分用相邻薄弱知识点补充" : "") + "。正式版本由模型生成变式题并交叉验证答案。")
                    .font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
            }
            .frame(maxWidth: .infinity, alignment: .leading).exercitareCard()
            VStack(alignment: .leading, spacing: 10) {
                HStack { Text(verbatim: "练习记录").font(ExercitareTheme.font(15.5, .semibold)); Spacer(); Text(verbatim: "\(s.practiceHistory.count) 组").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub) }
                ForEach(Array(s.practiceHistory.reversed())) { h in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: h.title).font(ExercitareTheme.font(14, .semibold))
                            Text(verbatim: h.date).font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
                        }
                        Spacer()
                        Text(verbatim: "\(h.correct) / \(h.count)").font(ExercitareTheme.font(14, .semibold).monospacedDigit()).foregroundStyle(Double(h.correct) / Double(h.count) >= 0.6 ? ExercitareTheme.greenInk : ExercitareTheme.pinkInk)
                        Button("再练") { s.startPractice(kp: h.kp) }.buttonStyle(.exercitare(.normal, small: true))
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(ExercitareTheme.field))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).exercitareCard()
        }
    }

    private var loading: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text(verbatim: "正在生成练习…").font(ExercitareTheme.font(20, .semibold))
            Text(verbatim: "从演示题库中挑选「\(s.kp(s.practice.kp).name)」的题目").font(ExercitareTheme.font(14)).foregroundStyle(ExercitareTheme.sub)
        }
        .padding(.vertical, 38).frame(maxWidth: 620).exercitareCard(padding: 0).frame(maxWidth: .infinity).padding(.top, 30)
    }

    @ViewBuilder
    private var running: some View {
        if s.practice.items.indices.contains(s.practice.index) {
            let item = s.practice.items[s.practice.index]
            let q = item.question
            let good = item.pick == 0
            VStack(spacing: 14) {
                HStack(spacing: 6) {
                    ForEach(Array(s.practice.items.enumerated()), id: \.offset) { i, x in
                        Capsule().fill(i == s.practice.index ? ExercitareTheme.blue : (x.submitted ? (x.pick == 0 ? ExercitareTheme.green : ExercitareTheme.pink) : Color(hex: 0xDCDFE6))).frame(width: 34, height: 6)
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        ExercitareChip(text: s.kp(q.kp).name)
                        if q.kp != s.practice.kp { ExercitareChip(text: "补充题", tone: .yellow) }
                    }
                    ExercitareMathText(q.stem, size: 17, lineSpacing: 7).padding(.vertical, 6)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                        ForEach(Array(item.order.enumerated()), id: \.offset) { j, oi in
                            Button { s.pickAnswer(oi) } label: {
                                HStack(spacing: 12) {
                                    Text(verbatim: String("ABCD".map { $0 }[j])).font(ExercitareTheme.font(12.5, .semibold))
                                        .foregroundStyle(item.pick == oi || (item.submitted && oi == 0) ? .white : ExercitareTheme.sub)
                                        .frame(width: 28, height: 28)
                                        .background(Circle().fill(optionDot(item, oi)))
                                    ExercitareMathText(q.options[oi], size: 15)
                                }
                                .padding(.horizontal, 14).padding(.vertical, 12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(optionFill(item, oi)))
                                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(optionBorder(item, oi), lineWidth: 1.5))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).disabled(item.submitted)
                            .accessibilityAddTraits(item.pick == oi ? .isSelected : [])
                        }
                    }
                    if item.submitted {
                        ExercitareNoticeBox(title: good ? "回答正确" : "回答错误", tone: good ? .green : .pink) { ExercitareMathText(q.explanation) }
                    }
                    HStack(spacing: 10) {
                        Spacer()
                        if item.submitted, !good {
                            Button { s.addPracticeMistake() } label: { Label(item.added ? "已加入错题本" : "加入错题本", systemImage: "book.closed") }.buttonStyle(.exercitare).disabled(item.added)
                        }
                        if item.submitted {
                            Button { s.nextPractice() } label: { Label(s.practice.index + 1 < s.practice.items.count ? "下一题" : "查看结果", systemImage: "arrow.right") }.buttonStyle(.exercitare(.primary))
                        } else {
                            Button("退出练习") { s.practice.mode = .setup }.buttonStyle(.exercitare)
                            Button("提交答案") { s.submitPractice() }.buttonStyle(.exercitare(.primary)).disabled(item.pick == nil)
                        }
                    }
                }
                .exercitareCard(padding: 22)
            }
            .frame(maxWidth: 760).frame(maxWidth: .infinity)
        }
    }

    private func optionFill(_ i: ExercitarePracticeItem, _ o: Int) -> Color {
        if i.submitted { return o == 0 ? ExercitareTheme.greenSoft : (i.pick == o ? ExercitareTheme.pinkSoft : ExercitareTheme.field) }
        return i.pick == o ? ExercitareTheme.blueSoft : ExercitareTheme.field
    }
    private func optionBorder(_ i: ExercitarePracticeItem, _ o: Int) -> Color {
        if i.submitted { return o == 0 ? ExercitareTheme.green : (i.pick == o ? ExercitareTheme.pink : .clear) }
        return i.pick == o ? ExercitareTheme.blue : .clear
    }
    private func optionDot(_ i: ExercitarePracticeItem, _ o: Int) -> Color {
        if i.submitted { return o == 0 ? ExercitareTheme.green : (i.pick == o ? ExercitareTheme.pink : .white) }
        return i.pick == o ? ExercitareTheme.blue : .white
    }

    private var done: some View {
        let ok = s.practice.items.filter { $0.pick == 0 }.count
        let total = s.practice.items.count
        let pct = Int((Double(ok) / Double(max(1, total)) * 100).rounded())
        return VStack(spacing: 14) {
            ExercitareRing(value: pct, color: pct >= 60 ? ExercitareTheme.blue : ExercitareTheme.pink, size: 96)
            Text(verbatim: "答对 \(ok) / \(total) 题").font(ExercitareTheme.font(20, .semibold))
            VStack(spacing: 8) {
                ForEach(s.practice.items) { it in
                    HStack(spacing: 10) {
                        Image(systemName: it.pick == 0 ? "checkmark" : "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 22, height: 22).background(Circle().fill(it.pick == 0 ? ExercitareTheme.green : ExercitareTheme.pink))
                        ExercitareMathText(it.question.stem, size: 13.5)
                        if it.added { Text(verbatim: "已收进错题本").font(ExercitareTheme.font(11.5)).foregroundStyle(ExercitareTheme.sub).fixedSize() }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ExercitareTheme.field))
                }
            }
            ExercitareFlow(spacing: 10, lineSpacing: 10) {
                Button("再来一组") { s.generatePractice() }.buttonStyle(.exercitare(.primary))
                Button("更换知识点") { s.practice.mode = .setup }.buttonStyle(.exercitare)
                Button("查看错题本") { s.go(.mistakes) }.buttonStyle(.exercitare)
            }
        }
        .padding(.vertical, 34).padding(.horizontal, 30).frame(maxWidth: 620).exercitareCard(padding: 0).frame(maxWidth: .infinity).padding(.top, 14)
    }
}

// MARK: - 知识图谱

struct ExercitareGraphPage: View {
    @EnvironmentObject private var s: ExercitareStore
    @Environment(\.exercitareCompact) private var compact

    var body: some View {
        if compact {
            ExercitareScroll {
                VStack(alignment: .leading, spacing: 12) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ExercitareSegmented(items: [(false, "图谱"), (true, "列表")], selection: $s.graphList)
                            chip(nil, "全部", s.kps.count)
                            chip(.u, "未掌握", s.kps.filter { $0.status == .u }.count)
                            chip(.r, "复习中", s.kps.filter { $0.status == .r }.count)
                            chip(.m, "已掌握", s.kps.filter { $0.status == .m }.count)
                        }
                    }
                    Group {
                        if s.graphList { list } else { graph }
                    }
                    .frame(height: 430)
                    .background(RoundedRectangle(cornerRadius: ExercitareTheme.radius, style: .continuous).fill(.white))
                    .clipShape(RoundedRectangle(cornerRadius: ExercitareTheme.radius, style: .continuous))
                    ExercitarePane { ExercitareKPDetail() }
                }
            }
        } else {
            ExercitareFit {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        ExercitareSegmented(items: [(false, "图谱"), (true, "列表")], selection: $s.graphList)
                        chip(nil, "全部", s.kps.count)
                        chip(.u, "未掌握", s.kps.filter { $0.status == .u }.count)
                        chip(.r, "复习中", s.kps.filter { $0.status == .r }.count)
                        chip(.m, "已掌握", s.kps.filter { $0.status == .m }.count)
                        Spacer()
                        Text(verbatim: s.isLive ? "圆圈里的数字是掌握度，连线从上级知识点指向下级" : "圆圈里的数字是掌握度，连线表示先修关系").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                    }
                    HStack(alignment: .top, spacing: 16) {
                        Group {
                            if s.graphList { list } else { graph }
                        }
                        .background(RoundedRectangle(cornerRadius: ExercitareTheme.radius, style: .continuous).fill(.white))
                        .clipShape(RoundedRectangle(cornerRadius: ExercitareTheme.radius, style: .continuous))
                        ExercitarePane { ExercitareKPDetail() }.frame(width: 300)
                    }
                }
            }
        }
    }

    private func chip(_ st: ExercitareStatus?, _ title: String, _ n: Int) -> some View {
        ExercitareChipButton(text: "\(title) \(n)", isOn: s.graphFilter == st) { s.graphFilter = st }
    }

    private var graph: some View {
        GeometryReader { geo in
            let cw = s.graphCanvas.width, ch = s.graphCanvas.height
            let sx = geo.size.width / cw, sy = geo.size.height / ch
            let scale = min(sx, sy)
            let ox = (geo.size.width - cw * scale) / 2, oy = (geo.size.height - ch * scale) / 2
            let pt: (ExercitareKP) -> CGPoint = { CGPoint(x: ox + $0.x * scale, y: oy + $0.y * scale) }
            ZStack {
                ForEach(Array(s.edges.enumerated()), id: \.offset) { _, e in
                    let a = s.kp(e.0), b = s.kp(e.1)
                    let on = e.0 == s.selectedKP || e.1 == s.selectedKP
                    Path { p in
                        let pa = pt(a), pb = pt(b), mx = (pa.x + pb.x) / 2
                        p.move(to: CGPoint(x: pa.x + 28 * scale, y: pa.y))
                        p.addCurve(to: CGPoint(x: pb.x - 28 * scale, y: pb.y), control1: CGPoint(x: mx, y: pa.y), control2: CGPoint(x: mx, y: pb.y))
                    }
                    .stroke(on ? ExercitareTheme.blue : Color(hex: 0xCDD2DC), lineWidth: on ? 2.4 : 1.6)
                }
                ForEach(s.kps) { k in
                    let tone = k.status.tone, on = k.id == s.selectedKP
                    let dim = s.graphFilter != nil && s.graphFilter != k.status
                    Button { s.selectedKP = k.id } label: {
                        VStack(spacing: 6) {
                            ZStack {
                                if on { Circle().stroke(tone.solid.opacity(0.45), lineWidth: 1.5).frame(width: 68 * scale, height: 68 * scale) }
                                Circle().fill(tone.background).frame(width: 54 * scale, height: 54 * scale)
                                    .overlay(Circle().stroke(tone.solid, lineWidth: on ? 3.5 : 2))
                                Text(verbatim: "\(k.mastery)").font(.system(size: 14 * max(0.85, scale), weight: .semibold)).foregroundStyle(tone.foreground)
                            }
                            Text(verbatim: k.name).font(.system(size: 12.5 * max(0.85, scale), weight: on ? .bold : .medium)).foregroundStyle(ExercitareTheme.ink).fixedSize()
                        }
                    }
                    .buttonStyle(.plain)
                    .position(x: pt(k).x, y: pt(k).y + 10 * scale)
                    .opacity(dim ? 0.25 : 1)
                    .accessibilityLabel("\(k.name)，掌握度 \(k.mastery)%，\(k.status.label)")
                }
            }
        }
        .padding(14)
    }

    private var list: some View {
        ScrollView {
            VStack(spacing: 4) {
                ForEach(s.weakKPs.filter { s.graphFilter == nil || $0.status == s.graphFilter }) { k in
                    Button { s.selectedKP = k.id } label: {
                        HStack(spacing: 12) {
                            Text(verbatim: k.name).font(ExercitareTheme.font(13.5, .medium)).frame(width: 130, alignment: .leading)
                            ExercitareBar(value: Double(k.mastery) / 100, tone: k.status.tone)
                            Text(verbatim: "\(k.mastery)%").font(ExercitareTheme.font(12.5).monospacedDigit()).foregroundStyle(ExercitareTheme.sub).frame(width: 44, alignment: .trailing)
                        }
                        .padding(10).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(k.id == s.selectedKP ? Color(hex: 0xF3F6FB) : .clear)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(14)
        }
    }
}

struct ExercitareKPDetail: View {
    @EnvironmentObject private var s: ExercitareStore

    var body: some View {
        let k = s.kp(s.selectedKP)
        let pre = s.edges.filter { $0.1 == k.id }.map { s.kp($0.0) }
        let nxt = s.edges.filter { $0.0 == k.id }.map { s.kp($0.1) }
        let ms = s.mistakes(inKP: k.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack { Text(verbatim: k.name).font(ExercitareTheme.font(20, .semibold)); Spacer(); ExercitareChip(text: k.status.label, tone: k.status.tone) }
            HStack(spacing: 10) { ExercitareBar(value: Double(k.mastery) / 100, tone: k.status.tone); Text(verbatim: "\(k.mastery)%").font(ExercitareTheme.font(15, .bold)) }
            group("先修知识", pre)
            group("后续知识", nxt)
            Text(verbatim: "关联错题 · \(ms.count)").font(ExercitareTheme.font(12.5, .semibold)).foregroundStyle(ExercitareTheme.sub).padding(.top, 10)
            if ms.isEmpty { Text(verbatim: "这个知识点还没有错题。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub) }
            ForEach(ms) { m in
                Button { s.openMistake(m.id) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) { Circle().fill(m.status.tone.solid).frame(width: 8, height: 8); Text(verbatim: m.status.label).font(ExercitareTheme.font(11.5)).foregroundStyle(ExercitareTheme.sub) }
                        ExercitareMathText(m.stem, size: 13, lineSpacing: 3).lineLimit(2)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            VStack(spacing: 8) {
                Button { s.startPractice(kp: k.id) } label: { Label("专项练习", systemImage: "pencil").frame(maxWidth: .infinity) }.buttonStyle(.exercitare(.primary, wide: true))
                if k.id == "kp3" { Button { s.openSection(s.libSection) } label: { Label("研读教材 \(s.section(s.libSection).no)", systemImage: "books.vertical").frame(maxWidth: .infinity) }.buttonStyle(.exercitare(.normal, wide: true)) }
            }
            .padding(.top, 14)
        }
    }

    private func group(_ title: String, _ list: [ExercitareKP]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title).font(ExercitareTheme.font(12.5, .semibold)).foregroundStyle(ExercitareTheme.sub).padding(.top, 10)
            if list.isEmpty { Text(verbatim: "无").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub) }
            ExercitareFlow { ForEach(list) { x in Button { s.selectedKP = x.id } label: { HStack(spacing: 6) { Circle().fill(x.status.tone.solid).frame(width: 8, height: 8); Text(verbatim: x.name) }.font(ExercitareTheme.font(12.5, .medium)).padding(.horizontal, 12).frame(height: 28).background(Capsule().fill(Color(hex: 0xEEF0F4))) }.buttonStyle(.plain) } }
        }
    }
}
