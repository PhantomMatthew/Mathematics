import Foundation
import ExercitareClientCore
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
  import UIKit
#else
  import AppKit
#endif

private struct SheetRegion: Identifiable {
  let id = UUID()
  var x = "0"
  var y = "0"
  var width = "1"
  var height = "1"
  var selected = true
  var image: Data?
  var confidence = 0.0
  var imported: Mistake?

  var json: JSONValue {
    get throws {
      var result: [String: JSONValue] = [:]
      for (key, text) in [("x", x), ("y", y), ("width", width), ("height", height)] {
        guard let value = Double(text), value.isFinite, (0...1).contains(value) else {
          throw NotebookInput.InputError.invalid("坐标比例 0–1")
        }
        result[key] = .number(value)
      }
      return .object(result)
    }
  }
}

struct SheetImportView: View {
  @EnvironmentObject private var env: AppEnvironment
  @State private var original: Data?
  @State private var fileExtension = "jpg"
  @State private var contentType = "image/jpeg"
  @State private var regions: [SheetRegion] = []
  @State private var rotation = 0
  @State private var deskew = 0.0
  @State private var subjectID = ""
  @State private var current = false
  @State private var busy = false
  @State private var error: String?
  @State private var warnings: [String] = []
  @State private var importing = false
  @State private var confirming = false
  private var hasImported: Bool { regions.contains { $0.imported != nil } }

