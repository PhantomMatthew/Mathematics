import SwiftUI

// MARK: - 班级与家庭

struct ZYGroupsPage: View {
    @EnvironmentObject private var s: ZYStore

    var body: some View {
        ZYFit {
            VStack(alignment: .leading, spacing: 12) {
                ZYSegmented(items: [(ZYGroupsTab.classes, "班级作业"), (.family, "家庭"), (.teach, "我教的班级")], selection: Binding(
                    get: { s.groupsTab }, set: { s.groupsTab = $0; s.codesShown = false; s.teachStudent = nil }))
                switch s.groupsTab {
                case .classes: ZYClassesView()
                case .family: ZYFamilyView()
                case .teach: ZYTeachView()
                }
            }
        }
    }
}

struct ZYClassesView: View {
    @EnvironmentObject private var s: ZYStore
    @Environment(\.zyCompact) private var compact
    @State private var code = ""
    @State private var showAssignments = false

    var body: some View {
        if compact {
            VStack(spacing: 10) {
                HStack {
                    Button { showAssignments = true } label: { Label("班级与作业", systemImage: "list.bullet") }.buttonStyle(.zy(.normal, small: true))
                    Spacer()
                }
                ZYPane { detail }
            }
            .sheet(isPresented: $showAssignments) {
                assignmentList.padding(12).presentationDetents([.medium, .large])
            }
            .onChange(of: s.selectedAssignment) { _ in showAssignments = false }
        } else {
            HStack(alignment: .top, spacing: 16) {
                assignmentList.frame(width: 330)
                ZYPane { detail }
            }
        }
    }

