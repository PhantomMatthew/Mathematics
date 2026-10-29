import SwiftUI
import MistakeClientCore

/// 登录页：手机号 + 短信验证码（POST /auth/sms-code → POST /auth/login）。
/// 未注册自动注册；device_id 由 APIClient 配置注入（冲突诊断/设备数限制用）。
/// 注销冷静期（15 天）：登录遇 409 ACCOUNT_COOLING 弹确认框，用户确认后以
/// 同一验证码带 confirm_restore=true 重试恢复（冷静期信号不消费验证码）。
@MainActor
final class LoginViewModel: ObservableObject {
    @Published var phone = ""
    @Published var code = ""
    @Published var isSending = false
    @Published var isLoggingIn = false
    @Published var countdown = 0
    @Published var errorMessage: String?
    /// 注销冷静期提示（409 ACCOUNT_COOLING 的 message 原文，含剩余天数）；
    /// 非 nil 时弹确认框，验证码输入保留（同一验证码仍有效，确认后直接复用）
    @Published var coolingMessage: String?

    private let auth: AuthService
    private let onLogin: () -> Void

    init(auth: AuthService, onLogin: @escaping () -> Void) {
        self.auth = auth
        self.onLogin = onLogin
    }

    /// 手机号格式校验：^1\d{10}$（与 openapi.yaml 一致）
    var isPhoneValid: Bool {
        phone.range(of: #"^1\d{10}$"#, options: .regularExpression) != nil
    }

    var canSendCode: Bool { isPhoneValid && countdown == 0 && !isSending }
    var canLogin: Bool { isPhoneValid && code.count >= 4 && !isLoggingIn }

    func sendCode() {
        guard canSendCode else { return }
        isSending = true
        errorMessage = nil
        Task {
            defer { isSending = false }
            do {
                try await auth.sendCode(phone: phone)
                startCountdown()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func login() {
        login(confirmRestore: false)
    }

    /// 确认框「恢复账号并登录」：以同一手机号+验证码带 confirm_restore=true 重试
    func confirmRestoreAndLogin() {
        coolingMessage = nil
        login(confirmRestore: true)
    }

    private func login(confirmRestore: Bool) {
        guard canLogin else { return }
        isLoggingIn = true
        errorMessage = nil
        Task {
            defer { isLoggingIn = false }
            do {
                try await auth.login(phone: phone, code: code, confirmRestore: confirmRestore)
                onLogin()
            } catch let error as APIClient.APIError {
                if case .accountCooling(let message) = error {
                    // 冷静期：验证码未被消费，保留输入，弹确认框（message 原文含剩余天数）
                    coolingMessage = message
                } else {
                    errorMessage = error.localizedDescription
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// 60s 重发间隔（openapi.yaml /auth/sms-code）
    private func startCountdown() {
        countdown = 60
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self else { timer.invalidate(); return }
                self.countdown -= 1
                if self.countdown <= 0 { timer.invalidate() }
            }
        }
    }
}

/// 外壳：从 EnvironmentObject 构建 ViewModel（依赖注入）
struct LoginView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var vm: LoginViewModel?

    var body: some View {
        Group {
            if let vm {
                LoginFormView(vm: vm)
            } else {
                ProgressView()
            }
        }
        .onAppear {
            if vm == nil {
                vm = LoginViewModel(auth: env.auth) {
                    Task { @MainActor in env.didLogin() }
                }
            }
        }
    }
}

private struct LoginFormView: View {
    @ObservedObject var vm: LoginViewModel

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Text("错题本")
                .font(.largeTitle.bold())
            Text("拍下来，记得住")
                .foregroundStyle(.secondary)

            VStack(spacing: 12) {
                TextField("手机号", text: $vm.phone)
                #if os(iOS)
                    .keyboardType(.numberPad)
                #endif
                    .textFieldStyle(.roundedBorder)

                HStack {
                    TextField("验证码", text: $vm.code)
                    #if os(iOS)
                        .keyboardType(.numberPad)
                    #endif
                        .textFieldStyle(.roundedBorder)

                    Button(vm.countdown > 0 ? "\(vm.countdown)s 后重发" : "获取验证码") {
                        vm.sendCode()
                    }
                    .disabled(!vm.canSendCode)
                }

                if let error = vm.errorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Button {
                    vm.login()
                } label: {
                    if vm.isLoggingIn {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Text("登录 / 注册")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!vm.canLogin)
            }
            .frame(maxWidth: 360)
            Spacer()
        }
        .padding()
        // 注销冷静期确认：message 为服务端原文（含剩余天数）；取消则保留验证码输入原样返回
        .alert(
            "账号已注销",
            isPresented: Binding(
                get: { vm.coolingMessage != nil },
                set: { if !$0 { vm.coolingMessage = nil } }
            )
        ) {
            Button("恢复账号并登录") { vm.confirmRestoreAndLogin() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(vm.coolingMessage ?? "")
        }
    }
}

#Preview {
    LoginView().environmentObject(AppEnvironment.mock)
}
