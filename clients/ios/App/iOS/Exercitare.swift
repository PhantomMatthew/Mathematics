import ExercitareClientCore
import SwiftUI

/// iPhone / iPad 入口：原生 SwiftUI「Exercitare」，与 macOS 共享数据层和页面模块。
@main
struct Exercitare: App {
    @StateObject private var env: AppEnvironment
    @StateObject private var store: ExercitareStore
    @UIApplicationDelegateAdaptor(PushNotificationManager.self) private var pushManager
    private let demo: Bool

    init() {
        let demo = ProcessInfo.processInfo.arguments.contains("-ExercitareDemo")
        self.demo = demo
        let environment = demo ? AppEnvironment.mock : AppEnvironment.live()
        _env = StateObject(wrappedValue: environment)
        let store = ExercitareStore(env: demo ? nil : environment, libraryStorageURL: ExercitareLibraryPersistence.defaultURL)
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-ExercitarePage"), arguments.indices.contains(index + 1),
           let page = ExercitarePage(rawValue: arguments[index + 1]) {
            store.go(page)
        }
        #endif
        _store = StateObject(wrappedValue: store)
        if let scheduler = environment.syncScheduler {
            BackgroundSync.register(scheduler: scheduler)
        }
        pushManager.configure(
            deviceID: DeviceID.current,
            service: environment.pushTokens,
            scheduler: environment.syncScheduler,
            enabled: !demo
        )
        pushManager.onRoute = { [environment] route in environment.handlePush(route) }
    }

    var body: some Scene {
        WindowGroup {
            ExercitareIOSRootView()
                .environmentObject(env)
                .environmentObject(store)
                .onChange(of: env.isLoggedIn) { loggedIn in
                    if loggedIn && !demo { pushManager.register() }
                }
        }
    }
}
