import ExercitareClientCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct ProtectedImageView: View {
    @EnvironmentObject private var env: AppEnvironment
    let reference: String
    @State private var data: Data?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if let data {
                #if canImport(UIKit)
                if let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFit()
                }
                #elseif canImport(AppKit)
                if let image = NSImage(data: data) {
                    Image(nsImage: image).resizable().scaledToFit()
                }
                #endif
            } else if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            } else {
                ProgressView()
            }
        }
        .task(id: reference) { await load() }
    }

    private func load() async {
        guard let notebook = env.notebook, let scope = await env.notebook?.notebookScope() else { return }
        do { data = try await notebook.notebookImage(reference: reference, scope: scope) }
        catch { errorMessage = "图片加载失败：\(error.localizedDescription)" }
    }
}
