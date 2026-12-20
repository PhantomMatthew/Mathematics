import SwiftUI
import ExercitareClientCore
#if os(macOS)
import AppKit
#endif

struct FocusView: View {
  let session: FocusSession
  @State private var revision = 0
  @State private var busy = false
  @State private var error: String?
  @State private var goal = ""
  @State private var work = 25
  @State private var rest = 5
  @State private var zone = "Asia/Shanghai"
  @State private var reminders = false
  @State private var deleting = false
  @State private var initialized = false
  @State private var switching = false
  @State private var nextGoal = ""
  private func run(_ action: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true; error = nil
    Task { @MainActor in
      defer { busy = false; revision += 1 }
      do { try await action() }
      catch { self.error = "\(error.localizedDescription)；未排队，请刷新后手动继续" }
    }
  }
  private func button(_ title: String, _ action: @escaping @MainActor () async throws -> Void) -> some View {
    Button(title) { run(action) }.disabled(busy || session.busy || !session.foreground)
  }
  var body: some View {
    let _ = revision
    Form {
      Section("学习会话与休息提醒") {
        Text("可选手动计时；分析关闭也可用，不开启分析或报告订阅。服务器确认的近似会话时间不等于专注或掌握度。后台、锁屏、休眠、关闭应用停止心跳；离线暂停失败由45秒服务器租约保守暂停，不补造缺失时间。")
        Text("休息按墙钟继续，到期必须本人继续。应用内切换页面继续本次会话，顶部可随时控制；仅应用前台站内提醒，遵守服务器免打扰与开关，不申请系统通知权限。")
        if let error { Text(error).foregroundStyle(.red) }
        if busy { ProgressView() }
        TextField("本次目标（最多200字）", text: $goal)
        Stepper("学习 \(work) 分钟", value: $work, in: 5...120)
        Stepper("休息 \(rest) 分钟", value: $rest, in: 1...30)
        TextField("IANA 时区", text: $zone)
        Toggle("本次站内休息提醒（默认关闭）", isOn: $reminders)
        button("刷新本人会话（不会自动继续）") { try await session.reload() }
        if session.session == nil || session.status == "ended" {
          button("明确开始学习") {
            try await session.start(goal: goal, work: work, rest: rest, reminders: reminders, zone: zone)
          }
        }
      }
      if let value = session.session {
        Section("当前会话") {
          Text(value["goal"]?.stringValue ?? "").font(.title2)
          Text("状态：\(statusName)").font(.title2)
          Text("已确认约 \(session.confirmedSeconds) 秒").font(.title2)
          Text(session.status == "resting" ? "休息剩余 \(session.breakSeconds) 秒" :
            "学习剩余 \(session.remainingSeconds) 秒").font(.title2)
          Text("本次设置：学习 \(value["work_minutes"]?.display ?? "?") 分钟 / 休息 \(value["break_minutes"]?.display ?? "?") 分钟 · \(value["time_zone"]?.stringValue ?? "")")
          if !session.owner { Text("另一设备拥有计时；此处只读。明确暂停或继续可接管，不会自动抢回。") }
          if !session.active && session.status == "working" { Text("计时尚未继续；恢复或刷新不会自动计时，请明确继续。") }
          if let prompt = session.prompt { Text(prompt).font(.title2).accessibilityAddTraits(.isHeader) }
          if session.status != "ended" {
            button(session.owner ? "继续学习（休息中可提前继续）" : "明确继续并接管此会话") { try await session.command("resume") }
            if session.status == "working" { button("暂停学习") { try await session.command("pause") } }
            if session.owner {
              Button("切换任务（确认后暂停，需明确继续）"){nextGoal="";switching=true}.disabled(busy || session.busy)
              if session.status == "working" {
                button("现在休息") { try await session.command("start_break") }
                if session.active { button("稍后5分钟提醒") { try await session.command("snooze", minutes: 5) } }
              }
              if ["working", "resting"].contains(session.status) {
                button("跳过本次休息（仍需明确继续）") { try await session.command("skip_break") }
              }
              button("明确保存本次设置") {
                try await session.command("configure", work: work, rest: rest, reminders: reminders, zone: zone)
              }
            }
            button("结束本次会话") { try await session.command("end") }
          }
        }
      }
      Button("清除本人全部会话数据", role: .destructive) { deleting = true }.disabled(busy)
    }
    .navigationTitle("学习会话")
    .alert("清除本人会话？不删除正常学习记录。", isPresented: $deleting) {
      Button("取消", role: .cancel) {}
      Button("确认清除", role: .destructive) { run { try await session.deleteData() } }
    }
    .alert("切换任务并暂停",isPresented:$switching){
      TextField("新任务目标（1–200字）",text:$nextGoal)
      Button("取消",role:.cancel){}
      Button("确认切换"){run{try await session.command("switch_task",goal:nextGoal)}}
    } message:{Text("只更新本次目标并暂停，保留累计时间，不修改任何学习记录。必须再明确继续。")}
    .task {
      if !initialized, let current = session.session, session.status != "ended" {
        goal = current["goal"]?.stringValue ?? ""
        work = Int(current["work_minutes"]?.intValue ?? 25)
        rest = Int(current["break_minutes"]?.intValue ?? 5)
        reminders = current["reminders_enabled"] == .bool(true)
        zone = current["time_zone"]?.stringValue ?? "Asia/Shanghai"
      }
      initialized = true
      while !Task.isCancelled {
        do {
          try await Task.sleep(nanoseconds: 1_000_000_000)
        } catch is CancellationError { break }
        catch { self.error = "\(error.localizedDescription)；请刷新后手动继续" }
        revision += 1
      }
    }
  }

  private var statusName: String {
    switch session.status {
    case "working": return "学习中"
    case "paused": return "已暂停"
    case "resting": return "休息中"
    case "ended": return "已结束"
    default: return "未知"
    }
  }
}

  /// Lives above all learning tabs; internal navigation never disposes the timer.
  struct FocusHost: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.scenePhase) private var phase
    @State private var revision = 0
    @State private var error: String?
    private func run(_ action: @escaping @MainActor () async throws -> Void) {
      Task { @MainActor in
        do { error = nil; try await action() }
        catch { self.error = "\(error.localizedDescription)；请刷新后手动继续" }
        revision += 1
      }
    }
    private func background() {
      guard let session = env.focusSession else { return }
      session.suspendLocal()
      Task { @MainActor in await session.background(); revision += 1 }
    }
    var body: some View {
      let _ = revision
      VStack(spacing: 0) {
        FocusBanner()
        if let error, env.focusSession?.session != nil, env.focusSession?.status != "ended" {
          Text(error).foregroundStyle(.red)
        }
      }
      .task(id: env.focusSession.map(ObjectIdentifier.init)) {
        guard let s = env.focusSession else { return }
        while !Task.isCancelled {
          do {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            try await s.tick()
            if s.active { error = nil }
          } catch is CancellationError { break }
          catch { self.error = "\(error.localizedDescription)；请刷新后手动继续" }
          revision += 1
          env.focusRevision += 1
        }
      }
      .onDisappear { background() }
      .onChange(of: phase) { value in
        if let s = env.focusSession, value == .active { run { try await s.foregrounded() } }
        else { background() }
      }
      #if os(macOS)
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in background() }
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
        if let s = env.focusSession { run { try await s.foregrounded() } }
      }
      .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in background() }
      .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in background() }
      #endif
    }
  }
