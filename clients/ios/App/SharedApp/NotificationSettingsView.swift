import ExercitareClientCore
import SwiftUI

/// 通知偏好与免打扰（GET/PUT /notifications/preferences，仅在线）。
struct NotificationSettingsView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var prefs = NotificationPreferences()
    @State private var quietEnabled = false
    @State private var start = Self.date(minutes: 22 * 60)
    @State private var end = Self.date(minutes: 7 * 60)
    @State private var timezone = QuietHours.deviceTimezone
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var savedNotice = false

    private static func date(minutes: Int) -> Date {
        Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
    }

    private static func minutes(_ date: Date) -> Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    private var quietHours: QuietHours {
        QuietHours(start: QuietHours.format(minutes: Self.minutes(start)),
                   end: QuietHours.format(minutes: Self.minutes(end)), timezone: timezone)
    }

    var body: some View {
        Form {
            Section {
                ForEach(NotificationCategory.allCases, id: \.self) { category in
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle(category.title, isOn: Binding(
                            get: { prefs[category] }, set: { prefs[category] = $0 }))
                        Text(category.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: { Text("通知类别") }

            Section {
                Toggle("免打扰", isOn: $quietEnabled)
                if quietEnabled {
                    DatePicker("开始", selection: $start, displayedComponents: .hourAndMinute)
                        .accessibilityLabel("免打扰开始时间")
                    DatePicker("结束", selection: $end, displayedComponents: .hourAndMinute)
                        .accessibilityLabel(quietHours.crossesMidnight ? "免打扰结束时间，次日" : "免打扰结束时间")
                    TextField("时区（IANA，如 Asia/Shanghai）", text: $timezone)
                        .autocorrectionDisabled()
                    if quietHours.crossesMidnight {
                        Text("结束时间在次日（跨午夜）").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("免打扰期间：系统通知会被丢弃；复习与作业通知延后到免打扰结束后发送。")
            }

            if let errorMessage {
                Section { Text(errorMessage).foregroundStyle(.red) }
            }
            if savedNotice {
                Section { Label("已保存", systemImage: "checkmark.circle").foregroundStyle(.green) }
            }
            Section {
                Button(isSaving ? "保存中…" : "保存") { Task { await save() } }
                    .disabled(isSaving || isLoading)
            }
        }
        .navigationTitle("通知与免打扰")
        .task { await load() }
    }

    private func apply(_ loaded: NotificationPreferences) {
        prefs = loaded
        quietEnabled = loaded.quietHours != nil
        if let q = loaded.quietHours {
            if let s = q.startMinutes { start = Self.date(minutes: s) }
            if let e = q.endMinutes { end = Self.date(minutes: e) }
            timezone = q.timezone
        }
    }

    private func load() async {
        defer { isLoading = false }
        do {
            apply(try await env.org.getNotificationPreferences())
            errorMessage = nil
        } catch {
            errorMessage = NotificationErrorMessages.message(for: error)
        }
    }

    private func save() async {
        savedNotice = false
        var body = prefs
        body.quietHours = quietEnabled ? quietHours : nil
        if let invalid = body.quietHours?.validate() {
            errorMessage = NotificationErrorMessages.message(for: invalid)
            return
        }
        isSaving = true
        defer { isSaving = false }
        do {
            apply(try await env.org.putNotificationPreferences(body))
            errorMessage = nil
            savedNotice = true
        } catch {
            errorMessage = NotificationErrorMessages.message(for: error)
        }
    }
}
