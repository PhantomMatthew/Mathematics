import ExercitareClientCore
import SwiftUI

private struct MnemonicLineModel: Hashable {
    let text: String
    let meaning: String

    init?(_ json: JSONValue) {
        guard let text = json["text"]?.stringValue, let meaning = json["meaning"]?.stringValue else { return nil }
        self.text = text
        self.meaning = meaning
    }
}

private struct MnemonicContentModel: Hashable {
    let id: String
    let status: String
    let title: String
    let strategy: String
    let lines: [MnemonicLineModel]
    let cautions: [String]
    let cards: [JSONValue]
    let body: JSONValue
    let sourceTitle: String
    let sourceURL: String
    let license: String
    let changeNote: String
    let aiAssistance: JSONValue?

    init?(_ json: JSONValue) {
        guard let body = json["mnemonic"], let title = body["title"]?.stringValue,
              let strategy = body["strategy"]?.stringValue,
              let sourceTitle = json["source_title"]?.stringValue,
              let license = json["license"]?.stringValue else { return nil }
        id = json["id"]?.stringValue ?? ""
        status = json["status"]?.stringValue ?? ""
        self.title = title
        self.strategy = strategy
        self.body = body
        self.sourceTitle = sourceTitle
        sourceURL = json["source_url"]?.stringValue ?? ""
        self.license = license
        changeNote = json["change_note"]?.stringValue ?? ""
        lines = body["lines"]?.arrayValue?.compactMap(MnemonicLineModel.init) ?? []
        cautions = body["cautions"]?.arrayValue?.compactMap(\.stringValue) ?? []
        cards = body["recall_cards"]?.arrayValue ?? []
        aiAssistance = body["ai_assistance"]
    }

    var saveJSON: JSONValue {
        var fields: [String: JSONValue] = [
            "mnemonic": body, "source_title": .string(sourceTitle), "license": .string(license),
        ]
        if !sourceURL.isEmpty { fields["source_url"] = .string(sourceURL) }
        if !changeNote.isEmpty { fields["change_note"] = .string(changeNote) }
        return .object(fields)
    }
}

private struct MnemonicPreview: Identifiable {
    let id = UUID()
    let value: JSONValue
}

struct MnemonicView: View {
    @EnvironmentObject private var env: AppEnvironment
    let pointID: Int64
    private let strategies = ["rhyme", "chunking", "comparison", "story", "association"]
    private let strategyNames = ["口诀押韵", "分块记忆", "对比辨析", "故事联想", "形象联想"]

    @State private var published: [MnemonicContentModel] = []
    @State private var current: MnemonicContentModel?
    @State private var strategy = "rhyme"
    @State private var stage = 0
    @State private var answer = ""
    @State private var showAnswer = false
    @State private var delayBucket = "same_day"
    @State private var preview: MnemonicPreview?
    @State private var busy = false
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var notice: String?

