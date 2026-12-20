package com.exercitare.desktop

import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.window.Window
import androidx.compose.ui.window.application
import com.exercitare.shared.auth.createPlatformTokenStore
import com.exercitare.shared.migrateLegacyDesktopStorage
import com.exercitare.shared.auth.persistentDeviceId
import com.exercitare.shared.db.SqlDelightLocalStore
import com.exercitare.shared.db.createSyncDatabase
import com.exercitare.shared.net.ApiClient
import com.exercitare.shared.net.createPlatformETagStore
import com.exercitare.shared.repository.AppRepository
import com.exercitare.shared.sync.SyncEngine
import com.exercitare.shared.sync.SyncScheduler
import com.exercitare.shared.ui.App
import com.exercitare.shared.ui.AppState
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.time.Duration.Companion.minutes

/**
 * Compose Desktop 入口（Windows 目标；开发期可在 macOS 直接 `gradle :desktopApp:run`）。
 * baseUrl 由 shared jvmMain 提供：http://localhost:9080。
 * 本地库（~/.exercitare/sync.db）+ token/ETag/deviceId 配置（~/.exercitare/，0600/0700）+ 同步引擎 + Repository 在此接线。
 */
class DesktopGraph {
    val store = SqlDelightLocalStore(createSyncDatabase())
    val tokenStore = createPlatformTokenStore()
    val api = ApiClient(deviceId = persistentDeviceId(), tokenStore = tokenStore, etagStore = createPlatformETagStore())
    val syncEngine = SyncEngine(api, store)
    // SQLite 阻塞读写走 IO 调度器；同步失败至少留日志（桌面无系统后台任务兜底，仅下次启动补同步）
    val scheduler = SyncScheduler(
        syncEngine,
        CoroutineScope(SupervisorJob() + Dispatchers.IO),
        onError = { System.err.println("sync failed: $it") },
    )
    val repository = AppRepository(api, store, scheduler, tokenStore)
    val appState = AppState(repository)
}

fun main() {
    migrateLegacyDesktopStorage()
    // DesktopGraph 建库（open/migrate sqlite）为阻塞 IO：在 application 外启动阶段构建传入，
    // 不进 remember{}（避免在组合线程上执行，且重组不应触发重建）
    val graph = DesktopGraph()
    application {
        // 同步调度：启动即同步一轮；运行期间每 5min 前台间隔触发（协议 §9.1；
        // 桌面端无系统级后台任务，应用关闭即停，下次启动补同步 —— ARCHITECTURE.md §7）
        LaunchedEffect(Unit) {
            graph.scheduler.onAppStart()
            while (true) {
                delay(5.minutes)
                graph.scheduler.onForeground()
            }
        }

        Window(onCloseRequest = ::exitApplication, title = "Exercitare") {
            DisposableEffect(window) {
                val listener = object : java.awt.event.WindowAdapter() {
                    override fun windowGainedFocus(e: java.awt.event.WindowEvent) { graph.appState.setFocusForeground(true) }
                    override fun windowLostFocus(e: java.awt.event.WindowEvent) { graph.appState.setFocusForeground(false) }
                    override fun windowIconified(e: java.awt.event.WindowEvent) { graph.appState.setFocusForeground(false) }
                    override fun windowClosing(e: java.awt.event.WindowEvent) { graph.appState.setFocusForeground(false) }
                }
                window.addWindowFocusListener(listener)
                window.addWindowListener(listener)
                graph.appState.setFocusForeground(window.isFocused)
                onDispose {
                    graph.appState.setFocusForeground(false)
                    window.removeWindowFocusListener(listener)
                    window.removeWindowListener(listener)
                }
            }
            val captureScope = rememberCoroutineScope()
            // 桌面无相机：录入降级为文件选择导入图片，复用同一 STS/OCR 上传管线（ARCHITECTURE.md §4.4）
            App(graph.appState, onCapture = {
                val dialog = java.awt.FileDialog(null as java.awt.Frame?, "选择错题图片", java.awt.FileDialog.LOAD)
                dialog.isVisible = true // 模态阻塞，关闭后返回
                val dir = dialog.directory
                val name = dialog.file
                if (dir != null && name != null) {
                    val file = java.io.File(dir, name)
                    val ext = file.extension.lowercase()
                        .let { if (it in listOf("jpg", "png", "heic", "webp")) it else "jpg" }
                    // 读字节为阻塞 IO：移 Dispatchers.IO 再回调录入链路（onCaptureImage 内部自行切回状态层）
                    captureScope.launch(Dispatchers.IO) {
                        graph.appState.onCaptureImage(file.readBytes(), ext)
                    }
                }
            }, onOpenUrl = { url ->
                // 导出 download_url 为预签名 GET（免 Bearer）：交系统浏览器打开
                runCatching { java.awt.Desktop.getDesktop().browse(java.net.URI(url)) }
            })
        }
    }
}
