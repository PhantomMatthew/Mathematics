import SwiftUI

// MARK: - 设置

struct ZYSettingsPage: View {
    @EnvironmentObject private var s: ZYStore
    @State private var name = ""
    @State private var grade = "高二"

    var body: some View {
        ZYScroll {
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 16) { profile; textbook; ai; }.frame(maxWidth: .infinity)
                VStack(spacing: 16) { notify; data; account }.frame(maxWidth: .infinity)
            }
        }
        .onAppear { name = s.user.name; grade = s.user.grade }
    }

    private func card<C: View>(_ symbol: String, _ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label { Text(verbatim: title).font(ZY.font(15.5, .semibold)) } icon: { Image(systemName: symbol).foregroundStyle(ZY.blue) }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading).zyCard()
    }

    private func row<T: View>(_ title: String, _ sub: String, @ViewBuilder _ trailing: () -> T) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 0) { Text(verbatim: title).font(ZY.font(14, .semibold)); Text(verbatim: sub).font(ZY.font(12.5)).foregroundStyle(ZY.sub) }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.vertical, 8).overlay(alignment: .top) { Rectangle().fill(ZY.line).frame(height: 1) }
    }

    private func toggle(_ on: Binding<Bool>, _ label: String) -> some View {
        Toggle("", isOn: on).toggleStyle(ZYSwitchStyle()).labelsHidden().accessibilityLabel(label)
    }

    private var profile: some View {
        card("person.2", "个人资料") {
            HStack(spacing: 14) {
                ZYAvatar(size: 60)
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: "头像").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
                    HStack(spacing: 8) {
                        ForEach(0..<ZYAvatar.gradientCount, id: \.self) { i in
                            Button { s.user.avatar = i; s.user.image = nil; s.touch() } label: {
                                Circle().fill(LinearGradient(colors: ZYAvatar.gradient(i), startPoint: .topLeading, endPoint: .bottomTrailing)).frame(width: 30, height: 30)
                                    .overlay(Circle().stroke(.white, lineWidth: 3)).overlay(Circle().stroke(s.user.image == nil && s.user.avatar == i ? ZY.blue : ZY.line, lineWidth: 1.5).padding(-2))
                            }
                            .buttonStyle(.plain).accessibilityLabel("头像颜色 \(i + 1)")
                        }
                        Button { s.pickAvatar() } label: { Label("上传图片", systemImage: "photo") }.buttonStyle(.zy(.normal, small: true))
                    }
                }
            }
            HStack(spacing: 12) {
                ZYLabeled(title: "昵称") { TextField("", text: $name).zyField() }
                ZYLabeled(title: "年级") { ZYSelect(options: ["高一", "高二", "高三"].map { ($0, $0) }, selection: $grade) }
            }
            ZYLabeled(title: "手机号") { Text(verbatim: "\(s.user.phone.prefix(3))****\(s.user.phone.suffix(4))").font(ZY.font(14)).padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 42, alignment: .leading).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ZY.field)).foregroundStyle(ZY.sub) }
            HStack { Spacer(); Button("保存资料") {
                let n = name.trimmingCharacters(in: .whitespaces)
                if n.isEmpty { s.toast("昵称不能为空"); return }
                s.user.name = n; s.user.grade = grade; s.touch(); s.toast("资料已保存")
            }.buttonStyle(.zy(.primary)) }
        }
    }

    private var textbook: some View {
        card("books.vertical", "教材版本") {
            ZYLabeled(title: "当前教材") { ZYSelect(options: ["人教 A 版", "人教 B 版", "北师大版", "苏教版"].map { ($0, $0) }, selection: Binding(get: { s.user.book }, set: { s.user.book = $0; s.touch(); s.toast("已切换教材版本") })) }
            Text(verbatim: "知识点目录和教材章节按所选版本排列。演示原型只保存这个选择。").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
        }
    }

    private var ai: some View {
        let r = s.route(.tutor)
        return card("cpu", "AI 模型") {
            row("辅导对话", "\(r.label) · " + (r.cloud ? "内容会发送到服务商" : "内容不离开这台 Mac")) { EmptyView() }
            row("今日用量", "\(s.usedAI) / \(s.quota) 次") { EmptyView() }
            Button { s.go(.models) } label: { Label("打开模型设置", systemImage: "cpu").frame(maxWidth: .infinity) }.buttonStyle(.zy(.primary, wide: true))
            Text(verbatim: "服务商与密钥、每项任务用哪个模型、知识库索引、用量和隐私，都在模型设置里。").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
        }
    }

    private var notify: some View {
        card("bell", "通知与免打扰") {
            row("复习提醒", "错题到期时提醒") { toggle($s.notifyReview, "复习提醒") }
            row("作业通知", "新作业和截止提醒") { toggle($s.notifyAssign, "作业通知") }
            row("系统消息", "同步结果与版本更新") { toggle($s.notifySystem, "系统消息") }
            row("免打扰", "这段时间内不推送通知") { toggle($s.quietHours, "免打扰") }
            if s.quietHours {
                HStack(spacing: 12) {
                    ZYLabeled(title: "开始") { TextField("22:30", text: $s.quietStart).zyField() }
                    ZYLabeled(title: "结束") { TextField("07:00", text: $s.quietEnd).zyField() }
                }
            }
        }
    }

    private var data: some View {
        card("arrow.triangle.2.circlepath", "数据与同步") {
            row(s.syncing ? "同步中…" : "已同步", "上次同步：\(s.syncAt) · 本机数据库是唯一事实来源，离线也能使用") { Button("立即同步") { s.syncNow() }.buttonStyle(.zy(.normal, small: true)).disabled(s.syncing) }
            row("回收站", s.trash.isEmpty ? "现在是空的" : "\(s.trash.count) 项，可以恢复") { Button("打开") { s.modal = .trash }.buttonStyle(.zy(.normal, small: true)) }
            row("备份", "把错题、笔记、标签、笔记本、整卷和计划存成一个 JSON 文件") { EmptyView() }
            ZYFlow(spacing: 10, lineSpacing: 10) {
                Button { s.exportBackup() } label: { Label("导出备份", systemImage: "square.and.arrow.up") }.buttonStyle(.zy)
                Button { s.importBackup() } label: { Label("从备份恢复", systemImage: "arrow.counterclockwise") }.buttonStyle(.zy)
                Button { s.exportKind = .mistakes; s.modal = .export } label: { Label("打印错题集", systemImage: "printer") }.buttonStyle(.zy)
                Button { s.exportKind = .report; s.modal = .export } label: { Label("打印学习报告", systemImage: "chart.xyaxis.line") }.buttonStyle(.zy)
            }
        }
    }

    private var account: some View {
        card("lock", "账号") {
            row("退出登录", "本机未同步的修改会保留") { Button("退出") { s.logout() }.buttonStyle(.zy(.normal, small: true)) }
            row("注销账号", "进入 15 天冷静期，期间重新登录可以恢复") {
                Button("注销") {
                    s.confirm("注销账号？", "账号将进入 15 天冷静期。期间用同一手机号登录并确认，可以恢复全部数据；到期后数据永久删除。", label: "确认注销") {
                        s.loggedIn = false; s.toast("已申请注销，15 天内登录可以恢复")
                    }
                }.buttonStyle(.zy(.danger, small: true))
            }
        }
    }
}