    private var assignmentList: some View {
        ZYPane {
            VStack(alignment: .leading, spacing: 10) {
                if s.classes.isEmpty { Text(verbatim: "还没有加入班级。").foregroundStyle(ZY.sub) }
                ForEach(s.classes) { c in
                    HStack(spacing: 12) {
                        Image(systemName: "person.2").foregroundStyle(ZY.blueDark).frame(width: 40, height: 40).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ZY.blueSoft))
                        VStack(alignment: .leading, spacing: 0) { Text(verbatim: c.name).font(ZY.font(14, .semibold)); Text(verbatim: c.teacher + (c.count > 0 ? " · \(c.count) 人" : "")).font(ZY.font(12.5)).foregroundStyle(ZY.sub) }
                        Spacer()
                        Button("退出") {
                            s.confirm("退出班级？", "退出后不再收到这个班级的作业，已提交的作业不受影响。", label: "退出班级") { s.leaveClass(c.id) }
                        }.buttonStyle(.plain).font(ZY.font(12.5, .semibold)).foregroundStyle(ZY.blueDark)
                    }
                    .padding(12).background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(ZY.field))
                }
                HStack(spacing: 10) {
                    TextField("输入 6 位班级码", text: $code).zyField().onSubmit(join).accessibilityLabel("班级码")
                    Button("加入", action: join).buttonStyle(.zy)
                }
                Text(verbatim: "演示：任意 6 位字母或数字都可以加入一个示例班级。").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
                Text(verbatim: "作业").font(ZY.font(12.5, .semibold)).foregroundStyle(ZY.sub).padding(.top, 8)
                if s.assignments.isEmpty { Text(verbatim: "暂时没有作业。").font(ZY.font(12.5)).foregroundStyle(ZY.sub) }
                ForEach(s.assignments) { a in
                    Button { s.selectedAssignment = a.id } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack { Text(verbatim: a.title).font(ZY.font(14, .semibold)); Spacer(); ZYChip(text: a.state.label, tone: a.state.tone) }
                            Text(verbatim: "截止 \(a.due)").font(ZY.font(13)).foregroundStyle(ZY.sub)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(a.id == s.selectedAssignment ? ZY.blueSoft : .clear)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func join() {
        if s.joinClass(code: code) { code = ""; s.toast("已加入班级") } else { s.toast("班级码是 6 位字母或数字") }
    }

    @ViewBuilder
    private var detail: some View {
        if let a = s.assignments.first(where: { $0.id == s.selectedAssignment }) {
            VStack(alignment: .leading, spacing: 10) {
                HStack { Text(verbatim: a.title).font(ZY.font(20, .semibold)); Spacer(); ZYChip(text: a.state.label, tone: a.state.tone) }
                Text(verbatim: "截止：\(a.due)").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
                if a.state == .todo {
                    ForEach(Array(a.questions.enumerated()), id: \.offset) { n, qid in
                        let q = s.question(qid)
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .top, spacing: 4) { Text(verbatim: "\(n + 1).").font(ZY.font(15, .bold)); ZYMathText(q.stem, size: 15) }
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                                ForEach(Array(ZYStore.optionOrders[n % 3].enumerated()), id: \.offset) { j, oi in
                                    let on = s.assignPicks["\(a.id)|\(qid)"] == oi
                                    Button { s.assignPicks["\(a.id)|\(qid)"] = oi } label: {
                                        HStack(spacing: 12) {
                                            Text(verbatim: String("ABCD".map { $0 }[j])).font(ZY.font(12.5, .semibold)).foregroundStyle(on ? .white : ZY.sub).frame(width: 28, height: 28).background(Circle().fill(on ? ZY.blue : .white))
                                            ZYMathText(q.options[oi], size: 15)
                                        }
                                        .padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
                                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(on ? ZY.blueSoft : ZY.field))
                                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(on ? ZY.blue : .clear, lineWidth: 1.5)).contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                                }
                            }
                        }
                        .padding(.top, 10).overlay(alignment: .top) { Rectangle().fill(ZY.line).frame(height: 1) }
                    }
                    let all = a.questions.allSatisfy { s.assignPicks["\(a.id)|\($0)"] != nil }
                    HStack { Text(verbatim: all ? "已全部作答" : "还有题目没有作答").font(ZY.font(12.5)).foregroundStyle(ZY.sub); Spacer(); Button("提交作业") { s.submitAssignment(a.id) }.buttonStyle(.zy(.primary)).disabled(!all) }
                } else {
                    if let sc = a.score { ZYNoticeBox(title: a.state == .graded ? "老师评分" : "自动判分", tone: .green) { Text(verbatim: sc).font(ZY.font(16, .bold)) } }
                    if let n = a.note { ZYNoticeBox(title: "老师评语", tone: .yellow) { Text(verbatim: n) } } else { Text(verbatim: "已提交，等待老师批改。").foregroundStyle(ZY.sub) }
                }
            }
        } else {
            ZYEmpty(symbol: "doc", text: "选择一项作业查看详情").frame(minHeight: 300)
        }
    }
}

struct ZYFamilyView: View {
    @EnvironmentObject private var s: ZYStore

