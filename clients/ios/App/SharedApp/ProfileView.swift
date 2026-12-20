import SwiftUI
import ExercitareClientCore

/// 个人资料：加载当前资料，编辑昵称（≤50）与年级（1-12），PATCH /users/me。
/// 头像依赖 STS 直传 + avatar_url 回填，本期不提供。
struct ProfileView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var nickname = ""
    @State private var grade = 0
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var message: String?
    @State private var isError = false

    var body: some View {
        Form {
            if isLoading {
                ProgressView()
            } else {
                Section("资料") {
                    TextField("昵称", text: $nickname)
                    Picker("年级", selection: $grade) {
                        Text("请选择年级").tag(0)
                        ForEach(Array(ProfileValidation.gradeRange), id: \.self) { Text("\($0) 年级").tag($0) }
                    }
                }
                if let message {
                    Text(message).foregroundStyle(isError ? .red : .green)
                }
                Button(isSaving ? "保存中…" : "保存") { Task { await save() } }
                    .disabled(isSaving || !ProfileValidation.gradeRange.contains(grade))
            }
        }
        .navigationTitle("个人资料")
        .task { await load() }
    }

    private func load() async {
        defer { isLoading = false }
        do {
            let user = try await env.profile.load()
            nickname = user.nickname ?? ""
            if let g = user.grade, ProfileValidation.gradeRange.contains(g) { grade = g }
        } catch {
            isError = true
            message = error.localizedDescription
        }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            let user = try await env.profile.update(nickname: nickname, grade: grade)
            nickname = user.nickname ?? nickname
            isError = false
            message = "资料已保存"
        } catch {
            isError = true
            message = error.localizedDescription
        }
    }
}
