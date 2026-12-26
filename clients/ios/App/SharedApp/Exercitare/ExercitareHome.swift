import SwiftUI

// MARK: - 学习首页

struct ExercitareHomePage: View {
    @EnvironmentObject private var s: ExercitareStore
    @Environment(\.exercitareWide) private var wide
    @Environment(\.exercitareCompact) private var compact
    @State private var ask = ""

    var body: some View {
        ExercitareScroll {
            VStack(alignment: .leading, spacing: 0) {
                ExercitareAdaptiveStack {
                    accuracyCard.frame(maxWidth: .infinity)
                    timeCard.frame(maxWidth: .infinity)
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: "继续学习").font(ExercitareTheme.font(20, .semibold))
                    Text(verbatim: "3 项").font(ExercitareTheme.font(13)).foregroundStyle(ExercitareTheme.sub)
                    Spacer()
                    Button("查看计划") { s.go(.plan) }.buttonStyle(.plain).font(ExercitareTheme.font(12.5, .semibold)).foregroundStyle(ExercitareTheme.blueDark)
                }
                .padding(.top, 22).padding(.bottom, 12)
                ExercitareAdaptiveStack {
                    VStack(spacing: 12) { continueRows }
                    aiCard.frame(width: compact ? nil : 258)
                }
                if !wide { ExercitareRailContent().padding(.top, 24) }
            }
        }
    }

    // 练习正确率
    private var accuracyCard: some View {
        let recent = Array(s.practiceHistory.suffix(5))
        return VStack(spacing: 8) {
            HStack(alignment: .bottom, spacing: 14) {
                if recent.isEmpty {
                    Text(verbatim: "还没有练习记录").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub).frame(maxWidth: .infinity)
                }
                ForEach(Array(recent.enumerated()), id: \.element.id) { i, r in
                    let pct = Int((Double(r.correct) / Double(max(1, r.count)) * 100).rounded())
                    Capsule()
                        .fill(i == recent.count - 1 ? AnyShapeStyle(LinearGradient(colors: [Color(hex: 0x4A86FF), ExercitareTheme.blue], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(ExercitareTheme.cyan))
                        .frame(maxWidth: 46)
                        .frame(height: max(16, CGFloat(pct) * 1.2))
                        .overlay(alignment: .top) {
                            if i == recent.count - 1 {
                                Text(verbatim: "\(pct)%").font(ExercitareTheme.font(11, .semibold)).foregroundStyle(.white)
                                    .padding(.horizontal, 9).padding(.vertical, 2)
                                    .background(Capsule().fill(ExercitareTheme.navy))
                                    .offset(y: -30)
                            }
                        }
                        .help("\(r.title) · \(pct)%")
                }
            }
            .frame(height: 150, alignment: .bottom)
            .frame(maxWidth: .infinity)
            .padding(.top, 34).padding(.horizontal, 18)
            footer(title: "练习正确率", sub: "最近 \(recent.count) 次练习") {
                ExercitareIconButton(symbol: "chart.bar", label: "查看学习报告", size: 34, bordered: true) { s.go(.stats) }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Color(hex: 0xF8F9FB)))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(.white, lineWidth: 1))
    }

    // 学习时长
    private var timeCard: some View {
        let week = s.timeData[s.homeWeek]
        let mx = Double(max(1, week.map(\.total).max() ?? 1))
        let sum: (KeyPath<ExercitareDayTime, Int>) -> Int = { k in week.reduce(0) { $0 + $1[keyPath: k] } }
        let hours: (Int) -> String = { m in String(format: "%.1f", Double(m) / 60).replacingOccurrences(of: ".0", with: "") }
        return VStack(spacing: 8) {
            HStack(alignment: .center, spacing: 18) {
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(Array(week.enumerated()), id: \.offset) { i, d in
                        VStack(spacing: 6) {
                            VStack(spacing: 4) {
                                segment(d.review, mx, ExercitareTheme.pink)
                                segment(d.practice, mx, ExercitareTheme.blue)
                                segment(d.read, mx, Color(hex: 0x2FD65B))
                            }
                            .frame(height: 124, alignment: .bottom)
                            Text(verbatim: "一二三四五六日".map(String.init)[i]).font(ExercitareTheme.font(10.5)).foregroundStyle(ExercitareTheme.sub)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    legend("复习", hours(sum(\.review)), ExercitareTheme.pink)
                    legend("练习", hours(sum(\.practice)), ExercitareTheme.blue)
                    legend("阅读", hours(sum(\.read)), Color(hex: 0x2FD65B))
                }
            }
            .frame(height: 150)
            .padding(.top, 34).padding(.horizontal, 18)
            footer(title: "学习时长", sub: "合计 \(hours(sum(\.review) + sum(\.practice) + sum(\.read))) 小时") {
                HStack(spacing: 6) {
                    Text(verbatim: s.homeWeek == 1 ? "上周" : "本周").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                    ExercitareIconButton(symbol: "chevron.left", label: "看上周", size: 28, bordered: true) { s.homeWeek = 1 }.disabled(s.homeWeek == 1)
                    ExercitareIconButton(symbol: "chevron.right", label: "看本周", size: 28, bordered: true) { s.homeWeek = 0 }.disabled(s.homeWeek == 0)
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Color(hex: 0xF8F9FB)))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(.white, lineWidth: 1))
    }

    @ViewBuilder
    private func segment(_ v: Int, _ mx: Double, _ c: Color) -> some View {
        if v > 0 { Capsule().fill(c).frame(width: 6, height: CGFloat(Double(v) / mx * 112)) }
    }

    private func legend(_ name: String, _ hours: String, _ c: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Circle().fill(c).frame(width: 7, height: 7).padding(.top, 4)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: name).font(ExercitareTheme.font(10.5)).foregroundStyle(ExercitareTheme.sub)
                Text(verbatim: "\(hours) 小时").font(ExercitareTheme.font(12.5, .semibold))
            }
        }
    }

    private func footer<T: View>(title: String, sub: String, @ViewBuilder trailing: () -> T) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: title).font(ExercitareTheme.font(15, .semibold))
                Text(verbatim: sub).font(ExercitareTheme.font(11.5)).foregroundStyle(ExercitareTheme.sub)
            }
            Spacer()
            trailing()
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.white).shadow(color: Color(hex: 0x1B2A5A, opacity: 0.04), radius: 9, y: 4))
    }

    // 继续学习
    @ViewBuilder private var continueRows: some View {
        let sec = s.section(s.libSection)
        row("今日复习" + (s.dueCount > 0 ? " · \(s.dueCount) 道" : ""), s.dueCount > 0 ? "到期的错题，先回忆再看答案" : "今天的队列已清空", highlighted: false) { s.go(.review) }
        row("教材研读 · \(sec.no) \(sec.title)", "第 \(sec.page) 页 · \(sec.read ? "已读，可以回看" : "还没读完")", highlighted: true) { s.openSection(sec.id) }
        if let weakest = s.weakKPs.first {
            row("专项练习 · \(weakest.name)", "当前掌握度 \(weakest.mastery)%，是最薄弱的知识点", highlighted: false) { s.startPractice(kp: weakest.id) }
        } else {
            row("专项练习", "录入错题后，将按知识点掌握度推荐练习", highlighted: false) { s.go(.capture) }
        }
    }

    private func row(_ title: String, _ sub: String, highlighted: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title).font(ExercitareTheme.font(16, .semibold)).foregroundStyle(ExercitareTheme.ink)
                    Text(verbatim: sub).font(ExercitareTheme.font(13)).foregroundStyle(ExercitareTheme.sub)
                }
                Spacer()
                Image(systemName: "arrow.right")
            }
            .foregroundStyle(ExercitareTheme.ink)
            .padding(.horizontal, 22).padding(.vertical, 17)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(highlighted ? Color(hex: 0xD3E5FC) : Color(hex: 0xF8F9FB)))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(highlighted ? .clear : .white, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var aiCard: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: 0x1E8BFF), Color(hex: 0x1667E8), Color(hex: 0x2AA9F5)], startPoint: .topLeading, endPoint: .bottomTrailing))
            ExercitareCurves().stroke(.white.opacity(0.5), lineWidth: 1.2).offset(x: 40, y: 70).clipped()
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: "AI 导师").font(ExercitareTheme.font(10.5, .semibold)).tracking(1.6).opacity(0.9)
                Text(verbatim: "卡在哪一步？\n问问导师").font(.system(size: 24, weight: .semibold)).lineSpacing(3)
                Text(verbatim: "依据你的教材、笔记和错题来回答").font(ExercitareTheme.font(12.5)).opacity(0.9)
                Spacer(minLength: 12)
                HStack(spacing: 4) {
                    TextField("例如：为什么顶点在右边？", text: $ask)
                        .textFieldStyle(.plain).font(ExercitareTheme.font(13)).foregroundStyle(ExercitareTheme.ink)
                        .onSubmit(send)
                        .accessibilityLabel("向 AI 导师提问")
                    Button(action: send) {
                        Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 34, height: 34).background(Circle().fill(ExercitareTheme.navy))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("发送")
                }
                .padding(.leading, 16).padding(.trailing, 4).padding(.vertical, 4)
                .background(Capsule().fill(.white))
            }
            .foregroundStyle(.white)
            .padding(22)
        }
        .frame(height: 236)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private func send() {
        let q = ask
        ask = ""
        s.askFromHome(q)
    }
}

