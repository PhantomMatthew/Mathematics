import ExercitareClientCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// 班级（在线功能，不属于 sync SSOT）。所有用户：加入班级 / 我的班级 / 我的作业；
/// 教师与组织管理员额外获得：创建组织与班级、邀请码、成员、统计、作业。
@MainActor
final class ClassesViewModel: ObservableObject {
    @Published private(set) var orgs: [Org] = []
    @Published private(set) var classes: [SchoolClass] = []
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?
    @Published var join = JoinInviteState()
    @Published var joinMessage: String?
    @Published var isJoinBusy = false
    private let service: OrgService

    init(service: OrgService) { self.service = service }

    var roles: ClassesRoleSummary { ClassesRoleSummary(orgs: orgs, classes: classes) }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            async let c = service.listMyClasses()
            async let o = service.listMyOrgs()
            classes = try await c
            orgs = try await o
            errorMessage = nil
        } catch {
            errorMessage = OrgErrorMessages.message(for: error)
        }
    }

    func previewInvite() async {
        guard join.canPreview else { return }
        isJoinBusy = true
        defer { isJoinBusy = false }
        do {
            join.preview = try await service.previewInvite(code: join.normalizedCode)
            joinMessage = nil
        } catch {
            join.preview = nil
            joinMessage = OrgErrorMessages.message(for: error, context: .invite)
        }
    }

    func joinClass() async {
        guard join.canJoin else { return }
        isJoinBusy = true
        defer { isJoinBusy = false }
        do {
            let result = try await service.joinInvite(code: join.normalizedCode, consent: join.consentToSend)
            if let classID = result.classID, join.consentToSend == true {
                ConsentCache().set(true, classID: classID)
            }
            join = JoinInviteState()
            joinMessage = "加入成功"
            await load()
        } catch {
            joinMessage = OrgErrorMessages.message(for: error, context: .invite)
        }
    }

    func createOrg(name: String) async -> Bool {
        do {
            _ = try await service.createOrg(name: name, orgType: nil)
            await load()
            return true
        } catch {
            errorMessage = OrgErrorMessages.message(for: error)
            return false
        }
    }

    func createClass(orgID: String, name: String, grade: Int?) async -> Bool {
        do {
            _ = try await service.createClass(orgID: orgID, name: name, grade: grade, subjectID: nil)
            await load()
            return true
        } catch {
            errorMessage = OrgErrorMessages.message(for: error)
            return false
        }
    }
}

struct ClassesView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var vm: ClassesViewModel?
    let route: PushRoute?

    init(route: PushRoute? = nil) { self.route = route }

    var body: some View {
        Group {
            if let vm {
                ClassesContent(vm: vm, route: route)
            } else {
                ProgressView()
            }
        }
        .navigationTitle("班级")
        .task {
            if vm == nil {
                let model = ClassesViewModel(service: env.org)
                vm = model
                await model.load()
            }
        }
    }
}

private struct ClassesContent: View {
    @ObservedObject var vm: ClassesViewModel
    let route: PushRoute?
    @State private var openAssignmentID: String?
    @State private var routeHandled = false
    @State private var showCreateOrg = false
    @State private var newOrgName = ""
    @State private var classOrg: Org?
    @State private var newClassName = ""
    @State private var newClassGrade = ""

