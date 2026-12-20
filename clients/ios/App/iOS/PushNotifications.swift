import ExercitareClientCore
import UIKit
import UserNotifications

@MainActor
final class PushNotificationManager: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    private var deviceID: UUID?
    private var service: PushTokenService?
    private var scheduler: SyncScheduler?
    private var cachedToken: String?
    private var uploadTask: Task<Void, Never>?
    private var registrationEnabled = true
    /// 点击通知后的深链回调（由 App 入口接到 AppEnvironment.handlePush）
    var onRoute: ((PushRoute) -> Void)?

    func configure(deviceID: UUID, service: PushTokenService, scheduler: SyncScheduler?, enabled: Bool = true) {
        self.deviceID = deviceID
        self.service = service
        self.scheduler = scheduler
        registrationEnabled = enabled
        UNUserNotificationCenter.current().delegate = self
    }

    func register() {
        guard registrationEnabled else { return }
        Task {
            do {
                let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
                guard granted else { return }
                UIApplication.shared.registerForRemoteNotifications()
                uploadCachedToken()
            } catch {
                NSLog("通知权限申请失败: \(error.localizedDescription)")
            }
        }
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        register()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        cachedToken = deviceToken.map { String(format: "%02x", $0) }.joined()
        uploadCachedToken()
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        NSLog("APNs 注册失败: \(error.localizedDescription)")
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        Task {
            await scheduler?.syncNow()
            completionHandler(.newData)
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .badge, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let route = PushRoute.parse(userInfo: response.notification.request.content.userInfo)
        Task { @MainActor in
            onRoute?(route)
            await scheduler?.syncNow()
        }
    }

    private func uploadCachedToken() {
        guard uploadTask == nil,
              let token = cachedToken,
              let deviceID,
              let service else { return }
        uploadTask = Task {
            do {
                try await service.register(deviceID: deviceID, platform: .ios, token: token)
            } catch {
                NSLog("推送令牌上报失败: \(error.localizedDescription)")
            }
            uploadTask = nil
            if cachedToken != token { uploadCachedToken() }
        }
    }
}
