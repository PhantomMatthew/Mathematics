package com.mathmistake.shared.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
data class NotificationCategories(
    val review: Boolean = true,
    val assignment: Boolean = true,
    val system: Boolean = true,
)

@Serializable
data class QuietHours(
    /** HH:MM（24 小时制）。 */
    val start: String,
    val end: String,
    /** IANA 时区，如 Asia/Shanghai。 */
    val timezone: String,
)

/** GET/PUT /notifications/preferences；PUT 为整体替换（缺失类别重置为开，quiet_hours 缺失/null = 取消）。 */
@Serializable
data class NotificationPreferences(
    val categories: NotificationCategories = NotificationCategories(),
    @SerialName("quiet_hours") val quietHours: QuietHours? = null,
    @SerialName("updated_at") val updatedAt: String? = null,
)

@Serializable
data class NotificationPreferencesRequest(
    val categories: NotificationCategories = NotificationCategories(),
    @SerialName("quiet_hours") val quietHours: QuietHours? = null,
)

@Serializable
data class NudgeResult(val notified: Int = 0)
