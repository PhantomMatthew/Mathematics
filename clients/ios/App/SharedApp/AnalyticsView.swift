import Foundation
import ExercitareClientCore
import SwiftUI
import UniformTypeIdentifiers

private let analyticsPrivacy = """
仅本人可见的可选分析，默认关闭。另行明确允许后仅记录实际打开材料的必要事件，不采集点击流、注意力、屏幕或系统观察。
实际证据、自报、协助与未知分别展示，不认证或改变掌握度。保留90天，策略 in-app-v1，以在线设置为准。
关闭或删除将清除全部派生报告、建议反馈、订阅和待发分析通知，不删除错题、作答、每日任务或正常进度。
设置与反馈必须明确在线发送，不自动重放、不进入离线队列；结果仅在内存中。
"""

private struct AnalyticsExport: FileDocument {
  static var readableContentTypes: [UTType] { [.json] }
  var data: Data
  init(data: Data) { self.data = data }
  init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct AnalyticsView: View {
  let session: AnalyticsSession
  let openSource: @MainActor (String, String?) async throws -> Void
  @Environment(\.scenePhase) private var scenePhase
  @State private var revision = 0
  @State private var busy = false
  @State private var error: String?
  @State private var confirmation = false
  @State private var deleting = false
  @State private var weekly = false
  @State private var monthly = false
  @State private var zone = "Asia/Shanghai"
  @State private var note = ""
  @State private var days = 30
  @State private var exporting = false
  @State private var document = AnalyticsExport(data: Data())
  @State private var eventConsent = false

  private func run(_ action: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true; error = nil
    Task { @MainActor in
      defer { busy = false; revision += 1 }
      do { try await action() }
      catch { self.error = "\(error.localizedDescription)；未排队，请重新读取后手动重试。" }
    }
  }
  private func button(_ title: String, _ action: @escaping @MainActor () async throws -> Void) -> some View {
    Button(title) { run(action) }.disabled(busy)
  }
  private func text(_ value: JSONValue?, _ key: String) -> String {
    value?[key]?.display ?? "未知"
  }
  private func source(_ kind: String, _ id: String?) async throws {
    _ = try AnalyticsSession.sourcePath(kind: kind, id: id)
    try await openSource(kind, id)
  }
  private func payload(_ value: JSONValue) -> some View {
    Group {
      Text("状态：\(text(value,"status")) · 窗口：\(text(value,"window_days"))天")
      Text("证据缺口 / 限制：\(text(value,"uncertainties"))")
      ForEach(Array((value["evidence"]?.analyticsRows ?? []).enumerated()), id: \.offset) { _, e in
        VStack(alignment: .leading) {
          Text("依据 \(text(e,"id")) · \(text(e,"kind")) · \(text(e,"at"))")
          Text("证据类型（实际 / 自报 / 协助 / 未知）：\(text(e,"evidence_basis"))")
          button("打开证据来源") { try await source(e["source_kind"]?.stringValue ?? "", e["source_id"]?.stringValue) }
        }
      }
      ForEach(Array((value["findings"]?.analyticsRows ?? []).enumerated()), id: \.offset) { _, f in
        Text("\(text(f,"reason"))\n依据：\(text(f,"evidence_ids"))\n限制：\(text(f,"uncertainties"))")
      }
      ForEach(Array((value["recommendations"]?.analyticsRows ?? []).enumerated()), id: \.offset) { _, r in
        VStack(alignment: .leading) {
          Text("\(text(r,"title")) · \(text(r,"status"))")
          Text("\(text(r,"reason"))\n依据：\(text(r,"evidence_ids"))\n限制：\(text(r,"uncertainties"))")
          if let action = r["action"] {
            button("执行建议（打开原学习功能）") {
              try await source(action["kind"]?.stringValue ?? "", action["id"]?.stringValue)
            }
          }
          if r["status"] == .string("active"), session.enabled {
            button("拒绝此建议") { try await session.feedback(r["id"]?.stringValue ?? "", response: "dismiss", note: note) }
            button("纠正此建议") { try await session.feedback(r["id"]?.stringValue ?? "", response: "correct", note: note) }
          }
        }
      }
    }
  }
  var body: some View {
    let _ = revision
    Form {
      Section("本人证据分析与周月报") {
        Text(analyticsPrivacy)
        if session.enabled {
          Text("必要事件仅材料 UUID、随机事件 UUID、打开时间、同一登录设备及同意版本。只证明打开，不代表注意力或掌握。待发最多100条、24小时过期。")
          Button("明确允许必要资料事件（material-open-v1）") { eventConsent = true }.disabled(busy)
          button("撤销必要资料事件同意") { try await session.setEnabled(true, eventsPolicy: "") }
          button("查看本人必要事件（最多50条）") {try await session.listEvents()}
          if let eventHistory = session.eventHistory {Text(eventHistory.pretty).textSelection(.enabled)}
          if session.eventHistory?["next_cursor"] != nil {button("下一页必要事件"){try await session.listEvents(next:true)}}
        }
        Text(session.enabled ? "已开启" : "未开启 / 尚未在线确认")
        if busy { ProgressView() }
        if let error { Text(error).foregroundStyle(.red) }
        button("在线读取设置") { try await session.readPreferences() }
        if let preferences = session.preferences {
          Text("策略 \(text(preferences,"policy_version")) · 保留 \(text(preferences,"retention_days"))天")
          Button(session.enabled ? "关闭并清除派生数据" : "本人明确开启分析") {
            deleting = false; confirmation = true
          }.disabled(busy)
        }
        Button("删除全部派生数据（不删除正常学习）") {
          deleting = true; confirmation = true
        }.disabled(busy)
      }
      if session.enabled {
        Section("已有记录分析") {
          Picker("窗口", selection: $days) { ForEach([7,30,90], id: \.self) { Text("\($0)天").tag($0) } }
          button("在线读取已有记录分析") { try await session.analyze(days) }
          TextField("拒绝 / 纠正说明（可选，最多500字，不含原答案）", text: $note)
          if let result = session.result { payload(result) }
        }
        Section("报告订阅") {
          Text("服务器按 IANA 时区在完整日历周 / 月结束后生成，不在本机伪造。站内提醒可选，沿用通知设置与免打扰；不扩大任何家长权限。")
          button("在线读取订阅") {
            try await session.readSubscription()
            weekly = session.subscription?["weekly"] == .bool(true)
            monthly = session.subscription?["monthly"] == .bool(true)
            zone = session.subscription?["time_zone"]?.stringValue ?? "Asia/Shanghai"
          }
          if session.subscription != nil {
            Toggle("每周报告", isOn: $weekly)
            Toggle("每月报告", isOn: $monthly)
            TextField("IANA 时区", text: $zone)
            button("明确保存在线订阅") { try await session.subscribe(weekly: weekly, monthly: monthly, zone: zone) }
          }
        }
        Section("已生成报告") {
          button("读取已生成报告") { try await session.listReports() }
          ForEach(Array(session.reports.enumerated()), id: \.offset) { _, r in
            button("\(text(r,"period")) · \(text(r,"window_start")) — \(text(r,"window_end")) · \(text(r,"created_at"))") {
              try await session.readReport(r["id"]?.stringValue ?? "")
            }
          }
          if session.cursor != nil { button("下一页") { try await session.listReports(next: true) } }
          if let report = session.report {
            Text("\(text(report,"period")) · \(text(report,"window_start")) — \(text(report,"window_end"))")
            if let value = report["payload"] { payload(value) }
            button("明确导出当前报告 JSON") {
              try await session.readReport(report["id"]?.stringValue ?? "")
              document = AnalyticsExport(data: try JSONEncoder().encode(session.report))
              exporting = true
            }
          }
          Text("报告不包含在既有笔记备份中；导出仅包含本人明确选择、服务器实际返回的报告。")
        }
      }
    }
    .navigationTitle("本人分析")
    .safeAreaInset(edge: .top) { FocusBanner() }
    .task {
      run { try await session.readPreferences() }
      while !Task.isCancelled {
        do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { break }
        if !(await session.validateScope()) { revision += 1 }
      }
    }
    .onDisappear { session.invalidate(); document = AnalyticsExport(data: Data()) }
    .onChange(of: scenePhase) { phase in
      if phase != .active { session.invalidate(); revision += 1 }
      else { run { try await session.readPreferences() } }
    }
    .alert("本人确认", isPresented: $confirmation) {
      Button("取消", role: .cancel) {}
      Button("确认") { run {
        if deleting { try await session.deleteData() }
        else { try await session.setEnabled(!session.enabled) }
      } }
    } message: { Text(analyticsPrivacy) }
    .alert("额外必要事件同意",isPresented:$eventConsent) {
      Button("取消",role:.cancel){}
      Button("明确允许"){run{try await session.setEnabled(true,eventsPolicy:"material-open-v1")}}
    } message:{Text("原有分析同意不包含此项。仅记录本人实际资料打开事件，不代表注意力或掌握；关闭或删除会清待发事件。")}
    .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: "learning-report") {
      if case .failure(let failure) = $0 { error = failure.localizedDescription }
    }
  }
}
