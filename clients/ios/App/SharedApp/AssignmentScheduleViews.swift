import ExercitareClientCore
import SwiftUI

/// 提醒偏移编辑：最多 3 个，每项 1..168 小时。
struct ReminderOffsetsEditor: View {
    @Binding var offsets: [Int]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("提醒（最多 \(ReminderOffsets.maxCount) 个，不选则不提醒）").font(.subheadline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84))], alignment: .leading, spacing: 6) {
                ForEach(ReminderOffsets.choices, id: \.self) { hours in
                    let on = offsets.contains(hours)
                    let full = !on && offsets.count >= ReminderOffsets.maxCount
                    Button {
                        if on { offsets.removeAll { $0 == hours } } else { offsets.append(hours) }
                        offsets = ReminderOffsets.normalized(offsets)
                    } label: {
                        Text(ReminderOffsets.label(hours).replacingOccurrences(of: "提前 ", with: ""))
                            .font(.caption)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(on ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(full)
                    .accessibilityLabel(ReminderOffsets.label(hours))
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }
}

/// 编辑截止与提醒（PATCH /assignments/{id}）
struct EditAssignmentScheduleView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let assignment: Assignment
    let onSaved: (Assignment) -> Void
    @State private var hasDue = false
    @State private var dueAt = Date().addingTimeInterval(86_400)
    @State private var offsets: [Int] = []
    @State private var isBusy = false
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section("截止时间") {
                Toggle("设置截止时间", isOn: $hasDue)
                if hasDue { DatePicker("截止", selection: $dueAt, in: Date()..., displayedComponents: [.date, .hourAndMinute]) }
            }
            Section("提醒") {
                ReminderOffsetsEditor(offsets: $offsets).disabled(!hasDue)
                if !hasDue { Text("清除截止时间后提醒将不再发送").font(.caption).foregroundStyle(.secondary) }
            }
            if let errorMessage { Section { Text(errorMessage).foregroundStyle(.red) } }
            Section {
                Button(isBusy ? "保存中…" : "保存") { Task { await save() } }.disabled(isBusy)
            }
        }
        .navigationTitle("编辑截止与提醒")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        .onAppear {
            hasDue = assignment.dueAt != nil
            if let due = assignment.dueAt, due > Date() { dueAt = due }
            offsets = assignment.reminderOffsetsHours ?? ReminderOffsets.default
        }
    }

    private func save() async {
        isBusy = true
        defer { isBusy = false }
        if let message = AssignmentDue.validate(hasDue ? dueAt : nil) {
            errorMessage = message
            return
        }
        let body = UpdateAssignmentRequest(
            due: hasDue ? .set(dueAt) : .clear,
            reminderOffsetsHours: hasDue ? ReminderOffsets.normalized(offsets) : nil)
        do {
            onSaved(try await env.org.updateAssignment(id: assignment.id, body))
            dismiss()
        } catch {
            errorMessage = OrgErrorMessages.message(for: error)
        }
    }
}
