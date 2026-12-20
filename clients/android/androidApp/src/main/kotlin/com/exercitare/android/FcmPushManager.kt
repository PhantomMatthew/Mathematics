package com.exercitare.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.util.Log
import com.google.firebase.FirebaseApp
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

object FcmPushManager {
    private const val CHANNEL_ID = "learning_updates"

    fun createChannel(context: Context) {
        val channel = NotificationChannel(CHANNEL_ID, "学习提醒", NotificationManager.IMPORTANCE_DEFAULT).apply {
            description = "识别、练习生成与复习提醒"
        }
        context.getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
    }

    fun refreshRegistration(context: Context, graph: AppGraph) {
        if (FirebaseApp.getApps(context).isEmpty()) {
            Log.w("FcmPush", "缺少 google-services.json，跳过 FCM 注册")
            return
        }
        FirebaseMessaging.getInstance().token
            .addOnSuccessListener { token -> graph.registerPushToken(token) }
            .addOnFailureListener { error -> Log.w("FcmPush", "获取 FCM token 失败", error) }
    }

    fun showNotification(context: Context, message: RemoteMessage) {
        val title = message.notification?.title ?: message.data["title"] ?: "错题本"
        val body = message.notification?.body ?: message.data["body"] ?: "学习任务已更新"
        val launch = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            message.data.forEach { (k, v) -> putExtra(k, v) }
        }
        val pendingIntent = PendingIntent.getActivity(
            context, message.messageId?.hashCode() ?: 0, launch, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = Notification.Builder(context, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setContentIntent(pendingIntent)
            .setAutoCancel(true)
            .build()
        runCatching {
            context.getSystemService(NotificationManager::class.java)
                .notify(message.messageId?.hashCode() ?: 1, notification)
        }.onFailure { Log.w("FcmPush", "显示通知失败", it) }
    }
}

class PushMessagingService : FirebaseMessagingService() {
    override fun onNewToken(token: String) {
        (application as ExercitareApplication).graph.registerPushToken(token)
    }

    override fun onMessageReceived(message: RemoteMessage) {
        val graph = (application as ExercitareApplication).graph
        graph.scheduler.syncNow()
        FcmPushManager.showNotification(this, message)
    }
}