// MARK: - 模型设置

struct ZYModelsPage: View {
    @EnvironmentObject private var s: ZYStore

    var body: some View {
        ZYScroll {
            VStack(alignment: .leading, spacing: 14) {
                Button { s.go(.settings) } label: { Label("返回设置", systemImage: "chevron.left") }.buttonStyle(.zy(.normal, small: true))
                HStack(alignment: .top, spacing: 16) {
                    VStack(spacing: 16) { providers; privacy }.frame(maxWidth: .infinity)
                    VStack(spacing: 16) { routes; index; usage }.frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func card<C: View>(_ symbol: String, _ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label { Text(verbatim: title).font(ZY.font(15.5, .semibold)) } icon: { Image(systemName: symbol).foregroundStyle(ZY.blue) }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading).zyCard()
    }

    private var providers: some View {
        card("cloud", "服务商") {
            ForEach(s.providers) { p in ZYProviderCard(id: p.id) }
            Text(verbatim: "密钥只留在本次打开的原型里。正式版本存入系统钥匙串，不随学习数据同步。").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
        }
    }

    private var privacy: some View {
        let anyCloud = ZYTask.allCases.contains { s.route($0).cloud }
        return card("checkmark.shield", "隐私") {
            HStack {
                VStack(alignment: .leading, spacing: 0) { Text(verbatim: "发送前预览").font(ZY.font(14, .semibold)); Text(verbatim: anyCloud ? "有任务使用云端模型，发送前始终预览" : "每次发送前先确认将要发送的内容").font(ZY.font(12.5)).foregroundStyle(ZY.sub) }
                Spacer()
                Toggle("", isOn: Binding(get: { anyCloud || s.alwaysPreview }, set: { s.alwaysPreview = $0 })).toggleStyle(ZYSwitchStyle()).labelsHidden().disabled(anyCloud).accessibilityLabel("发送前预览")
            }
            Text(verbatim: "只发送你关联的原文和问题，不带图片，也不自动带上参考答案。").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
        }
    }

    private var routes: some View {
        card("cpu", "每项任务用哪个模型") {
            ForEach(ZYTask.allCases, id: \.self) { t in
                ZYLabeled(title: t.label) {
                    ZYSelect(options: s.availableModels.map { ($0.tag, $0.label) }, selection: Binding(get: { s.routes[t]?.tag ?? "" }, set: { if let r = ZYRoute(tag: $0) { s.routes[t] = r } }))
                }
            }
            if s.crossVerifyDisabled {
                ZYNoticeBox(title: "交叉验证现在不会生效", tone: .yellow) { Text(verbatim: "验证答案的模型需要和出题的模型来自不同服务商。两者相同时，生成的练习不做二次验证。启用并配置一个云端服务商就能解决。").font(ZY.font(13.5)) }
            }
            HStack {
                VStack(alignment: .leading, spacing: 0) { Text(verbatim: "备用模型").font(ZY.font(14, .semibold)); Text(verbatim: "主模型超时或出错时自动改用").font(ZY.font(12.5)).foregroundStyle(ZY.sub) }
                Spacer()
                Toggle("", isOn: $s.fallbackOn).toggleStyle(ZYSwitchStyle()).labelsHidden().accessibilityLabel("备用模型")
            }
            if s.fallbackOn { ZYSelect(options: s.availableModels.map { ($0.tag, $0.label) }, selection: Binding(get: { s.fallback.tag }, set: { if let r = ZYRoute(tag: $0) { s.fallback = r } })) }
            ZYLabeled(title: "单次请求最长等待") { ZYSelect(options: [15, 25, 40].map { ($0, "\($0) 秒") }, selection: $s.timeout) }
        }
    }

    private var index: some View {
        card("books.vertical", "知识库索引") {
            ZYLabeled(title: "向量模型") {
                ZYSelect(options: [("lm", "LM Studio（本机）· text-embedding-qwen3-embedding-8b")] + (s.provider("qwen").ready ? [("qwen", "通义千问 · text-embedding-v3")] : []),
                         selection: Binding(get: { s.embed.model }, set: { s.embed.model = $0; s.embed.stale = true }))
            }
            if !s.provider("qwen").ready { Text(verbatim: "通义千问的向量模型需要先配置通义千问。").font(ZY.font(12)).foregroundStyle(ZY.sub) }
            HStack(spacing: 12) {
                ZYLabeled(title: "每段长度") { ZYSelect(options: [200, 400, 800].map { ($0, "约 \($0) 字") }, selection: Binding(get: { s.embed.chunk }, set: { s.embed.chunk = $0; s.embed.stale = true })) }
                ZYLabeled(title: "每次取回") { ZYSelect(options: [3, 4, 6].map { ($0, "\($0) 段") }, selection: $s.embed.topK) }
            }
            if s.embed.progress > 0 {
                ZYBar(value: Double(s.embed.progress) / 100, height: 6)
                Text(verbatim: "正在重建索引…").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: "\(s.kbChunks().count) 个段落已建立索引").font(ZY.font(14, .semibold))
                        Text(verbatim: s.embed.stale ? "向量模型或分段长度已更改，需要重建索引" : "上次更新：\(s.embed.updatedAt)").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
                    }
                    Spacer()
                    Button("重建索引") { s.reindex() }.buttonStyle(.zy(s.embed.stale ? .primary : .normal, small: true))
                }
            }
            Text(verbatim: "教材、笔记、错题和导入的资料会切成段落并向量化，AI 导师回答前先取回最相关的几段。演示原型用关键词匹配代替向量检索。").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
        }
    }

