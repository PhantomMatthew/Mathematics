import ExercitareClientCore
import SwiftUI

#if os(iOS)
  import UIKit
#else
  import AppKit
#endif

struct FamilyWorkspace: View {
  @EnvironmentObject private var env: AppEnvironment
  var body: some View {
    Group {
      if let service = env.notebook {
        FamilyWorkspaceContent(
          model: FamilyWorkspaceModel(service: service), knowledge: env.knowledge)
      } else {
        Text("请登录并连接在线服务，家庭权限操作不能离线发送")
      }
    }
    .navigationTitle("家庭与家长")
  }
}

private struct FamilyWorkspaceContent: View {
  @StateObject var model: FamilyWorkspaceModel
  let knowledge: any KnowledgeService
  @State private var fields: [String: String] = [:]
  @State private var declaration = false
  @State private var childDeclaration = false
  @State private var confirmed = false
  @State private var requested: Set<String> = ["read_summary"]
  @State private var granted: Set<String> = []
  @State private var relationship = "parent"
  @State private var code = ""
  @State private var createdCode = ""
  @State private var expires = ""
  @State private var showCode = false
  @State private var subjects: [SubjectTree] = []
  private var subjectID: Int64 { Int64(value("capture:\(model.childID):subject_id")) ?? 0 }
  @State private var sourceID = ""
  @State private var revokePath: String?
  @State private var editRelation: JSONValue?
  @State private var editScopes: Set<String> = []
  @State private var showSharing = false
  @State private var abandonKey: String?
  @State private var seenAcknowledgements: [String: Int] = [:]
  @State private var capturing = false
  @State private var changingCredentials = false
  @State private var captureChild = ""
  private func binding(_ name: String) -> Binding<String> {
    Binding(get: { fields[name] ?? model.draftFields[name] ?? "" }, set: {
      fields[name] = $0
      model.saveField(name, $0)
    })
  }
  private func value(_ name: String) -> String {
    (fields[name] ?? model.draftFields[name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
  }
  private func field(_ name: String, _ label: String, locked: Bool = false) -> some View {
    TextField(label, text: binding(name)).disabled(model.busy || locked)
  }
  private func permissions(_ selected: Binding<Set<String>>, allowed: [JSONValue]? = nil)
    -> some View
  {
    ForEach(FamilyWorkspaceModel.permissions, id: \.0) { permission in
      if allowed == nil || allowed!.contains(.string(permission.0)) {
        Toggle(
          permission.1,
          isOn: Binding(
            get: { selected.wrappedValue.contains(permission.0) },
            set: { enabled in
              if enabled {
                selected.wrappedValue.insert(permission.0)
              } else {
                selected.wrappedValue.remove(permission.0)
              }
            })
        ).disabled(model.busy)
      }
    }
  }
  private var familyOverview: some View {
    Group {
      Section {
        Text("在线明确授权 · 自我声明 / 双方确认，不是法定监护认证。没有屏幕或浏览历史权限。")
        if model.busy { ProgressView() }
        if let error = model.error { Text(error).foregroundStyle(.red) }
        if !model.notice.isEmpty { Text(model.notice) }
        Button("刷新家庭关系") { Task { await model.initialize() } }.disabled(model.busy)
        Button("修改我自己的独立账号密码") { changingCredentials = true }.disabled(model.busy)
        NavigationLink("本人恢复码 / 有界家庭争议与实际操作员处理") { FamilySafetyView(model:model) }
        Button("清除本机家庭草稿与待确认请求（不删除服务端）", role: .destructive) {
          model.purgeDrafts()
          fields = fields.filter { !model.durable($0.key) }
        }
      }
      recipient
      if model.profile["enabled"] == .bool(true) {
        parent
        if let child = model.child {
          Section("当前为家长协助孩子 \(child.familyText("nickname"))") {
            Text("家长协助 PARENT_ASSISTED；不会生成独立作答或掌握证据。")
            Button("查看学习摘要") { Task { await model.loadSummary() } }
              .disabled(model.busy || !model.can("read_summary"))
            if model.summary != .null {
              let overview = model.summary["overview"] ?? .null
              Text("学习摘要（孩子本人学习记录 · 服务端统计）")
              Text(
                "错题 \(overview.familyText("total_mistakes")) · 已掌握 \(overview.familyText("mastered_count"))"
              )
              Text(
                "本周新增 \(overview.familyText("week_new_count")) · 本周复习 \(overview.familyText("week_review_count"))"
              )
              Text("连续学习 \(overview.familyText("streak_days")) 天")
              Text("不含私密笔记、完整错题正文、屏幕或浏览历史").font(.caption)
            }

          }
        }
      }
    }
  }

  private struct CredentialChangeView: View {
    @ObservedObject var model: FamilyWorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var next = ""
    @State private var confirmation = ""
    @State private var busy = false
    @State private var changed = false
    @State private var error = ""
    private func clear() { current = ""; next = ""; confirmation = "" }
    var body: some View {
      Form {
        Section("修改我自己的独立账号密码") {
          Text("当前登录账号：\(model.accountID)。仅限已设置独立密码的本人账号，不能替孩子修改或找回密码。")
          Text("必须在线；密码不保存、不排队。修改后全部刷新会话被撤销，当前访问令牌可能暂时仍有效，请退出并重新登录。")
          if !changed {
            SecureField("当前密码",text:$current).disabled(busy)
            SecureField("新密码（12–128 UTF-8 字节）",text:$next).disabled(busy)
            SecureField("再次输入新密码",text:$confirmation).disabled(busy)
            if !confirmation.isEmpty, confirmation != next { Text("两次新密码不一致") }
            Button("在线修改我的密码") {
              busy = true; error = ""
              Task {
                do {
                  try await model.changeCredentials(currentPassword:current,newPassword:next)
                  clear(); changed = true
                } catch {
                  self.error = "修改未确认，请检查当前密码、新密码长度与网络；未自动重试。若已修改，请用新密码重新登录。"
                }
                busy = false
              }
            }.disabled(busy || current.isEmpty || next.isEmpty || confirmation != next)
          }
          if busy { ProgressView() }
          if !error.isEmpty { Text(error).foregroundStyle(.red) }
          if changed { Text("密码已修改，输入已清除。请到设置退出并用新密码重新登录。") }
          Button(changed ? "完成" : "取消（清除输入）") { clear(); dismiss() }
        }
      }.padding().privacySensitive().onDisappear { clear() }
    }
  }

  private struct FamilyCoordination: View {
              @ObservedObject var model: FamilyWorkspaceModel
              @State private var report: JSONValue = .null
              @State private var proposals: [JSONValue] = []
              @State private var disputes: [JSONValue] = []
              @State private var fields: [String: String] = [:]
              @State private var assistance = "none"
              @State private var participated = false
              @State private var handoff: JSONValue = .null
              private func key(_ kind: String, _ name: String) -> String { "\(kind):\(model.childID):\(name)" }
              private func value(_ key: String) -> String { fields[key] ?? model.draftFields[key] ?? "" }
              private func input(_ key: String, _ label: String, locked: Bool = false) -> some View {
                TextField(label, text: Binding(get: { value(key) }, set: {
                  fields[key] = $0; model.saveField(key, $0)
                })).disabled(model.busy || locked)
              }
              private func action(_ label: String, allowed: Bool = true, _ work: @escaping @MainActor () async throws -> Void) -> some View {
                Button(label) { Task { await model.run(work) } }.disabled(model.busy || !allowed)
              }
              var body: some View {
                Group {
                  Section("共享争议与暂停") {
                    Text("报告争议将撤销这对关系的共享访问，不是法律监护核验或裁定。")
                    input("relationship_id", "关系 UUID")
                    input("dispute_reason", "争议原因（不保存草稿）")
                    action("报告争议并停止共享") {
                      guard !value("dispute_reason").isEmpty else { throw NotebookInput.InputError.invalid("争议原因") }
                      try await model.stableWrite("dispute", path:"/family/disputes",fields:[
                        "relationship_id": .string(value("relationship_id")),
                        "reason": .string(value("dispute_reason")),
                      ])
                      fields["dispute_reason"] = ""
                      try await model.refresh()
                    }
                    action("查看我的争议") { disputes = try await model.request("/family/disputes")["items"]?.familyRows ?? [] }
                    ForEach(Array(disputes.enumerated()), id: \.offset) { _, item in Text("\(item.familyText("reason")) · \(item.familyText("created_at"))") }
                  }
                  if model.child != nil {
                    Section("孩子独立登录交接") {
                      Text("仅未认领的托管档案可交接。孩子自行设密码并控制共享，家长没有密码重置后门。交接码不落盘。")
                      action("确认生成一次性交接码", allowed: model.child?["managed_child"] == .bool(true)) {
                        handoff = try await model.request("/family/handoffs", "POST", .object([
                          "child_id": .string(model.childID), "confirmed": .bool(true),
                        ]))
                      }
                      if handoff != .null {
                        Text(handoff.familyText("code")).textSelection(.enabled)
                        Text("对象 \(handoff.familyText("child_id")) · 到期 \(handoff.familyText("expires_at"))")
                        action("撤销此交接码") {
                          _ = try await model.request("/family/handoffs/\(handoff.familyText("id"))", "DELETE")
                          handoff = .null
                        }
                        Button("关闭（码不保存）") { handoff = .null }
                      }
                    }
                    Section("聚合进展 / 反馈 / 诊断") {
                      Text("不含孩子私密原始答案或图片。时间投入不等于掌握度。")
                      action("读取进展", allowed: model.can("read_progress")) { report = try await model.request("/family/children/\(model.childID)/progress") }
                      action("读取诊断", allowed: model.can("read_progress")) { report = try await model.request("/family/children/\(model.childID)/diagnosis") }
                      action("读取反馈摘要", allowed: model.can("read_feedback")) { report = try await model.request("/family/children/\(model.childID)/feedback") }
                      ReportFacts(value: report)
                    }
                    Section("陪伴作答（非独立）") {
                      Text("实际操作者为当前家长。陪伴记录不是孩子自主作答，不用于掌握度证明。")
                      input(key("companion", "mistake_id"), "孩子错题 UUID", locked: model.locked("companion"))
                      input(key("companion","paper_id"),"或整卷 UUID（填写时使用试卷题目）",locked:model.locked("companion"))
                      input(key("companion","question_id"),"试卷题目 UUID",locked:model.locked("companion"))
                      input(key("companion", "answer"), "共同讨论后的作答", locked: model.locked("companion"))
                      Picker("协助方式", selection: $assistance) {
                        ForEach(["none","reading","hint","worked_example","dictated"], id: \.self) { Text($0) }
                      }.disabled(model.locked("companion"))
                      Toggle("孩子实际参与（不保存确认）", isOn: $participated)
                      action(model.locked("companion") ? "按原内容重试陪伴记录" : "明确保存陪伴记录",
                        allowed: model.can("companion_work") && (participated || model.locked("companion"))) {
                        var body: [String:JSONValue] = [
                          "answer": .string(value(key("companion", "answer"))), "status": .string("answered"),
                          "assistance": .string(assistance), "learner_participated": .bool(true),
                        ]
                        if value(key("companion","paper_id")).isEmpty {
                          body["mistake_id"] = .string(value(key("companion","mistake_id")))
                        } else {
                          body["paper_id"] = .string(value(key("companion","paper_id")))
                          body["question_id"] = .string(value(key("companion","question_id")))
                        }
                        try await model.stableWrite("companion",path:"/family/children/\(model.childID)/companion-works",fields:body)
                      }
                      if model.locked("companion") { Button("明确放弃待确认陪伴请求") { model.abandon(model.key("companion")) } }
                    }
                    Section("提议 / 调整共享计划") {
                      Text("孩子决定接受或拒绝；调整需读取当前计划版本。409保留原提议，不盲目覆盖。不能代完成任务。")
                      action("读取可调整的孩子计划",allowed:model.can("manage_plans")) {
                        model.plans = try await model.request("/family/children/\(model.childID)/plans")["items"]?.familyRows ?? []
                      }
                      ForEach(Array(model.plans.enumerated()),id:\.offset) { _, plan in
                        action("调整 \(plan.familyText("name")) · 版本 \(plan.familyText("updated_at"))",allowed:!model.locked("proposal")) {
                          var values = ["plan_id":plan.familyText("id"),"base_updated_at":plan.familyText("updated_at")]
                          for name in ["name","exam_date","time_zone","minutes_per_day"] { values[name] = plan.familyText(name) }
                          for (name,value) in values {
                            let target = key("proposal",name); fields[target] = value; model.saveField(target,value)
                          }
                        }
                      }
                      action("读取计划提议", allowed: model.can("manage_plans")) {
                        proposals = try await model.request("/family/children/\(model.childID)/plan-proposals")["items"]?.familyRows ?? []
                      }
                      ForEach(Array(proposals.enumerated()), id: \.offset) { _, p in
                        Text("\(p["settings"]?.familyText("name") ?? "") · \(p.familyText("state")) · 版本 \(p.familyText("updated_at"))")
                      }
                      ForEach(["plan_id","base_updated_at","name","exam_date","time_zone","minutes_per_day","note"], id: \.self) { name in
                        input(key("proposal", name), ["plan_id":"调整已有计划 UUID（新建留空）","base_updated_at":"原计划版本 RFC3339","name":"计划名称","exam_date":"考试日期 YYYY-MM-DD","time_zone":"IANA 时区（如 Asia/Shanghai）","minutes_per_day":"每天分钟 5–240","note":"提议说明"][name]!, locked: model.locked("proposal"))
                      }
                      action(model.locked("proposal") ? "按原版本重试提议" : "发送提议给孩子决定", allowed: model.can("manage_plans")) {
                        let minutes = Int(value(key("proposal", "minutes_per_day"))) ?? 0
                        if !model.locked("proposal") {
                          guard (5...240).contains(minutes), !value(key("proposal", "name")).isEmpty else { throw NotebookInput.InputError.invalid("名称和分钟数") }
                        }
                        var body: [String: JSONValue] = [
                          "settings": .object(["name": .string(value(key("proposal", "name"))),
                            "exam_date": .string(value(key("proposal", "exam_date"))),
                            "time_zone": .string(value(key("proposal", "time_zone"))),
                            "minutes_per_day": .int(Int64(minutes))]),
                          "note": .string(value(key("proposal", "note"))),
                        ]
                        for name in ["plan_id", "base_updated_at"] where !value(key("proposal", name)).isEmpty { body[name] = .string(value(key("proposal", name))) }
                        try await model.stableWrite("proposal", path: "/family/children/\(model.childID)/plan-proposals", fields: body)
                      }
                      if model.locked("proposal") { Button("明确放弃待确认计划提议") { model.abandon(model.key("proposal")) } }
                    }
                  }
                }.onDisappear { handoff = .null }
                .onChange(of:model.draftFields) { values in
                  fields = fields.filter { !model.durable($0.key) || values[$0.key] != nil }
                }
                .onAppear { assistance = model.draftFields[key("companion","assistance")] ?? "none" }
                .onChange(of:assistance) { value in model.saveField(key("companion","assistance"),value) }
              }
            }

  var body: some View {
    Form {
      familyOverview
      FamilyCoordination(model: model).id("\(model.scope)|\(model.childID)")
      if model.profile["enabled"] == .bool(true) {
        if model.child != nil {
          capture
          plans
        }
      } else {
        Section("开启家长协助（接收邀请不需要开启）") {
          field("parent_name", "家长称呼")
          Toggle("我声明为家长或监护人并对协助负责（非法律核验）", isOn: $declaration)
          Button("开启家长档案") {
            Task { await model.enable(value("parent_name"), declaration: declaration) }
          }.disabled(model.busy || !declaration)
        }
      }
      Section("协助操作历史（谁协助了谁）") {
        ForEach(Array(model.audit.enumerated()), id: \.offset) { _, item in
          VStack(alignment: .leading) {
            Text(
              "\(item.familyText("actor_name")) · \(item.familyText("action")) · \(item.familyText("status"))"
            )
            Text("孩子 \(item.familyText("child_id")) · \(item.familyText("created_at"))").font(
              .caption)
          }
        }
        Text("不含屏幕截图或浏览历史")
      }
      Section {
        Text("录入、计划、陪伴和提议草稿及失败请求按账号、环境和孩子保存；仅手动在线重试，不后台重放。邀请码、交接码、密码与同意确认不保存。")
      }
    }
    .task { await model.initialize() }
    .sheet(isPresented:$changingCredentials) {
      CredentialChangeView(model:model).id(model.scope)
    }
    .sheet(isPresented: $capturing, onDismiss: {
      guard model.childID == captureChild else { return }
      sourceID = ""
      Task { await model.loadSources("") }
    }) {
      VStack {
        Text("操作者：家长 · 目标：\(model.child?.familyText("nickname") ?? "") · 原题留在家长账号，审核后返回选择发送（必须在线）")
        CaptureView()
        Button("返回选择要发送的题目") { capturing = false }
      }.padding()
    }
    .sheet(
      isPresented: $showCode,
      onDismiss: {
        createdCode = ""
        expires = ""
      }
    ) {
      VStack(spacing: 16) {
        Text("邀请码（仅此次显示）").font(.headline)
        Text("请仅私下交给孩子；由其登录自己账号，预览并主动授权。此码不是法定监护证明。")
        Text(createdCode).textSelection(.enabled)
        Text("到期：\(expires)")
        Button("复制邀请码") {
          #if os(iOS)
            UIPasteboard.general.string = createdCode
          #else
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(createdCode, forType: .string)
          #endif
        }
        Button("关闭") { showCode = false }
      }.padding()
    }
    .sheet(isPresented: $showSharing) {
      Form {
        Text("调整共享权限 · 仅孩子本人或托管档案创建者可调整")
        if let error = model.error { Text(error).foregroundStyle(.red) }
        permissions($editScopes)
        Button("确认共享") {
          guard let relation = editRelation else { return }
          Task {
            await model.changeSharing(relation, permissions: editScopes)
            if model.error == nil { showSharing = false }
          }
        }.disabled(model.busy)
        Button("取消") { showSharing = false }
      }.padding()
    }
    .confirmationDialog(
      "解除后家长访问立即结束，不会删除孩子的学习数据；或撤销该邀请。",
      isPresented: Binding(get: { revokePath != nil }, set: { if !$0 { revokePath = nil } }),
      titleVisibility: .visible
    ) {
      Button("确认撤销", role: .destructive) {
        if let path = revokePath { Task { await model.revoke(path) } }
        revokePath = nil
      }
    }
    .onChange(of: code) { _ in
      model.clearPreview()
      granted = []
      confirmed = false
    }
    .alert(
      "放弃此次待确认请求？",
      isPresented: Binding(
        get: { abandonKey != nil }, set: { if !$0 { abandonKey = nil } })
    ) {
      Button("放弃本机重试", role: .destructive) {
        if let key = abandonKey { model.abandon(key) }
        abandonKey = nil
      }
      Button("取消", role: .cancel) { abandonKey = nil }
    } message: {
      Text("服务端可能已保存。放弃仅解除本机重试锁定，不删除服务端数据；请先刷新检查再新增。")
    }
    .onChange(of: model.acknowledged) { values in
      for (key, count) in values where seenAcknowledgements[key] != count {
        seenAcknowledgements[key] = count
        if key == "child:" {
          fields["nickname"] = ""
          fields["grade"] = ""
          childDeclaration = false
        } else {
          fields = fields.filter { !$0.key.hasPrefix("\(key):") }
          if key == "capture:\(model.childID)" { sourceID = "" }
        }
      }
    }
  }
  private var recipient: some View {
    Section("我收到的邀请与共享（无需开启家长档案）") {
      TextField("粘贴邀请码（不保存）", text: $code).disabled(model.busy)
      Button("预览邀请") { Task { await model.previewCode(code) } }.disabled(model.busy)
      if model.preview != .null {
        Text("邀请人：\(model.preview.familyText("parent_name")) · 自我声明，非监护认证")
        permissions($granted, allowed: model.preview["requested_scopes"]?.familyRows ?? [])
        Toggle("我主动确认仅共享所选权限", isOn: $confirmed)
        Button("接受所选共享") {
          Task {
            await model.accept(granted, confirmed: confirmed)
            if model.error == nil { code = "" }
          }
        }.disabled(model.busy || !confirmed)
      }
      ForEach(Array(model.relationships.enumerated()), id: \.offset) { _, relation in
        VStack(alignment: .leading) {
          Text("\(relation.familyText("parent_name")) → \(relation.familyText("nickname"))")
          Text("\(relation.familyText("status")) · 自我声明 / 双方确认").font(.caption)
          Text(
            (relation["granted_scopes"]?.familyRows ?? []).map { $0.stringValue ?? "" }.joined(
              separator: "、"))
          if relation.familyText("status") == "active" {
            if model.mayEdit(relation) {
              Button("调整共享") {
                editRelation = relation
                editScopes = Set(
                  (relation["granted_scopes"]?.familyRows ?? []).compactMap(\.stringValue))
                showSharing = true
              }.disabled(model.busy)
            }
            Button("解除关系", role: .destructive) {
              revokePath = "/family/relationships/\(relation.familyText("id"))"
            }.disabled(model.busy)
          }
        }
      }
    }
  }
  private var parent: some View {
    Group {
      Section("家长档案：\(model.profile.familyText("display_name")) · 自我声明") {
        DisclosureGroup("创建托管孩子档案（无需手机号）") {
          Text("独立学习档案，暂不提供孩子独立登录或凭据。已有学生账号请使用邀请。")
          field("nickname", "昵称", locked: model.locked("child"))
          field("grade", "年级 1–12", locked: model.locked("child"))
          Toggle("我声明对该托管孩子承担监护责任", isOn: $childDeclaration).disabled(model.locked("child"))
          Button(model.locked("child") ? "按原内容重试创建" : "创建托管档案") {
            Task {
              await model.createChild(
                value("nickname"), grade: Int(value("grade")) ?? 0, declaration: childDeclaration)
            }
          }.disabled(model.busy)
          if model.locked("child") {
            Button("放弃此次待确认创建") { abandonKey = model.key("child") }.disabled(model.busy)
          }
        }
        DisclosureGroup("邀请已有学生账号") {
          permissions($requested)
          Picker("关系", selection: $relationship) {
            Text("家长").tag("parent")
            Text("监护人").tag("guardian")
          }
          Button("创建一次性邀请码") {
            Task {
              let identity = model.scope
              if let result = await model.createInvitation(requested, relationship: relationship),
                let secret = result["code"]?.stringValue,
                model.scope == identity, await model.service.notebookScope() == identity
              {
                createdCode = secret
                expires = result.familyText("expires_at")
                showCode = true
              }
            }
          }.disabled(model.busy)
          ForEach(Array(model.invitations.enumerated()), id: \.offset) { _, invite in
            Text("邀请 · \(invite.familyText("status")) · 到期 \(invite.familyText("expires_at"))")
            if invite.familyText("status") == "pending" {
              Button("撤销邀请") { revokePath = "/family/invitations/\(invite.familyText("id"))" }
                .disabled(model.busy)
            }
          }
        }
      }
      Section("选择协助对象（不会切换成孩子账号）") {
        ForEach(Array(model.children.enumerated()), id: \.offset) { _, child in
          Button(
            "\(model.childID == child.familyText("child_id") ? "✓ " : "")\(child.familyText("nickname")) · \(child.familyText("grade"))年级"
          ) {
            model.select(child)
            sourceID = ""
          }
        }
      }
    }
  }
  private var capture: some View {
    let draft = "capture:\(model.childID)"
    return Section("协助录入") {
      Text("操作者：家长。拍摄 / 相册 / 扫描 → 审核 OCR → 返回选择发送给孩子。家长原题保留，发送必须在线；不复制已有作答及个人笔记。")
      Button("拍照 / 相册 / 扫描并审核") {
        captureChild = model.childID
        capturing = true
      }.disabled(model.busy || !model.can("assist_capture") || model.locked("capture"))
      Button("加载学科") {
        Task {
          do {
            let identity = model.scope
            let selected = model.childID
            let result = try await knowledge.forest()
            if await model.service.notebookScope() == identity, model.scope == identity,
              model.childID == selected
            {
              subjects = result
            }
          } catch { model.error = "学科目录加载失败：\(error.localizedDescription)" }
        }
      }.disabled(model.busy || !model.can("assist_capture"))
      Picker("选择学科", selection: Binding(get:{subjectID},set:{
        let key = "capture:\(model.childID):subject_id"
        fields[key] = String($0); model.saveField(key,String($0))
      })) {
        Text("请选择").tag(Int64(0))
        if subjectID != 0, !subjects.contains(where:{$0.subject.id == subjectID}) {
          Text("已保存学科 #\(subjectID)").tag(subjectID)
        }
        ForEach(subjects) { tree in Text(tree.subject.name).tag(tree.subject.id) }
      }.disabled(model.locked("capture") || !model.can("assist_capture"))
      field(
        "\(draft):stem", "题干文本", locked: model.locked("capture") || !model.can("assist_capture"))
      field(
        "\(draft):answer", "正确答案（可选）",
        locked: model.locked("capture") || !model.can("assist_capture"))
      Button(model.locked("capture") ? "按原内容重试录入" : "协助录入文本") {
        Task {
          await model.capture([
            "subject_id": .int(subjectID),
            "content": .object([
              "stem_text": .string(value("\(draft):stem")),
              "answer": .string(value("\(draft):answer")),
            ]),
          ])
        }
      }.disabled(
        model.busy || !model.can("assist_capture")
          || (!model.locked("capture") && (subjectID == 0 || value("\(draft):stem").isEmpty)))
      if model.locked("capture") {
        Button("放弃此次待确认录入") { abandonKey = model.key("capture") }.disabled(model.busy)
      }
      field("source_query", "搜索我的错题")
      Button("从我的错题选择（含已拍摄图片）") { Task { await model.loadSources(value("source_query")) } }
        .disabled(model.busy || !model.can("assist_capture"))
      ForEach(Array(model.sources.enumerated()), id: \.offset) { _, source in
        Button {
          sourceID = source.familyText("id")
        } label: {
          VStack(alignment: .leading) {
            let stem = source["content"]?.familyText("stem_text") ?? ""
            Text(
              "\(sourceID == source.familyText("id") ? "✓ " : "")\(stem.isEmpty ? "图片题 · \(source.familyText("created_at"))" : stem)"
            )
            Text("家长自己的题 · 图片 \(source["content"]?["images"]?.familyRows.count ?? 0) 张").font(
              .caption)
          }
        }.disabled(model.locked("capture"))
      }
      Button("复制选中错题及图片给孩子") {
        Task { await model.capture(["source_mistake_id": .string(sourceID)]) }
      }.disabled(
        model.busy || !model.can("assist_capture") || sourceID.isEmpty || model.locked("capture"))
    }
  }
  private var plans: some View {
    let draft = "plan:\(model.childID)"
    return Section("安排学习计划") {
      Text("仅安排 / 查看，不能替孩子标记完成或掌握。使用孩子自己的已确认知识点与题目。")
      Button("查看孩子计划") { Task { await model.loadPlans() } }.disabled(
        model.busy || !model.can("manage_plans"))
      ForEach(Array(model.plans.enumerated()), id: \.offset) { _, plan in
        Text(
          "\(plan.familyText("name")) · 考试 \(plan.familyText("exam_date")) · 每日 \(plan.familyText("minutes_per_day")) 分钟"
        )
        Text(
          "\(plan["tasks"]?.familyRows.count ?? 0)项任务 · \((plan["warnings"]?.familyRows ?? []).compactMap(\.stringValue).joined(separator: "、"))"
        ).font(.caption)
      }
      field("\(draft):name", "计划名称", locked: model.locked("plan") || !model.can("manage_plans"))
      field(
        "\(draft):date", "考试日期 YYYY-MM-DD",
        locked: model.locked("plan") || !model.can("manage_plans"))
      field(
        "\(draft):zone", "IANA 时区（如 Asia/Shanghai）",
        locked: model.locked("plan") || !model.can("manage_plans"))
      field(
        "\(draft):minutes", "每天分钟数（5–240）",
        locked: model.locked("plan") || !model.can("manage_plans"))
      Button(model.locked("plan") ? "按原内容重试计划" : "创建孩子计划") {
        Task {
          await model.createPlan([
            "name": .string(value("\(draft):name")), "exam_date": .string(value("\(draft):date")),
            "time_zone": .string(
              value("\(draft):zone").isEmpty ? "Asia/Shanghai" : value("\(draft):zone")),
            "minutes_per_day": .int(Int64(value("\(draft):minutes")) ?? 0),
          ])
        }
      }.disabled(model.busy || !model.can("manage_plans"))
      if model.locked("plan") {
        Button("放弃此次待确认计划") { abandonKey = model.key("plan") }.disabled(model.busy)
      }
    }
  }
}