    var body: some View {
        ScrollView {
            ZYAdaptiveStack {
                VStack(spacing: 16) {
                    members
                    proposals
                }
                .frame(maxWidth: .infinity)
                VStack(spacing: 16) {
                    sharing
                    account
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.bottom, 12)
        }
    }

    private var members: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: "家庭成员").font(ZY.font(15.5, .semibold))
            if s.family.members.isEmpty { Text(verbatim: "还没有绑定家庭成员。").foregroundStyle(ZY.sub) }
            ForEach(s.family.members) { m in
                HStack(spacing: 12) {
                    Text(verbatim: String(m.name.prefix(1))).font(ZY.font(16, .semibold)).foregroundStyle(.white).frame(width: 40, height: 40).background(Circle().fill(LinearGradient(colors: [Color(hex: 0xFFB3CC), ZY.pink], startPoint: .top, endPoint: .bottom)))
                    VStack(alignment: .leading, spacing: 0) { Text(verbatim: m.name).font(ZY.font(14, .semibold)); Text(verbatim: "\(m.role) · \(m.since)").font(ZY.font(12.5)).foregroundStyle(ZY.sub) }
                    Spacer()
                    Button("解除绑定") { s.confirm("解除绑定？", "对方将立即无法查看你共享的任何学习数据。", label: "解除绑定") { s.unbind(m.id) } }.buttonStyle(.plain).font(ZY.font(12.5, .semibold)).foregroundStyle(ZY.blueDark)
                }
                .padding(12).background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(ZY.field))
            }
            Text(verbatim: "邀请家人").font(ZY.font(12.5, .semibold)).foregroundStyle(ZY.sub).padding(.top, 6)
            if s.family.code.isEmpty { Text(verbatim: "生成一次性邀请码，家人输入后需要你再确认一次。").font(ZY.font(12.5)).foregroundStyle(ZY.sub) }
            else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: s.family.code).font(.system(size: 30, weight: .semibold).monospacedDigit()).tracking(8).foregroundStyle(ZY.blueDark)
                    Text(verbatim: "10 分钟内有效。请家人在「家庭」里输入这组数字。（演示码，未真正生效）").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(ZY.blueSoft))
            }
            Button { s.generateInvite() } label: { Label(s.family.code.isEmpty ? "生成邀请码" : "重新生成邀请码", systemImage: "plus") }.buttonStyle(.zy)
        }
        .frame(maxWidth: .infinity, alignment: .leading).zyCard()
    }

    private var proposals: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: "家长的计划提议").font(ZY.font(15.5, .semibold))
            Text(verbatim: "提议只是建议，采纳、调整还是婉拒，都由你决定。").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
            if s.family.proposals.isEmpty { Text(verbatim: "暂时没有提议。").foregroundStyle(ZY.sub) }
            ForEach(s.family.proposals) { p in
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: p.text).font(ZY.font(14, .semibold))
                    Text(verbatim: "\(p.from) · 每天 \(p.minutes) 分钟 · " + (p.state == .new ? "等待你的决定" : p.state == .accepted ? "已采纳，已加入明天的计划" : "已婉拒")).font(ZY.font(12.5)).foregroundStyle(ZY.sub)
                    if p.state == .new {
                        HStack { Button("采纳") { s.acceptProposal(p.id) }.buttonStyle(.zy(.primary, small: true)); Button("调整") { s.modal = .adjust(p.id) }.buttonStyle(.zy(.normal, small: true)); Button("婉拒") { s.declineProposal(p.id) }.buttonStyle(.zy(.normal, small: true)) }
                    }
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(ZY.field))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).zyCard()
    }

    private var sharing: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "共享给家人的内容").font(ZY.font(15.5, .semibold))
            Text(verbatim: "由你本人决定。关闭后，家人立即看不到对应的数据。").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
            ForEach([("report", "学习报告", "每周的学习时长与掌握度"), ("mistakes", "错题本", "错题内容与复习进度"), ("focus", "专注记录", "每次专注的时长"), ("plan", "学习计划", "每天的任务和完成情况")], id: \.0) { k, t, d in
                HStack {
                    VStack(alignment: .leading, spacing: 0) { Text(verbatim: t).font(ZY.font(14, .semibold)); Text(verbatim: d).font(ZY.font(12.5)).foregroundStyle(ZY.sub) }
                    Spacer()
                    Toggle("", isOn: Binding(get: { s.family.share[k] ?? false }, set: { _ in s.toggleShare(k) })).toggleStyle(ZYSwitchStyle()).labelsHidden().accessibilityLabel("共享\(t)")
                }
                .padding(.vertical, 8).overlay(alignment: .top) { Rectangle().fill(ZY.line).frame(height: 1) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).zyCard()
    }

    private var account: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "独立学习账号").font(ZY.font(15.5, .semibold))
            VStack(alignment: .leading, spacing: 0) { Text(verbatim: s.family.username).font(ZY.font(14, .semibold)); Text(verbatim: "密码由你本人保管，家长不能查看或重置").font(ZY.font(12.5)).foregroundStyle(ZY.sub) }
                .padding(.vertical, 8)
            HStack {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: "恢复码").font(ZY.font(14, .semibold))
                    Text(verbatim: s.family.recoveryCodes.isEmpty ? "还没有恢复码。忘记密码后只能靠它找回账号" : "共 \(s.family.recoveryCodes.count) 个，忘记密码时用任意一个重置").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
                }
                Spacer()
                Button(s.family.recoveryCodes.isEmpty ? "生成恢复码" : "重新生成") { s.generateRecoveryCodes() }.buttonStyle(.zy(.normal, small: true))
            }
            .padding(.vertical, 8).overlay(alignment: .top) { Rectangle().fill(ZY.line).frame(height: 1) }
            if s.codesShown, !s.family.recoveryCodes.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(s.family.recoveryCodes, id: \.self) { c in Text(verbatim: c).font(.system(size: 13, weight: .semibold, design: .monospaced)).padding(.vertical, 7).frame(maxWidth: .infinity).background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ZY.field)).textSelection(.enabled) }
                }
                Text(verbatim: "请现在抄写或截图保存，离开这一页后不再显示。重新生成会让旧的恢复码全部失效。（演示码）").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).zyCard()
    }
}

