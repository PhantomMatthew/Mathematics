import MistakeClientCore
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
  @State private var subjectID: Int64 = 0
  @State private var sourceID = ""
  @State private var revokePath: String?
  @State private var editRelation: JSONValue?
  @State private var editScopes: Set<String> = []
  @State private var showSharing = false
  @State private var abandonKey: String?
  @State private var seenAcknowledgements: [String: Int] = [:]
  private func binding(_ name: String) -> Binding<String> {
    Binding(get: { fields[name, default: ""] }, set: { fields[name] = $0 })
  }
  private func value(_ name: String) -> String {
    fields[name, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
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
  var body: some View {
    Form {
      Section {
        Text("在线明确授权 · 自我声明 / 双方确认，不是法定监护认证。没有屏幕或浏览历史权限。")
        if model.busy { ProgressView() }
        if let error = model.error { Text(error).foregroundStyle(.red) }
        if !model.notice.isEmpty { Text(model.notice) }
        Button("刷新家庭关系") { Task { await model.initialize() } }.disabled(model.busy)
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
        Text("失败操作仅在当前页面保留原始内容和请求编号，需手动在线重试；不会后台重放。关闭页面不保存邀请码。")
      }
    }
    .task { await model.initialize() }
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
      Text("可先在自己的错题本拍照，再复制题目与图片，不复制已有作答及个人笔记。保留家长原题，不是移动。")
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
      Picker("选择学科", selection: $subjectID) {
        Text("请选择").tag(Int64(0))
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
            if model.locked("capture") {
              Button("放弃此次待确认录入") { abandonKey = model.key("capture") }.disabled(model.busy)
            }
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
