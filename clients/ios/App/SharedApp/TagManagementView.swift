import SwiftUI
import ExercitareClientCore

/// 标签管理弹层：列表（系统预置标注「系统」，只读）+ 新建（名称 ≤30 字符）+
/// 重命名 + 删除。变更离线优先：本地库落库 PENDING + mutation 入队
/// （entity_type="tag"，payload 对齐服务端 tagPayload），上行由
/// SyncScheduler 30s 防抖驱动（§9.1）。
@MainActor
final class TagManagementViewModel: ObservableObject {
    @Published private(set) var tags: [Tag] = []
    @Published var newName = ""
    @Published var errorMessage: String?
    /// 重命名目标（弹出重命名 sheet）
    @Published var renaming: Tag?
    /// 删除目标（弹确认框）
    @Published var deleting: Tag?

    private let service: TagService
    private let mistakes: MistakeService?
    @Published private(set) var counts: [UUID: Int] = [:]
    var hasLocalCounts: Bool { mistakes != nil && loadedCounts }
    private var loadedCounts = false

    init(service: TagService, mistakes: MistakeService? = nil) {
        self.service = service
        self.mistakes = mistakes
    }

    var customCount: Int { tags.filter { !$0.isSystem }.count }
    var atLimit: Bool { customCount >= TagRules.maxTagsPerUser }

    /// 名称预校验（trim 后 1-20 字符、无控制字符，与服务端一致；store 层会再兜底）
    static func validate(name: String) -> String? {
        TagRules.normalizedName(name)
    }

    func load() {
        Task {
            do {
                tags = try await service.list()
                if let mistakes {
                    counts = TagCounts.unarchived(try await mistakes.list())
                    loadedCounts = true
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func create() {
        guard let name = Self.validate(name: newName) else {
            errorMessage = TagRules.codeMessages["TAG_NAME_INVALID"]
            return
        }
        errorMessage = nil
        Task {
            do {
                try await service.create(name: name)
                newName = ""
                tags = try await service.list()
            } catch {
                errorMessage = "新建失败：\(error.localizedDescription)"
            }
        }
    }

    func rename(_ id: UUID, to name: String) {
        guard let trimmed = Self.validate(name: name) else {
            errorMessage = TagRules.codeMessages["TAG_NAME_INVALID"]
            return
        }
        errorMessage = nil
        Task {
            do {
                try await service.rename(id: id, name: trimmed)
                tags = try await service.list()
            } catch {
                errorMessage = "重命名失败：\(error.localizedDescription)"
            }
        }
    }

    /// 删除：错题上的引用由服务端 mistake_tags 关联语义处理，
    /// 本地错题列表经下次下行对齐（简单处理，见 SYNC_PROTOCOL.md §6.1 集合语义）
    func delete(_ id: UUID) {
        errorMessage = nil
        Task {
            do {
                try await service.delete(id: id)
                tags = try await service.list()
            } catch {
                errorMessage = "删除失败：\(error.localizedDescription)"
            }
        }
    }
}

struct TagManagementView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var vm: TagManagementViewModel?

    var body: some View {
        NavigationStack {
            Group {
                if let vm {
                    TagManagementContent(vm: vm)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("标签管理")
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            if vm == nil {
                let viewModel = TagManagementViewModel(service: env.tags, mistakes: env.mistakes)
                vm = viewModel
                viewModel.load()
            }
        }
    }
}

private struct TagManagementContent: View {
    @ObservedObject var vm: TagManagementViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                HStack(spacing: 8) {
                    TextField("新标签名称（≤20 字符）", text: $vm.newName)
                        .onSubmit { vm.create() }
                    Button("添加") { vm.create() }
                        .disabled(TagManagementViewModel.validate(name: vm.newName) == nil || vm.atLimit)
                }
            } footer: {
                Text(vm.atLimit
                     ? "自定义标签已达上限（\(TagRules.maxTagsPerUser) 个），请先删除不用的标签"
                     : "已创建 \(vm.customCount)/\(TagRules.maxTagsPerUser) 个自定义标签；名称不区分大小写，不可重复")
            }

            Section("全部标签（数字为未归档错题数）") {
                ForEach(vm.tags) { tag in
                    HStack(spacing: 8) {
                        Text(tag.name)
                        if let count = vm.counts[tag.id] ?? (vm.hasLocalCounts ? 0 : nil) {
                            Text("\(count)").font(.caption).foregroundStyle(.secondary)
                                .accessibilityLabel("\(count) 道未归档错题")
                        }
                        if tag.isSystem {
                            Text("系统")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.15))
                                .clipShape(Capsule())
                        }
                        Spacer()
                        // 系统预置标签只下行（§7）：禁用编辑删除
                        Button("重命名") { vm.renaming = tag }
                            .buttonStyle(.borderless)
                            .disabled(tag.isSystem)
                        Button("删除") { vm.deleting = tag }
                            .buttonStyle(.borderless)
                            .foregroundStyle(tag.isSystem ? Color.secondary : Color.red)
                            .disabled(tag.isSystem)
                    }
                }
            }
        }
        .overlay {
            if vm.tags.isEmpty {
                EmptyStateView(
                    title: "还没有标签",
                    systemImage: "tag",
                    description: "新建标签后可在错题编辑中打标、在列表页筛选"
                )
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("完成") { dismiss() }
            }
        }
        .sheet(item: $vm.renaming) { tag in
            TagRenameView(tag: tag) { name in
                vm.rename(tag.id, to: name)
            }
        }
        .alert("删除标签", isPresented: deleteConfirmPresented, presenting: vm.deleting) { tag in
            Button("删除", role: .destructive) { vm.delete(tag.id) }
            Button("取消", role: .cancel) {}
        } message: { tag in
            Text("删除「\(tag.name)」后将从所有错题移除该标签")
        }
        .alert("提示", isPresented: errorPresented) {
            Button("好", role: .cancel) { vm.errorMessage = nil }
        } message: {
            Text(vm.errorMessage ?? "")
        }
    }

    private var deleteConfirmPresented: Binding<Bool> {
        Binding(
            get: { vm.deleting != nil },
            set: { if !$0 { vm.deleting = nil } }
        )
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { vm.errorMessage != nil },
            set: { if !$0 { vm.errorMessage = nil } }
        )
    }
}

/// 重命名弹层（名称 1-30 字符，服务端 VARCHAR(30)）
private struct TagRenameView: View {
    let tag: Tag
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String

    init(tag: Tag, onSave: @escaping (String) -> Void) {
        self.tag = tag
        self.onSave = onSave
        _name = State(initialValue: tag.name)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("标签名称") {
                    TextField("名称（≤20 字符）", text: $name)
                }
            }
            .navigationTitle("重命名标签")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(name)
                        dismiss()
                    }
                    .disabled(TagManagementViewModel.validate(name: name) == nil)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

#Preview {
    TagManagementView().environmentObject(AppEnvironment.mock)
}