struct ZYTeachView: View {
    @EnvironmentObject private var s: ZYStore
    @Environment(\.zyCompact) private var compact
    @State private var score = ""
    @State private var note = ""
    @State private var showAssignments = false

    var body: some View {
        let a = s.teaching.first { $0.id == s.teachSelected } ?? s.teaching.first
        if compact {
            VStack(spacing: 10) {
                HStack {
                    Button { showAssignments = true } label: { Label("作业列表", systemImage: "list.bullet") }.buttonStyle(.zy(.normal, small: true))
                    Spacer()
                    Button { s.modal = .assign } label: { Label("布置作业", systemImage: "plus") }.buttonStyle(.zy(.primary, small: true))
                }
                ZYPane { if let a { detail(a) } else { ZYEmpty(symbol: "doc", text: "还没有布置作业").frame(minHeight: 300) } }
            }
            .sheet(isPresented: $showAssignments) {
                assignmentList(current: a).padding(12).presentationDetents([.medium, .large])
            }
            .onChange(of: s.teachSelected) { _ in showAssignments = false }
        } else {
            HStack(alignment: .top, spacing: 16) {
                assignmentList(current: a).frame(width: 330)
                ZYPane { if let a { detail(a) } else { ZYEmpty(symbol: "doc", text: "还没有布置作业").frame(minHeight: 300) } }
            }
        }
    }