    private var usage: some View {
        card("chart.bar", "今日用量") {
            HStack(alignment: .firstTextBaseline, spacing: 6) { Text(verbatim: "\(s.usedAI)").font(.system(size: 34, weight: .semibold)); Text(verbatim: "/ \(s.quota) 次").foregroundStyle(ZY.sub) }
            ZYBar(value: Double(s.usedAI) / Double(s.quota), height: 6)
            ForEach(ZYUsage.allCases, id: \.self) { u in
                HStack { Text(verbatim: u.label).font(ZY.font(13)); Spacer(); Text(verbatim: "\(s.usage[u] ?? 0) 次").font(ZY.font(13, .bold)) }
                    .padding(.vertical, 5).overlay(alignment: .top) { Rectangle().fill(ZY.line).frame(height: 1) }
            }
            Text(verbatim: "每天的上限由服务端设定，用完后第二天恢复。这里统计的是本次打开原型后的调用。").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
        }
    }
}

struct ZYProviderCard: View {
    @EnvironmentObject private var s: ZYStore
    let id: String
    @State private var url = ""
    @State private var key = ""

    var body: some View {
        let p = s.provider(id)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: p.local ? "cpu" : "cloud").foregroundStyle(ZY.blueDark).frame(width: 40, height: 40).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ZY.blueSoft))
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: p.name).font(ZY.font(14, .semibold))
                    Text(verbatim: (p.local ? "在这台 Mac 上运行，内容不上传" : "内容会发送到服务商") + (p.on && !p.ready ? " · 还没有填写密钥" : "")).font(ZY.font(12.5)).foregroundStyle(ZY.sub)
                }
                Spacer()
                Toggle("", isOn: Binding(get: { p.on }, set: { _ in s.toggleProvider(id) })).toggleStyle(ZYSwitchStyle()).labelsHidden().accessibilityLabel("启用 \(p.name)")
            }
            if p.on {
                ZYLabeled(title: "服务地址") { TextField("", text: $url).zyField().onSubmit { s.setProvider(id, url: url) }.onChange(of: url) { _ in } }
                if !p.local {
                    ZYLabeled(title: "API 密钥") { SecureField("粘贴服务商提供的密钥", text: $key).zyField().onSubmit { s.setProvider(id, key: key) }.accessibilityLabel("API 密钥") }
                }
                ZYFlow(spacing: 6, lineSpacing: 6) {
                    ForEach(p.models, id: \.self) { m in
                        let tone: ZYTone = p.installed.map { $0.contains(m) ? .green : .pink } ?? .neutral
                        ZYChip(text: m + (p.installed.map { $0.contains(m) ? " · 已安装" : " · 未安装" } ?? ""), tone: tone)
                    }
                }
                HStack(spacing: 10) {
                    Button("测试连接") { s.setProvider(id, url: url, key: p.local ? nil : key); s.testProvider(id) }.buttonStyle(.zy(.normal, small: true)).disabled(p.test?.state == .busy)
                    if let t = p.test {
                        Text(verbatim: t.message).font(ZY.font(12.5)).foregroundStyle(t.state == .ok ? ZY.greenInk : t.state == .bad ? ZY.pinkInk : t.state == .warn ? ZY.yellowInk : ZY.sub).accessibilityAddTraits(.updatesFrequently)
                    }
                }
            }
        }
        .padding(14).background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(ZY.field))
        .onAppear { url = p.url; key = p.key }
        .onChange(of: p.on) { _ in url = s.provider(id).url; key = s.provider(id).key }
    }
}