/// 一组向下开口的抛物线，作为品牌装饰
struct ExercitareCurves: Shape {
    var count = 7

    func path(in rect: CGRect) -> Path {
        var p = Path()
        for i in 0..<count {
            let inset = CGFloat(i) * 14
            p.move(to: CGPoint(x: rect.minX + inset, y: rect.minY))
            p.addQuadCurve(to: CGPoint(x: rect.maxX - inset, y: rect.minY), control: CGPoint(x: rect.midX, y: rect.maxY * 1.8 - CGFloat(i) * 40))
        }
        return p
    }
}

// MARK: - 右侧个人栏

struct ExercitareRail: View {
    var body: some View {
        ScrollView {
            ExercitareRailContent().padding(20)
        }
        .background(LinearGradient(colors: [Color(hex: 0xF6F7F5), Color(hex: 0xEEF0EE)], startPoint: .top, endPoint: .bottom))
        .overlay(alignment: .leading) { Rectangle().fill(Color(hex: 0xE1E2E6)).frame(width: 1) }
    }
}

struct ExercitareRailContent: View {
    @EnvironmentObject private var s: ExercitareStore

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                ExercitareAvatar(size: 104, border: 8).offset(y: -52).padding(.bottom, -52)
                Text(verbatim: s.user.name).font(ExercitareTheme.font(18, .semibold)).padding(.top, 8)
                Text(verbatim: "\(s.user.grade) · \(s.user.track) · \(s.user.book)").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub)
                HStack(alignment: .center, spacing: 0) {
                    ForEach(Array(s.weakKPs.prefix(3).enumerated()), id: \.element.id) { i, k in
                        Button { s.openKP(k.id) } label: {
                            VStack(spacing: 2) {
                                ExercitareRing(value: k.mastery, color: [ExercitareTheme.cyan, ExercitareTheme.blue, Color(hex: 0xF5B83D)][i], size: i == 1 ? 66 : 54)
                                Text(verbatim: k.name).font(ExercitareTheme.font(11.5, .medium)).lineLimit(1)
                                Text(verbatim: k.status.label).font(ExercitareTheme.font(10.5)).foregroundStyle(ExercitareTheme.sub)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                        .help("查看「\(k.name)」")
                    }
                }
                .padding(.top, 16)
            }
            .padding(.horizontal, 12).padding(.bottom, 18)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(.white))
            .padding(.top, 52)

            HStack {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: "今日安排").font(ExercitareTheme.font(15.5, .semibold))
                    Text(verbatim: "\(ExercitareDate.md(0)) · \(ExercitareDate.weekday(Date()))").font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
                }
                Spacer()
                ExercitareIconButton(symbol: "calendar", label: "打开学习计划", size: 34, bordered: true) { s.go(.plan) }
            }
            .padding(.top, 24).padding(.bottom, 16)
            ExercitareTimeline(events: s.events(on: 0))
        }
    }
}