  var body: some View {
    Form {
      Section {
        Text("在线几何裁切，不加入离线上传队列。空白建议不理解题意；请人工核对所有选区，保留页面直到完成。")
        if busy { ProgressView() }
        if let error { Text(error).foregroundStyle(.red) }
        Button("选择整页图片文件") { importing = true }.disabled(busy || hasImported)
        if let original {
          preview(original).frame(height: 280).rotationEffect(.degrees(Double(rotation)))
          Button("顺时针旋转 90°（当前 \(rotation)°）") {
            rotation = (rotation + 90) % 360
            current = false
          }.disabled(busy || hasImported)
          Text("纠斜 \(deskew, specifier: "%.1f")°")
          Slider(value: $deskew, in: -15...15, step: 0.5).disabled(busy || hasImported)
            .onChange(of: deskew) { _ in current = false }
          Button("按空白建议选区 / 重试") { segment(autoSplit: true) }.disabled(busy || hasImported)
          Button("添加人工选区") {
            regions.append(SheetRegion())
            current = false
          }.disabled(busy || hasImported)
          Text("坐标为旋转 / 纠斜后整页比例 0–1，x/y 是左上角。修改后请重新生成预览。")
        }
      }
      ForEach($regions) { $region in
        Section("人工核对选区") {
          Toggle("导入此选区", isOn: $region.selected).disabled(busy || region.imported != nil)
          if let image = region.image { preview(image).frame(height: 180) }
          if region.confidence < 0.8 {
            Text("低置信度几何建议，可能裁断题目，请调整。不是识别准确率。").foregroundStyle(.orange)
          }
          TextField("x（0–1）", text: $region.x).disabled(busy || hasImported).onChange(of: region.x)
          { _ in current = false }
          TextField("y（0–1）", text: $region.y).disabled(busy || hasImported).onChange(of: region.y)
          { _ in current = false }
          TextField("width（0–1）", text: $region.width).disabled(busy || hasImported).onChange(
            of: region.width
          ) { _ in current = false }
          TextField("height（0–1）", text: $region.height).disabled(busy || hasImported).onChange(
            of: region.height
          ) { _ in current = false }
          if let mistake = region.imported {
            NavigationLink("已导入：原有 OCR 编辑与确认") { CaptureView(initialMistake: mistake) }
          }
        }
      }
      Section {
        ForEach(Array(warnings.enumerated()), id: \.offset) { _, value in Text("提醒：\(value)") }
        Button("按人工区域重新生成裁切预览") { segment(autoSplit: false) }
          .disabled(busy || regions.isEmpty || hasImported)
        TextField("学科 ID（与原有目录一致）", text: $subjectID)
        Button("确认选择并导入 / 重试（完成 \(regions.filter { $0.imported != nil }.count)）") {
          confirming = true
        }
        .disabled(busy || !current || !regions.contains { $0.selected })
        Text("每题图片顺序：裁切图、整页原图。请在原有 OCR 编辑页核对后确认。")
      }
    }
    .navigationTitle("整页试卷导入")
    .controlSize(.large)
    .interactiveDismissDisabled(busy || original != nil)
    .alert("确认裁切选择", isPresented: $confirming) {
      Button("取消", role: .cancel) {}
      Button("确认导入") { importSelected() }
    } message: {
      Text("将导入 \(regions.filter { $0.selected }.count) 个区域，每题保留原图。这是几何裁切，不是语义分题或识别准确率。请确认题目完整。")
    }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.jpeg, .png]) { result in
      do {
        let url = try result.get()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        original = try Data(contentsOf: url)
        fileExtension = url.pathExtension.lowercased()
        if fileExtension == "jpeg" { fileExtension = "jpg" }
        contentType = UTType(filenameExtension: fileExtension)?.preferredMIMEType ?? "image/jpeg"
        regions = []
        rotation = 0
        deskew = 0
        current = false
        error = nil
      } catch { self.error = "读取失败：\(error.localizedDescription)" }
    }
  }
  @ViewBuilder private func preview(_ data: Data) -> some View {
    #if os(iOS)
      if let image = UIImage(data: data) {
        Image(uiImage: image).resizable().scaledToFit().accessibilityLabel("整页或裁切预览")
      }
    #else
      if let image = NSImage(data: data) {
        Image(nsImage: image).resizable().scaledToFit().accessibilityLabel("整页或裁切预览")
      }
    #endif
  }
  private func run(_ action: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true
    error = nil
    Task { @MainActor in
      defer { busy = false }
      do { try await action() } catch {
        self.error = "在线操作失败，原图与输入保留，请联网后重试：\(error.localizedDescription)"
      }
    }
  }
  private func segment(autoSplit: Bool) {
    run {
      guard let original, let service = env.notebook else {
        throw NotebookInput.InputError.invalid("在线服务或原图")
      }
      var cropRegions: [JSONValue] = []
      if !autoSplit { cropRegions = try regions.map { try $0.json } }
      let body: JSONValue = .object([
        "image_base64": .string(original.base64EncodedString()),
        "rotation": .int(Int64(rotation)), "deskew_degrees": .number(deskew),
        "auto_split": .bool(autoSplit), "regions": .array(cropRegions),
      ])
      let response = try await service.notebookRequest(
        path: "/captures/segment", method: "POST", body: body)
      var updated: [SheetRegion] = []
      if case .array(let values)? = response["regions"] {
        for value in values {
          var region = SheetRegion()
          region.x = String(value["x"]?.doubleValue ?? 0)
          region.y = String(value["y"]?.doubleValue ?? 0)
          region.width = String(value["width"]?.doubleValue ?? 1)
          region.height = String(value["height"]?.doubleValue ?? 1)
          region.confidence = value["confidence"]?.doubleValue ?? 0
          region.image = Data(base64Encoded: value["image_base64"]?.stringValue ?? "")
          updated.append(region)
        }
      }
      regions = updated
      current = true
      if case .array(let values)? = response["warnings"] {
        warnings = values.compactMap(\.stringValue)
      }
    }
  }
  private func importSelected() {
    run {
      guard let original, let subject = Int(subjectID),
        let capture = env.capture as? any SheetCaptureService
      else { throw NotebookInput.InputError.invalid("学科 ID、原图或在线服务") }
      for index in regions.indices where regions[index].selected && regions[index].imported == nil {
        guard let crop = regions[index].image else {
          throw NotebookInput.InputError.invalid("请重新生成裁切预览")
        }
        let mistake = try await capture.createSheetMistake(
          id: regions[index].id, subjectID: subject, crop: crop,
          original: original, originalExtension: fileExtension, originalContentType: contentType)
        regions[index].imported = mistake
      }
    }
  }
}