    private func assignmentList(current a: ZYTeachAssignment?) -> some View {
        ZYPane {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: "person.2").foregroundStyle(ZY.blueDark).frame(width: 40, height: 40).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ZY.blueSoft))
                    VStack(alignment: .leading, spacing: 0) { Text(verbatim: "高一（2）班 · 数学").font(ZY.font(14, .semibold)); Text(verbatim: "我是任课老师 · 5 名学生").font(ZY.font(12.5)).foregroundStyle(ZY.sub) }
                }
                .padding(12).background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(ZY.field))
                HStack { Text(verbatim: "我布置的作业").font(ZY.font(12.5, .semibold)).foregroundStyle(ZY.sub); Spacer(); Button { s.modal = .assign } label: { Label("布置作业", systemImage: "plus") }.buttonStyle(.zy(.primary, small: true)) }.padding(.top, 6)
                ForEach(s.teaching) { t in
                    Button { s.teachSelected = t.id; s.teachStudent = nil } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: t.title).font(ZY.font(14, .semibold))
                            Text(verbatim: "截止 \(t.due) · 已交 \(t.subs.filter { $0.state != .todo }.count) / \(t.subs.count)").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(t.id == a?.id ? ZY.blueSoft : .clear)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Text(verbatim: "演示教师视角，学生和作答都是示例数据。").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
            }
        }
    }

    private func detail(_ a: ZYTeachAssignment) -> some View {
        let todo = a.subs.filter { $0.state == .todo }.count
        let okCount: (ZYTeachSub) -> Int = { sub in a.questions.indices.filter { sub.picks.indices.contains($0) && sub.picks[$0] == 0 }.count }
        return VStack(alignment: .leading, spacing: 10) {
            HStack { Text(verbatim: a.title).font(ZY.font(20, .semibold)); Spacer(); Button(a.reminded ? "已催交" : "催交 \(todo) 人") { s.teachRemind(a.id) }.buttonStyle(.zy(.normal, small: true)).disabled(todo == 0 || a.reminded) }
            Text(verbatim: "截止 \(a.due) · \(a.questions.count) 题").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
            ForEach(Array(a.subs.enumerated()), id: \.offset) { i, sub in
                Button { s.teachStudent = i; score = sub.score ?? "\(okCount(sub)) / \(a.questions.count)"; note = sub.note ?? "" } label: {
                    HStack(spacing: 12) {
                        Text(verbatim: String(sub.name.prefix(1))).font(ZY.font(15, .semibold)).foregroundStyle(.white).frame(width: 40, height: 40).background(Circle().fill(LinearGradient(colors: [Color(hex: 0xFFB3CC), ZY.pink], startPoint: .top, endPoint: .bottom)))
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: sub.name).font(ZY.font(14, .semibold))
                            Text(verbatim: sub.state == .todo ? "还没有提交" : "自动判分 \(okCount(sub)) / \(a.questions.count)" + (sub.score.map { " · 评分 \($0)" } ?? "")).font(ZY.font(12.5)).foregroundStyle(ZY.sub)
                        }
                        Spacer()
                        ZYChip(text: sub.state == .todo ? "未提交" : sub.state == .submitted ? "待批改" : "已批改", tone: sub.state == .todo ? .pink : sub.state == .submitted ? .yellow : .green)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(s.teachStudent == i ? ZY.blueSoft : ZY.field)).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(sub.state == .todo)
            }
            if let i = s.teachStudent, a.subs.indices.contains(i), a.subs[i].state != .todo {
                let sub = a.subs[i]
                Text(verbatim: "\(sub.name) 的作答").font(ZY.font(12.5, .semibold)).foregroundStyle(ZY.sub).padding(.top, 10)
                ForEach(Array(a.questions.enumerated()), id: \.offset) { j, qid in
                    let q = s.question(qid), good = sub.picks.indices.contains(j) && sub.picks[j] == 0
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top, spacing: 4) { Text(verbatim: "\(j + 1).").font(ZY.font(15, .bold)); ZYMathText(q.stem, size: 15) }
                        HStack(spacing: 8) {
                            ZYChip(text: good ? "答对" : "答错", tone: good ? .green : .pink)
                            Text(verbatim: "学生的答案：").font(ZY.font(13))
                            if sub.picks.indices.contains(j) { ZYMathText(q.options[sub.picks[j]], size: 14).fixedSize() }
                            if !good { Text(verbatim: "正确答案：").font(ZY.font(13)).foregroundStyle(ZY.sub); ZYMathText(q.options[0], size: 14, color: ZY.sub).fixedSize() }
                        }
                    }
                    .padding(.top, 8).overlay(alignment: .top) { Rectangle().fill(ZY.line).frame(height: 1) }
                }
                HStack(spacing: 12) {
                    ZYLabeled(title: "评分") { TextField("", text: $score).zyField() }.frame(width: 160)
                    ZYLabeled(title: "评语") { TextField("写给学生的话", text: $note).zyField().onSubmit { grade(a, i) } }
                }
                HStack { Spacer(); Button(sub.state == .graded ? "更新批改" : "完成批改") { grade(a, i) }.buttonStyle(.zy(.primary)) }
            } else {
                Text(verbatim: "选择一位已提交的学生，查看作答并批改。").font(ZY.font(12.5)).foregroundStyle(ZY.sub).padding(.top, 8)
            }
        }
    }

    private func grade(_ a: ZYTeachAssignment, _ i: Int) {
        if !s.teachGrade(assignment: a.id, student: i, score: score, note: note) { s.toast("请填写评分") }
    }
}
