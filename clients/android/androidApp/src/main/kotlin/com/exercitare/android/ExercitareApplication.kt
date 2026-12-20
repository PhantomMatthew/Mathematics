package com.exercitare.android

import android.app.Application
import com.exercitare.shared.db.AndroidPlatform

/**
 * 应用入口：初始化平台 Context、依赖图（SQLDelight/ApiClient/SyncEngine），
 * 注册 WorkManager 周期同步（有网约束 + 指数退避，协议 §9.1/§12），并触发启动同步。
 */
class ExercitareApplication : Application() {

    lateinit var graph: AppGraph
        private set

    override fun onCreate() {
        super.onCreate()
        AndroidPlatform.appContext = this
        graph = AppGraph(this)
        FcmPushManager.createChannel(this)
        SyncWorkScheduler.schedule(this)
        graph.scheduler.onAppStart()
    }
}