struct ExercitareTimeline: View {
    @EnvironmentObject private var s: ExercitareStore
    let events: [ExercitareEvent]

    var body: some View {
        if events.isEmpty {
            Text(verbatim: "今天还没有安排。").font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.sub).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            let h0 = (events.map { ExercitareDate.minutes($0.start) }.min() ?? 0) / 60
            let h1 = Int(ceil(Double(events.map { ExercitareDate.minutes($0.end) }.max() ?? 0) / 60))
            let unit: CGFloat = 64
            ZStack(alignment: .topLeading) {
                ForEach(h0...max(h0, h1), id: \.self) { h in
                    HStack(spacing: 8) {
                        Text(verbatim: "\(h):00").font(ExercitareTheme.font(10.5)).foregroundStyle(ExercitareTheme.sub).frame(width: 38, alignment: .leading)
                        Rectangle().fill(Color(hex: 0xDFE1E5)).frame(height: 1)
                    }
                    .offset(y: CGFloat(h - h0) * unit - 7)
                }
                ForEach(events) { e in
                    let top = CGFloat(ExercitareDate.minutes(e.start) - h0 * 60) / 60 * unit
                    let height = max(34, CGFloat(ExercitareDate.minutes(e.end) - ExercitareDate.minutes(e.start)) / 60 * unit - 4)
                    Button { s.openEvent(e) } label: {
                        HStack(spacing: 8) {
                            Capsule().fill(e.type.accent).frame(width: 3).padding(.vertical, 7)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: e.title).font(ExercitareTheme.font(11.5, .semibold)).lineLimit(1)
                                Text(verbatim: "\(e.start)–\(e.end)" + (e.done ? " · 已完成" : "")).font(ExercitareTheme.font(10.5)).foregroundStyle(Color(hex: 0x4B4F5B))
                            }
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(ExercitareTheme.ink)
                        .padding(.horizontal, 8)
                        .frame(height: height)
                        .frame(maxWidth: .infinity)
                        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(e.type.fill))
                        .opacity(e.done ? 0.55 : 1)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 46)
                    .offset(y: top + 2)
                }
            }
            .frame(height: CGFloat(max(h0, h1) - h0) * unit + 16, alignment: .topLeading)
        }
    }
}