    var body: some View {
        List {
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            }
            if let notice {
                Text(notice).foregroundStyle(.secondary)
            }
            if loading {
                ProgressView()
            } else {
                if !published.isEmpty {
                    Picker("已审核助记", selection: Binding(
                        get: { current?.id ?? "" },
                        set: { id in
                            if let selected = published.first(where: { $0.id == id }) { select(selected) }
                        }
                    )) {
                        ForEach(published, id: \.id) { item in
                            Text(item.title).tag(item.id)
                        }
                    }
                } else {
                    Text("暂无已审核助记，可生成个人草稿后提交独立审核")
                        .foregroundStyle(.secondary)
                }
                Picker("助记策略", selection: $strategy) {
                    ForEach(Array(strategies.enumerated()), id: \.offset) { index, value in
                        Text(strategyNames[index]).tag(value)
                    }
                }
                .disabled(busy)
                Button("生成个人草稿") { Task { await generate() } }
                    .disabled(busy || env.notebook == nil)
                if env.notebook == nil {
                    Text("当前环境需要在线服务").foregroundStyle(.secondary)
                }
                if let current {
                    Section(current.title) {
                        if current.aiAssistance != nil {
                            Text("AI 辅助生成 · 未经专业审核").foregroundStyle(.secondary)
                        }
                        recallView(current)
                    }
                    if current.id.isEmpty {
                        Button("保存为个人草稿") { Task { await save() } }.disabled(busy)
                    }
                    Button("做一道应用练习") { Task { await startPractice() } }.disabled(busy)
                }
            }
        }
        .navigationTitle("知识点助记")
        .task(id: pointID) { await load() }
        .sheet(item: $preview) { item in
            let value = item.value
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("确认发送给模型").font(.title2.bold())
                        Text("Provider：\(value["provider"]?.stringValue ?? "")")
                        Text("模型：\(value["model"]?.stringValue ?? "")")
                        Text("仅发送下方预览内容，请确认其中没有个人敏感信息。")
                        Text(String(describing: value["messages"] ?? .null))
                            .textSelection(.enabled)
                        HStack {
                            Button("取消") { preview = nil }
                            Spacer()
                            Button("确认生成") {
                                let currentPreview = value
                                preview = nil
                                Task { await finishGenerate(currentPreview) }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding()
                }
            }
        }
    }

    @ViewBuilder
    private func recallView(_ value: MnemonicContentModel) -> some View {
        let cue = value.cards.first?["cue"]?.stringValue ?? "先复述这个知识点"
        switch stage {
        case 0:
            Text("先独立回想：\(cue)")
            Button("需要一点提示") { stage = 1 }
        case 1:
            Text(value.lines.first?.text ?? "先回想定义和适用条件")
            Button("展开完整助记") { stage = 2 }
        case 2:
            ForEach(value.lines, id: \.self) { line in
                VStack(alignment: .leading, spacing: 4) {
                    Text(line.text).font(.headline)
                    Text(line.meaning).foregroundStyle(.secondary)
                }
            }
            ForEach(value.cautions, id: \.self) { Text("注意：\($0)").foregroundStyle(.secondary) }
            Button("遮住并重建") { stage = 3 }
        default:
            Text(cue)
            TextField("写下你的回忆", text: $answer, axis: .vertical)
                .textFieldStyle(.roundedBorder)
            Button("核对参考答案") { showAnswer = true }
            if showAnswer {
                Text("参考答案：\(value.cards.first?["answer"]?.stringValue ?? "请对照知识点原文")")
                    .textSelection(.enabled)
                Picker("距离上次回忆", selection: $delayBucket) {
                    Text("当天").tag("same_day")
                    Text("1–3 天").tag("1_3_days")
                    Text("4–7 天").tag("4_7_days")
                    Text("8 天以上").tag("8_plus")
                }
                HStack {
                    Button("记住了") { Task { await recordRecall("remembered") } }
                    Button("模糊") { Task { await recordRecall("fuzzy") } }
                    Button("忘记了") { Task { await recordRecall("forgot") } }
                }
            }
        }
    }

    private func select(_ value: MnemonicContentModel) {
        current = value
        stage = 0
        answer = ""
        showAnswer = false
    }

    private func call(_ path: String, method: String = "GET", body: JSONValue? = nil) async throws -> JSONValue {
        guard let notebook = env.notebook else { throw URLError(.networkConnectionLost) }
        return try await notebook.notebookRequest(path: path, method: method, body: body)
    }

    private func load() async {
        loading = true
        errorMessage = nil
        do {
            let result = try await call("/knowledge/content?kind=mnemonic&kp_id=\(pointID)&scope=published")
            published = result["items"]?.arrayValue?.compactMap(MnemonicContentModel.init) ?? []
            if let first = published.first { select(first) }
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
        loading = false
    }

    private func generate() async {
        guard !busy else { return }
        busy = true
        errorMessage = nil
        do {
            let result = try await call("/learning/mnemonics/preview", method: "POST", body: .object([
                "kp_id": .number(Double(pointID)), "strategy": .string(strategy),
            ]))
            preview = MnemonicPreview(value: result)
        } catch {
            errorMessage = error.localizedDescription
        }
        busy = false
    }

    private func finishGenerate(_ value: JSONValue) async {
        busy = true
        do {
            let result = try await call("/learning/mnemonics/generate", method: "POST", body: .object([
                "kp_id": .number(Double(pointID)), "strategy": .string(strategy),
                "request_id": .string(UUID().uuidString.lowercased()),
                "preview_token": value["preview_token"] ?? .null,
                "external_consent": .bool(true),
            ]))
            if let generated = result["contribution"].flatMap(MnemonicContentModel.init) {
                select(generated)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        busy = false
    }

    private func save() async {
        guard let current, current.id.isEmpty, let payload = Optional(current.saveJSON) else { return }
        busy = true
        do {
            guard var fields = payload.objectValue else { return }
            fields["id"] = .string(UUID().uuidString.lowercased())
            fields["kp_id"] = .number(Double(pointID))
            fields["kind"] = .string("mnemonic")
            let result = try await call("/knowledge/content", method: "POST", body: .object(fields))
            if let saved = MnemonicContentModel(result) {
                select(saved)
                notice = "已保存为个人草稿，可提交独立审核"
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        busy = false
    }

    private func recordRecall(_ result: String) async {
        guard let current, !current.id.isEmpty else {
            notice = "先保存草稿，再记录回忆结果"
            return
        }
        do {
            let preferences = try await call("/learning/analytics/preferences")
            guard preferences["mnemonic_recalls_enabled"]?.boolValue == true else {
                notice = "已记录本页自评；未开启助记回忆分析，不上传"
                return
            }
            let response = try await call("/learning/mnemonics/recalls", method: "POST", body: .object([
                "id": .string(UUID().uuidString.lowercased()),
                "device_id": .string(DeviceID.current.uuidString.lowercased()),
                "consent_revision": preferences["revision"] ?? .null,
                "content_id": .string(current.id),
                "strategy": .string(current.strategy),
                "delay_bucket": .string(delayBucket),
                "result": .string(result),
                "hints_used": .bool(stage != 0),
                "occurred_at": .string(ISO8601DateFormatter().string(from: Date())),
            ]))
            notice = response["accepted"]?.boolValue == true ? "回忆结果已记录，不影响掌握度" : "本次回忆未重复上传"
        } catch {
            notice = "回忆上传失败，学习记录不受影响"
        }
    }

    private func startPractice() async {
        busy = true
        do {
            _ = try await env.practice.createSet(source: .kp, mistakeIDs: nil, kpID: pointID, perMistake: 1, timeLimitS: nil)
            env.selectedTab = .practice
        } catch {
            errorMessage = error.localizedDescription
        }
        busy = false
    }
}

