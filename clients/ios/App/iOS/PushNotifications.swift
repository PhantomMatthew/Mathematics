import MistakeClientCore
import UIKit
import UserNotifications

@MainActor
final class PushNotificationManager: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    private var deviceID: UUID?
    private var service: PushTokenService?
    private var scheduler: SyncScheduler?
    private var cachedToken: String?
    private var uploadTask: Task<Void, Never>?

    func configure(deviceID: UUID, service: PushTokenService, scheduler: SyncScheduler?) {
        self.deviceID = deviceID
        self.service = service
        self.scheduler = scheduler
        UNUserNotificationCenter.current().delegate = self
    }

    func register() {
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
        Task { @MainActor in
            await scheduler?.syncNow()
            completionHandler()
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