    var body: some View {
        Form {
            if let message = vm.errorMessage {
                Section { Text(message).foregroundStyle(.red) }
            }
            joinSection
            Section("我的班级") {
                if vm.classes.isEmpty {
                    Text(vm.isLoading ? "加载中…" : "尚未加入任何班级").foregroundStyle(.secondary)
                }
                ForEach(vm.classes) { cls in
                    NavigationLink {
                        ClassDetailView(cls: cls, orgs: vm.orgs) { Task { await vm.load() } }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(cls.name)
                            Text("\(cls.orgName) · \(OrgRole.displayName(cls.myRole))" + (ClassesRoleSummary.isArchived(cls, orgs: vm.orgs) ? " · 已归档" : ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section {
                NavigationLink("我的作业") { MyAssignmentsView() }
            }
            if vm.roles.isStaff || vm.orgs.isEmpty {
                teacherSection
            }
        }
        .refreshable { await vm.load() }
        // 推送深链：教师作业汇总直达作业详情；其余（含目标缺失）停留在班级列表
        .navigationDestination(isPresented: Binding(
            get: { openAssignmentID != nil },
            set: { if !$0 { openAssignmentID = nil } }
        )) {
            if let id = openAssignmentID { AssignmentDetailView(assignmentID: id) }
        }
        .onAppear {
            guard !routeHandled, case .classAssignment(_, let assignmentID)? = route else { return }
            routeHandled = true
            openAssignmentID = assignmentID
        }
        .alert("创建组织", isPresented: $showCreateOrg) {
            TextField("组织/学校名称", text: $newOrgName)
            Button("创建") {
                let name = newOrgName.trimmingCharacters(in: .whitespaces)
                Task { if !name.isEmpty { _ = await vm.createOrg(name: name) } }
            }
            Button("取消", role: .cancel) {}
        }
        .alert("创建班级", isPresented: Binding(get: { classOrg != nil }, set: { if !$0 { classOrg = nil } })) {
            TextField("班级名称", text: $newClassName)
            TextField("年级（可选，数字）", text: $newClassGrade)
            Button("创建") {
                let name = newClassName.trimmingCharacters(in: .whitespaces)
                if let org = classOrg, !name.isEmpty {
                    let grade = Int(newClassGrade)
                    Task { _ = await vm.createClass(orgID: org.id, name: name, grade: grade) }
                }
                newClassName = ""; newClassGrade = ""
            }
            Button("取消", role: .cancel) {}
        }
    }

    private var joinSection: some View {
        Section("加入班级") {
            TextField("输入邀请码", text: $vm.join.code)
                .autocorrectionDisabledCompat()
                .onChange(of: vm.join.code) { _ in vm.join.codeChanged() }
            if let preview = vm.join.preview {
                VStack(alignment: .leading, spacing: 4) {
                    Text(preview.title).font(.headline)
                    Text("身份：\(OrgRole.displayName(preview.role))")
                    if !preview.teacherNicknames.isEmpty {
                        Text("教师：\(preview.teacherNicknames.joined(separator: "、"))")
                    }
                    if preview.requiresConsent, !preview.sharedWithTeacher.isEmpty {
                        Text("教师可见：\(preview.sharedWithTeacher.joined(separator: "、"))（仅汇总数据）")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if preview.requiresConsent {
                    Toggle("同意向教师共享我的学习统计", isOn: $vm.join.consent)
                }
                if let reason = vm.join.blockedReason {
                    Text(reason).font(.footnote).foregroundStyle(.orange)
                }
                Button("加入班级") { Task { await vm.joinClass() } }
                    .disabled(!vm.join.canJoin || vm.isJoinBusy)
            } else {
                Button("查看邀请信息") { Task { await vm.previewInvite() } }
                    .disabled(!vm.join.canPreview || vm.isJoinBusy)
            }
            if let message = vm.joinMessage {
                Text(message).font(.footnote).foregroundStyle(message == "加入成功" ? .green : .red)
            }
        }
    }

    private var teacherSection: some View {
        Section("教师/管理员") {
            Button("创建组织（学校/机构）") { showCreateOrg = true }
            ForEach(vm.orgs.filter(\.isAdmin)) { org in
                Button(org.archived ? "「\(org.name)」（已归档，只读）" : "在「\(org.name)」创建班级") { classOrg = org }
                    .disabled(org.archived)
            }
        }
    }
}

extension View {
    /// 邀请码输入：关闭自动大写/纠错（iOS 与 macOS 共用）
    @ViewBuilder
    fileprivate func autocorrectionDisabledCompat() -> some View {
        #if os(iOS)
        self.textInputAutocapitalization(.characters).autocorrectionDisabled()
        #else
        self.autocorrectionDisabled()
        #endif
    }
}

func copyToPasteboard(_ text: String) {
    #if canImport(UIKit)
    UIPasteboard.general.string = text
    #elseif canImport(AppKit)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #endif
}

// MARK: - 班级详情

@MainActor
final class ClassDetailViewModel: ObservableObject {
    @Published var members: [OrgMember] = []
    @Published var invites: [Invite] = []
    @Published var stats: ClassStats?
    @Published var assignments: [Assignment] = []
    @Published var shareDetail: Bool
    @Published var errorMessage: String?
    @Published var infoMessage: String?
    let cls: SchoolClass
    let canManage: Bool
    let canInviteTeacher: Bool
    let isArchived: Bool
    private let service: OrgService
    private let consent = ConsentCache()

    init(cls: SchoolClass, orgs: [Org], service: OrgService) {
        self.cls = cls
        isArchived = ClassesRoleSummary.isArchived(cls, orgs: orgs)
        self.service = service
        canManage = ClassesRoleSummary.canManage(cls, orgs: orgs)
        canInviteTeacher = ClassesRoleSummary.canInviteTeacher(cls, orgs: orgs)
        shareDetail = ConsentResolver.initialShare(for: cls, cache: ConsentCache())
    }

    func load() async {
        // 学生无权读成员列表：不请求，避免进入错误态；共享状态来自 Class 对象
        guard canManage else { return }
        do {
            members = try await service.listClassMembers(classID: cls.id, role: nil)
            invites = try await service.listClassInvites(classID: cls.id)
            assignments = try await service.listAssignments(classID: cls.id)
            stats = try await service.getClassStats(classID: cls.id, days: nil, subjectID: nil, top: nil)
            errorMessage = nil
        } catch {
            errorMessage = OrgErrorMessages.message(for: error)
        }
    }

    func setShare(_ value: Bool) async {
        do {
            let member = try await service.setMistakeDetailConsent(classID: cls.id, share: value)
            shareDetail = member.shareMistakeDetail
            consent.set(shareDetail, classID: cls.id)
            errorMessage = nil
        } catch {
            errorMessage = OrgErrorMessages.message(for: error)
        }
    }

    func leave() async -> Bool {
        do {
            try await service.leaveClass(id: cls.id)
            consent.clear(classID: cls.id)
            return true
        } catch {
            errorMessage = OrgErrorMessages.message(for: error)
            return false
        }
    }

    func removeMember(_ member: OrgMember) async {
        do {
            try await service.removeClassMember(classID: cls.id, userID: member.userID)
            members.removeAll { $0.userID == member.userID }
        } catch {
            errorMessage = OrgErrorMessages.message(for: error)
        }
    }

    func createInvite(role: String) async {
        do {
            let invite = try await service.createClassInvite(classID: cls.id, role: role, maxUses: nil, expiresInHours: nil)
            invites.insert(invite, at: 0)
            infoMessage = "邀请码 \(invite.code) 已生成"
        } catch {
            errorMessage = OrgErrorMessages.message(for: error)
        }
    }

    func revoke(_ invite: Invite) async {
        do {
            let updated = try await service.revokeInvite(id: invite.id)
            if let index = invites.firstIndex(where: { $0.id == invite.id }) { invites[index] = updated }
        } catch {
            errorMessage = OrgErrorMessages.message(for: error)
        }
    }
}

struct ClassDetailView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let cls: SchoolClass
    let orgs: [Org]
    let onChanged: () -> Void
    @State private var vm: ClassDetailViewModel?

    init(cls: SchoolClass, orgs: [Org], onChanged: @escaping () -> Void) {
        self.cls = cls
        self.orgs = orgs
        self.onChanged = onChanged
    }

    var body: some View {
        Group {
            if let vm {
                ClassDetailContent(vm: vm) {
                    onChanged()
                    dismiss()
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle(cls.name)
        .task {
            if vm == nil {
                let model = ClassDetailViewModel(cls: cls, orgs: orgs, service: env.org)
                vm = model
                await model.load()
            }
        }
    }
}

private struct ClassDetailContent: View {
    @ObservedObject var vm: ClassDetailViewModel
    let onLeft: () -> Void
    @State private var showLeave = false

    var body: some View {
        Form {
            if let message = vm.errorMessage {
                Section { Text(message).foregroundStyle(.red) }
            }
            if let info = vm.infoMessage {
                Section { Text(info).foregroundStyle(.green) }
            }
            Section("我的设置") {
                Toggle("向教师共享错题明细", isOn: Binding(
                    get: { vm.shareDetail },
                    set: { value in Task { await vm.setShare(value) } }
                ))
                Text(vm.cls.allowMistakeDetail
                     ? "开启后，教师可查看你在该班级的错题明细；默认仅教师看到汇总统计。"
                     : "该班级未开放错题明细查看，教师仅能看到汇总统计。")
                    .font(.footnote).foregroundStyle(.secondary)
                if vm.cls.isStudent {
                    Button("退出班级", role: .destructive) { showLeave = true }
                }
            }
            if vm.isArchived {
                Section { Label("该组织已归档（只读），不能新建邀请码或班级", systemImage: "archivebox").foregroundStyle(.orange) }
            }
            if vm.canManage {
                staffSections
            }
        }
        .refreshable { await vm.load() }
        .confirmationDialog("确定退出该班级？", isPresented: $showLeave, titleVisibility: .visible) {
            Button("退出班级", role: .destructive) {
                Task { if await vm.leave() { onLeft() } }
            }
            Button("取消", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var staffSections: some View {
        if let stats = vm.stats {
            Section("班级统计（仅汇总）") {
                if let notice = stats.suppressedNotice {
                    Label(notice, systemImage: "lock.shield").foregroundStyle(.orange)
                }
                if let notice = stats.antiDifferencingNotice {
                    Label(notice, systemImage: "clock.arrow.circlepath")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                LabeledContent("学生数", value: "\(stats.studentCount)")
                LabeledContent("错题总数", value: "\(stats.totalMistakes)")
                LabeledContent("未掌握", value: "\(stats.unmasteredMistakes)")
                if !stats.suppressed {
                    LabeledContent("复习完成率", value: stats.participationText)
                }
                LabeledContent("逾期复习", value: "\(stats.overdueReviews)")
                if !stats.weakKps.isEmpty {
                    Text("薄弱知识点").font(.subheadline.bold())
                    ForEach(stats.weakKps) { kp in
                        HStack {
                            Text(kp.kpName)
                            Spacer()
                            Text("\(kp.studentsAffected) 人 · \(kp.mistakeCount) 题")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        Section("邀请码") {
            Button("生成学生邀请码") { Task { await vm.createInvite(role: OrgRole.student) } }
                .disabled(vm.isArchived)
            if vm.canInviteTeacher {
                Button("生成教师邀请码") { Task { await vm.createInvite(role: OrgRole.teacher) } }
                    .disabled(vm.isArchived)
            }
            ForEach(vm.invites) { invite in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(invite.code).font(.system(.body, design: .monospaced))
                        Text("\(OrgRole.displayName(invite.role)) · \(invite.status) · 已用 \(invite.useCount)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("复制") { copyToPasteboard(invite.code) }.buttonStyle(.borderless)
                    if invite.isActive {
                        Button("撤销", role: .destructive) { Task { await vm.revoke(invite) } }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
        Section("成员（\(vm.members.count)）") {
            ForEach(vm.members) { member in
                HStack {
                    Text(member.displayName)
                    Spacer()
                    Text(OrgRole.displayName(member.role)).font(.caption).foregroundStyle(.secondary)
                }
                .swipeActions {
                    Button("移除", role: .destructive) { Task { await vm.removeMember(member) } }
                }
            }
        }
        Section("作业") {
            NavigationLink("布置作业") {
                CreateAssignmentView(classID: vm.cls.id) { Task { await vm.load() } }
            }
            ForEach(vm.assignments) { assignment in
                NavigationLink {
                    AssignmentDetailView(assignmentID: assignment.id)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(assignment.title)
                        if assignment.withdrawn {
                            Text("已撤回").font(.caption).foregroundStyle(.orange)
                        } else if let progress = assignment.progress {
                            Text("完成 \(progress.finished)/\(progress.total)" + (progress.failed > 0 ? " · 失败 \(progress.failed)" : ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 作业

struct CreateAssignmentView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let classID: String
    let onCreated: () -> Void
    @State private var title = ""
    @State private var points: [KnowledgePoint] = []
    @State private var kpID: Int64?
    @State private var perMistake = 2
    @State private var hasDue = false
    @State private var dueAt = Date().addingTimeInterval(86_400 * 3)
    @State private var offsets: [Int] = ReminderOffsets.default
    @State private var isBusy = false
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section("知识点") {
                if points.isEmpty {
                    Text("本地知识目录为空，请先同步知识目录").foregroundStyle(.secondary)
                } else {
                    Picker("知识点", selection: $kpID) {
                        Text("请选择").tag(Int64?.none)
                        ForEach(points) { Text($0.name).tag(Int64?.some($0.id)) }
                    }
                }
            }
            Section("作业") {
                TextField("标题（可选，默认取知识点名）", text: $title)
                Stepper("每道错题出 \(perMistake) 题", value: $perMistake, in: 1...5)
            }
            Section("截止与提醒") {
                Toggle("设置截止时间", isOn: $hasDue)
                if hasDue {
                    DatePicker("截止", selection: $dueAt, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                }
                ReminderOffsetsEditor(offsets: $offsets).disabled(!hasDue)
                if !hasDue {
                    Text("未设置截止时间时无法设置提醒").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let errorMessage {
                Section { Text(errorMessage).foregroundStyle(.red) }
            }
            Section {
                Button(isBusy ? "派发中…" : "布置给全班") { Task { await submit() } }
                    .disabled(kpID == nil || isBusy)
            }
        }
        .navigationTitle("布置作业")
        .task {
            func flatten(_ nodes: [KnowledgeNode]) -> [KnowledgePoint] {
                nodes.flatMap { [$0.point] + flatten($0.children) }
            }
            points = ((try? await env.knowledge.forest()) ?? []).flatMap { flatten($0.roots) }
        }
    }

    private func submit() async {
        guard let kpID else { return }
        isBusy = true
        defer { isBusy = false }
        let name = points.first { $0.id == kpID }?.name ?? ""
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        let due: Date? = hasDue ? dueAt : nil
        if let message = AssignmentDue.validate(due) {
            errorMessage = message
            return
        }
        do {
            _ = try await env.org.createAssignment(
                classID: classID,
                CreateAssignmentRequest(title: trimmed.isEmpty ? name : trimmed, kpID: kpID, perMistake: perMistake,
                                        dueAt: due, reminderOffsetsHours: ReminderOffsets.payload(offsets, dueAt: due)))
            onCreated()
            dismiss()
        } catch {
            errorMessage = OrgErrorMessages.message(for: error)
        }
    }
}

struct AssignmentDetailView: View {
    @EnvironmentObject private var env: AppEnvironment
    let assignmentID: String
    @State private var assignment: Assignment?
    @State private var errorMessage: String?
    @State private var isBusy = false
    @State private var showWithdraw = false
    @State private var showNudge = false
    @State private var showEdit = false
    @State private var notice: String?

    var body: some View {
        Form {
            if let errorMessage {
                Section { Text(errorMessage).foregroundStyle(.red) }
            }
            if let notice {
                Section { Text(notice).foregroundStyle(.green) }
            }
            if let assignment {
                Section {
                    Text(assignment.title).font(.headline)
                    if assignment.withdrawn {
                        Label("已撤回", systemImage: "arrow.uturn.backward.circle").foregroundStyle(.orange)
                    }
                    if !assignment.kpName.isEmpty { Text("知识点：\(assignment.kpName)") }
                    if assignment.kind == "bank_paper" {
                        Text("题库试卷：\(assignment.bankPaperTitle)（修订 \(assignment.bankPaperRevision)）")
                    }
                    if let due = assignment.dueAt {
                        Text("截止：\(due.formatted(date: .abbreviated, time: .shortened))")
                    }
                    if assignment.reminderOffsetsHours != nil {
                        Text("提醒：\(ReminderOffsets.summary(assignment.reminderOffsetsHours))")
                    }
                    if let progress = assignment.progress {
                        Text("完成 \(progress.finished)/\(progress.total) · 进行中 \(progress.inProgress) · 失败 \(progress.failed)")
                        if progress.scored > 0 {
                            Text(String(format: "平均分 %.0f", progress.avgScore))
                        }
                    }
                }
                Section("学生") {
                    ForEach(assignment.students) { student in
                        HStack {
                            Text(student.nickname.isEmpty ? "未命名" : student.nickname)
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(AssignmentPresentation.statusText(student, withdrawn: assignment.withdrawn)).font(.caption)
                                if let score = AssignmentPresentation.scoreText(student) {
                                    Text(score).font(.caption.bold())
                                }
                                if assignment.answerReviewEnabled && student.answerShared,
                                   let userID = student.userID, let notebook = env.notebook {
                                    NavigationLink("查看并评分") {
                                        AssignmentAnswerReviewView(
                                            client: CompetitionClient(service: notebook), assignmentID: assignment.id,
                                            studentID: userID, studentName: student.nickname.isEmpty ? "学生" : student.nickname
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
                if !assignment.withdrawn {
                    Section {
                        if assignment.failedCount > 0 {
                            Button(isBusy ? "处理中…" : "重新派发失败项") { Task { await redispatch() } }
                                .disabled(isBusy)
                        }
                        Button("编辑截止与提醒") { showEdit = true }.disabled(isBusy)
                        Button("一键催交") { showNudge = true }.disabled(isBusy)
                        Button("撤回作业", role: .destructive) { showWithdraw = true }
                            .disabled(isBusy)
                    } footer: {
                        Text("撤回后学生将不再收到提醒，且不能再重新派发。催交会提醒所有未完成的学生，6 小时内只能催交一次。")
                    }
                }
            } else if errorMessage == nil {
                ProgressView()
            }
        }
        .confirmationDialog("确定撤回该作业？", isPresented: $showWithdraw, titleVisibility: .visible) {
            Button("撤回作业", role: .destructive) { Task { await withdraw() } }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("向所有未完成的学生发送催交提醒？", isPresented: $showNudge, titleVisibility: .visible) {
            Button("催交") { Task { await nudge() } }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showEdit) {
            if let current = assignment {
                NavigationStack {
                    EditAssignmentScheduleView(assignment: current, onSaved: applyUpdated)
                }
            }
        }
        .navigationTitle("作业详情")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            assignment = try await env.org.getAssignment(id: assignmentID)
            errorMessage = nil
        } catch {
            errorMessage = OrgErrorMessages.message(for: error)
        }
    }

    private func withdraw() async {
        isBusy = true
        defer { isBusy = false }
        do {
            assignment = try await env.org.withdrawAssignment(id: assignmentID)
            errorMessage = nil
        } catch {
            errorMessage = OrgErrorMessages.message(for: error)
        }
    }

    private func applyUpdated(_ updated: Assignment) {
        assignment = updated
    }

    private func nudge() async {
        isBusy = true
        defer { isBusy = false }
        notice = nil
        do {
            let result = try await env.org.nudgeAssignment(id: assignmentID)
            notice = result.message
            errorMessage = nil
        } catch {
            errorMessage = OrgErrorMessages.message(for: error, context: .nudge)
        }
    }

    private func redispatch() async {
        isBusy = true
        defer { isBusy = false }
        do {
            assignment = try await env.org.redispatchAssignment(id: assignmentID)
            errorMessage = nil
        } catch {
            errorMessage = OrgErrorMessages.message(for: error)
        }
    }
}

/// 我的作业：打开已派发的练习集进入既有练习流程
struct MyAssignmentsView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.closeSettings) private var closeSettings
    @State private var items: [Assignment] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        List {
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            } else if items.isEmpty {
                Text(isLoading ? "加载中…" : "暂无作业").foregroundStyle(.secondary)
            }
            ForEach(items) { item in
                let row = item.myRow
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.headline)
                    Text([item.className, item.kpName].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                    if item.kind == "bank_paper" {
                        Text("题库试卷：\(item.bankPaperTitle)（修订 \(item.bankPaperRevision)）")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Text(AssignmentPresentation.statusText(row))
                        if let score = AssignmentPresentation.scoreText(row) { Text(score).bold() }
                        if AssignmentPresentation.isOverdue(item) { Text("已逾期").foregroundStyle(.red) }
                        Spacer()
                        if let setID = AssignmentPresentation.practiceSetID(for: item),
                           row?.practiceStatus != "FINISHED", row?.practiceStatus != "GENERATING" {
                            Button("去练习") {
                                closeSettings()
                                env.openPractice(setID: setID)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .font(.footnote)
                    if item.kind == "bank_paper" && item.answerReviewEnabled, let notebook = env.notebook {
                        Toggle("允许本班教师查看我的作答并评分", isOn: Binding(
                            get: { row?.answerShared ?? false },
                            set: { shared in
                                Task {
                                    do {
                                        try await CompetitionClient(service: notebook).shareAnswers(assignmentID: item.id, shared: shared)
                                        await load()
                                    } catch { errorMessage = error.localizedDescription }
                                }
                            }
                        ))
                        .font(.footnote)
                    }
                }
            }
        }
        .navigationTitle("我的作业")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            items = try await env.org.listMyAssignments().filter { !$0.withdrawn }
            errorMessage = nil
        } catch {
            errorMessage = OrgErrorMessages.message(for: error)
        }
    }
}
