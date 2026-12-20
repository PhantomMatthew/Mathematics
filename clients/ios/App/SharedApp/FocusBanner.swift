import SwiftUI
import ExercitareClientCore

struct FocusBanner: View {
  @EnvironmentObject private var env: AppEnvironment
  @State private var controls = false
  @State private var error: String?
  private func run(_ session: FocusSession, _ action: String) {
    Task { @MainActor in
      do {
        error = nil
        try await session.command(action, minutes: action == "snooze" ? 5 : nil)
      } catch { self.error = "\(error.localizedDescription)；请刷新后手动继续" }
      env.focusRevision += 1
    }
  }
  var body: some View {
    let _ = env.focusRevision
    Group {
      if let s = env.focusSession, s.session != nil, s.status != "ended" {
        VStack(alignment: .leading, spacing: 6) {
          Text("学习会话 · 已确认约 \(s.confirmedSeconds) 秒 · \(s.status == "resting" ? "休息剩余 \(s.breakSeconds)" : "学习剩余 \(s.remainingSeconds)") 秒")
          if !s.active && s.status == "working" { Text("本机未继续计时，请明确继续").font(.callout) }
          if s.status == "paused" { Text("已暂停；请明确继续").font(.callout) }
          if let prompt = s.prompt { Text(prompt).font(.title2) }
          if let error { Text(error).foregroundStyle(.red) }
          ScrollView(.horizontal) {
            HStack {
              Button("会话控制 / 设置") { controls = true }
              ForEach(["pause", "resume", "start_break", "snooze", "end"], id: \.self) { action in
                Button(["pause":"暂停", "resume":s.owner ? "明确继续" : "明确继续并接管",
                        "start_break":"休息", "snooze":"稍后5分钟", "end":"结束"][action] ?? action) {
                  run(s, action)
                }.disabled(s.busy || !s.foreground ||
                    (!s.owner && ["start_break", "snooze"].contains(action)) ||
                    (["start_break", "snooze", "pause"].contains(action) && s.status != "working") ||
                    (action == "snooze" && !s.active))
              }
            }
          }
        }.padding(8).background(Color.blue.opacity(0.08))
      }
    }
    .sheet(isPresented: $controls) {
      if let s = env.focusSession {
        NavigationStack {
          FocusView(session: s).toolbar { Button("返回学习（会话继续）") { controls = false } }
        }
      }
    }
  }
}
