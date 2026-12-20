import ExercitareClientCore
import SwiftUI

struct MaterialSpeechView: View {
  let sources: [String: String]
  let sameAccount: @MainActor () async -> Bool
  @Environment(\.scenePhase) private var scenePhase
  @State private var speech = MaterialSpeech.shared
  @State private var selected = ""
  @State private var speed = 0.4
  @State private var status = ""
  @State private var generation = 0
  private func stop() {
    generation += 1
    speech.stop()
  }
  var body: some View {
    VStack(alignment: .leading) {
      Text("朗读可见学习文本；不使用麦克风，低龄默认慢速")
      Picker("明确选择朗读内容", selection: $selected) {
        Text("请选择").tag("")
        ForEach(sources.keys.sorted(), id: \.self) { Text($0).tag($0) }
      }
      Slider(value: $speed, in: 0.2...0.7).accessibilityLabel("朗读速度")
      Button("朗读所选文本") {
        stop()
        let token = generation
        let speechToken = speech.generation
        Task { @MainActor in
          guard await sameAccount() else {
            stop()
            return
          }
          guard token == generation, speechToken == speech.generation else { return }
          status =
            speech.speak(visibleText: sources[selected] ?? "", speed: speed)
            ? "正在朗读；可随时停止" : "语音引擎不可用，请阅读文本"
        }
      }.disabled(sources[selected] == nil)
      Button("停止朗读") { stop() }
      Text(status)
      Text(sources[selected] ?? "").textSelection(.enabled)
    }
    .onDisappear { stop() }
    .onChange(of: scenePhase) { phase in if phase != .active { stop() } }
    .onChange(of: sources) { _ in stop() }
    .onChange(of: selected) { _ in stop() }
    .onChange(of: speed) { _ in stop() }
    .task {
      while !Task.isCancelled {
        do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { break }
        if !(await sameAccount()) { stop() }
      }
    }
  }
}
