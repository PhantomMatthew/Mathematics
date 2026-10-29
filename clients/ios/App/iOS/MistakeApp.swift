import MistakeClientCore
import SwiftUI

/// iOS 平台入口（双 target 之一：MistakeApp）。
/// 视图层与 macOS 完全共用 SharedApp/，平台差异用 #if os(iOS) 隔离（ARCHITECTURE.md §4.3）。
@main
struct MistakeApp: App {
    @StateObject private var env = AppEnvironment.live()
    @UIApplicationDelegateAdaptor(PushNotificationManager.self) private var pushManager

    init() {
        if let scheduler = env.syncScheduler {
            BackgroundSync.register(scheduler: scheduler)
        }
        pushManager.configure(
            deviceID: DeviceID.current,
            service: env.pushTokens,
            scheduler: env.syncScheduler
        )
        pushManager.onRoute = { [env] route in env.handlePush(route) }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(env)
                .onChange(of: env.isLoggedIn) { loggedIn in
                    if loggedIn { pushManager.register() }
                }
        }
    }
}
