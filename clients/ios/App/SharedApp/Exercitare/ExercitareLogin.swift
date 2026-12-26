import SwiftUI

// MARK: - 登录

struct ExercitareLoginView: View {
    @EnvironmentObject private var s: ExercitareStore
    @Environment(\.exercitareCompact) private var compact
    private enum Tab { case phone, account }
    private enum Mode { case login, handoff, recover }

    @State private var tab = Tab.phone
    @State private var mode = Mode.login
    @State private var phone = ""
    @State private var code = ""
    @State private var username = ""
    @State private var password = ""
    @State private var handoff = ""
    @State private var recovery = ""
    @State private var handoffPreview = false
    @State private var share: [String: Bool] = ["report": true, "mistakes": false, "focus": true, "plan": true]
    @State private var error = ""
    @State private var countdown = 0
    @State private var ticker: Task<Void, Never>?
    @State private var busy = false

    var body: some View {
        if compact {
            ScrollView {
                VStack(spacing: 0) {
                    hero.frame(height: 230)
                    form.padding(20).frame(maxWidth: 420).frame(maxWidth: .infinity)
                }
            }
        } else {
            HStack(spacing: 0) {
                hero.frame(maxWidth: .infinity, maxHeight: .infinity)
                ScrollView {
                    form.frame(width: 380).padding(.vertical, 30).frame(maxWidth: .infinity, minHeight: 560)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: 0x1E8BFF), Color(hex: 0x1667E8), Color(hex: 0x2AA9F5)], startPoint: .topLeading, endPoint: .bottomTrailing))
            GeometryReader { g in
                ExercitareCurves(count: 9).stroke(.white.opacity(0.42), lineWidth: 1.3)
                    .frame(width: g.size.width, height: g.size.height * 0.6)
                Circle().fill(Color(hex: 0xFDE28A)).frame(width: 24, height: 24).position(x: g.size.width / 2, y: g.size.height * 0.45)
            }
            .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: "把每一道错题，\n变成真正的理解。").font(.system(size: 36, weight: .semibold)).lineSpacing(6)
                Text(verbatim: "错题本 · AI 导师 · 个人知识库").font(ExercitareTheme.font(14)).opacity(0.9).tracking(1.2)
            }
            .foregroundStyle(.white)
            .padding(44)
        }
        .overlay(alignment: .topLeading) {
            HStack(spacing: 10) {
                ExercitareLogo(size: 36, inverted: true)
                Text(verbatim: "Exercitare").font(ExercitareTheme.font(23, .medium)).foregroundStyle(.white).tracking(1.4)
            }
            .padding(36)
        }
        .padding(14)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: "登录").font(.system(size: 36, weight: .semibold))
            if !s.isLive { ExercitareSegmented(items: [(Tab.phone, "手机号"), (Tab.account, "学习账号")], selection: $tab) }
            if tab == .phone { phoneForm } else { accountForm }
            if !error.isEmpty {
                Text(verbatim: error).font(ExercitareTheme.font(12.5)).foregroundStyle(ExercitareTheme.pinkInk).accessibilityLabel("错误：\(error)")
            }
            Button(action: submit) { Text(verbatim: busy ? "登录中…" : submitTitle).frame(maxWidth: .infinity) }
                .buttonStyle(.exercitare(.primary, wide: true))
                .keyboardShortcut(.defaultAction)
                .disabled(busy)
        }
        .onChange(of: tab) { _ in error = "" }
        .onChange(of: mode) { _ in error = ""; handoffPreview = false }
    }

    private var submitTitle: String {
        tab == .phone ? "登录 / 注册" : (mode == .login ? "登录" : mode == .handoff ? "接收档案并登录" : "重置密码并登录")
    }

    private var phoneForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            ExercitareLabeled(title: "手机号") { TextField("11 位手机号", text: $phone).exercitareField().onSubmit(submit) }
            ExercitareLabeled(title: "验证码") {
                HStack(spacing: 10) {
                    TextField("4–6 位数字", text: $code).exercitareField().onSubmit(submit)
                    Button(countdown > 0 ? "\(countdown) 秒后重发" : "获取验证码", action: sendCode).buttonStyle(.exercitare).disabled(countdown > 0)
                }
            }
            #if DEBUG && os(macOS)
            if s.isLive {
                Button("填入开发验证码") { fillDevCode() }.buttonStyle(.exercitare(.normal, small: true))
            }
            #endif
            Text(verbatim: s.isLive ? "未注册的手机号会自动注册。验证码以短信发送。" : "未注册的手机号会自动注册。演示原型不发送短信，任意 4–6 位数字都可以登录。").font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
        }
    }

    private var accountForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            ExercitareSegmented(items: [(Mode.login, "登录"), (Mode.handoff, "接收档案"), (Mode.recover, "用恢复码重置")], selection: $mode, small: true)
            ExercitareLabeled(title: "用户名") { TextField("6–40 位字母、数字或 _ . -", text: $username).exercitareField().onSubmit(submit) }
            switch mode {
            case .login:
                ExercitareLabeled(title: "密码") { SecureField("至少 12 位", text: $password).exercitareField().onSubmit(submit) }
                Text(verbatim: "学习账号由学生本人保管密码，家长不能重置。演示原型接受任意符合格式的输入。").font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
            case .handoff:
                ExercitareLabeled(title: "一次性交接码") {
                    HStack(spacing: 10) {
                        TextField("家长给你的 8 位交接码", text: $handoff).exercitareField()
                        Button("预览") { previewHandoff() }.buttonStyle(.exercitare)
                    }
                }
                if handoffPreview {
                    ExercitareNoticeBox(title: "交接对象", tone: .yellow) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: "档案「\(s.user.name)」· 来自 妈妈 · 10 分钟内有效").font(ExercitareTheme.font(14))
                            Text(verbatim: "家长希望继续看到下面这些内容，勾选你同意共享的：").font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
                            ForEach([("report", "学习报告"), ("mistakes", "错题本"), ("focus", "专注记录"), ("plan", "学习计划")], id: \.0) { key, title in
                                #if os(macOS)
                                Toggle(title, isOn: Binding(get: { share[key] ?? false }, set: { share[key] = $0 })).toggleStyle(.checkbox)
                                #else
                                Toggle(title, isOn: Binding(get: { share[key] ?? false }, set: { share[key] = $0 })).toggleStyle(.switch)
                                #endif
                            }
                        }
                    }
                }
                ExercitareLabeled(title: "为自己设置密码") { SecureField("至少 12 位", text: $password).exercitareField().onSubmit(submit) }
                Text(verbatim: "接收后，这份档案归你自己管理，只共享你勾选的内容。演示原型接受任意 8 位字母或数字。").font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
            case .recover:
                ExercitareLabeled(title: "恢复码") { TextField("形如 ABCD-2345", text: $recovery).exercitareField() }
                ExercitareLabeled(title: "新密码") { SecureField("至少 12 位", text: $password).exercitareField().onSubmit(submit) }
                Text(verbatim: "重置后旧的会话和恢复码全部失效，也不会恢复家庭共享。演示原型接受任意符合格式的恢复码。").font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
            }
        }
    }

    private func sendCode() {
        guard phone.range(of: "^1\\d{10}$", options: .regularExpression) != nil else { error = "请输入以 1 开头的 11 位手机号。"; return }
        guard countdown == 0 else { return }
        error = ""
        countdown = 60
        ticker?.cancel()
        ticker = Task {
            while countdown > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                countdown -= 1
            }
        }
        if s.isLive {
            Task {
                do {
                    try await s.liveSendCode(phone: phone)
                    s.toast("验证码已发送")
                } catch {
                    countdown = 0
                    ticker?.cancel()
                    self.error = error.localizedDescription
                }
            }
        } else {
            s.toast("演示：未发送短信，输入任意 4–6 位数字即可")
        }
    }

    #if DEBUG && os(macOS)
    private func fillDevCode() {
        guard phone.range(of: "^1\\d{10}$", options: .regularExpression) != nil else { error = "请先输入手机号并点「获取验证码」。"; return }
        Task {
            if let c = await ExercitareStore.devSMSCode(phone: phone) {
                code = c
                error = ""
            } else {
                error = "没有读到验证码：请先点「获取验证码」，并确认 make devstack-up 已启动。"
            }
        }
    }
    #endif

    private func previewHandoff() {
        guard handoff.range(of: "^[A-Za-z0-9]{8}$", options: .regularExpression) != nil else { error = "交接码是 8 位字母或数字。"; return }
        error = ""
        handoffPreview = true
    }

    private func submit() {
        var message: String?
        if tab == .phone {
            guard phone.range(of: "^1\\d{10}$", options: .regularExpression) != nil else { error = "请输入以 1 开头的 11 位手机号。"; return }
            guard code.range(of: "^\\d{4,6}$", options: .regularExpression) != nil else { error = "请输入 4–6 位数字验证码。"; return }
            if s.isLive { liveSubmit(); return }
        } else {
            guard username.range(of: "^[A-Za-z0-9][A-Za-z0-9_.-]{5,39}$", options: .regularExpression) != nil else {
                error = "用户名为 6–40 位字母、数字或 _ . -，以字母或数字开头。"; return
            }
            if mode == .handoff {
                guard handoff.range(of: "^[A-Za-z0-9]{8}$", options: .regularExpression) != nil else { error = "交接码是 8 位字母或数字。"; return }
                guard handoffPreview else { error = "请先点「预览」，确认交接对象和共享内容。"; return }
            }
            if mode == .recover, recovery.range(of: "^[A-Za-z0-9]{4}-[A-Za-z0-9]{4}$", options: .regularExpression) == nil {
                error = "恢复码形如 ABCD-2345。"; return
            }
            guard password.count >= 12 else { error = "密码至少 12 位。"; return }
            if mode == .handoff {
                for (k, v) in share { s.family.share[k] = v }
                s.family.username = username.lowercased()
                message = "已接收档案，只共享你勾选的内容"
            }
            if mode == .recover {
                s.family.recoveryCodes = []
                message = "密码已重置。旧的恢复码已失效，请到「家庭」里重新生成"
            }
        }
        ticker?.cancel()
        countdown = 0
        error = ""
        password = ""
        mode = .login
        handoffPreview = false
        s.login(message: message)
    }

    private func liveSubmit() {
        busy = true
        error = ""
        Task {
            defer { busy = false }
            do {
                try await s.liveLogin(phone: phone, code: code)
                ticker?.cancel()
                countdown = 0
                code = ""
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
