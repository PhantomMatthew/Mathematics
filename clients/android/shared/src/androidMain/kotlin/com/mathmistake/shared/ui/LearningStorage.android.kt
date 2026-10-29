package com.mathmistake.shared.ui

import android.content.Context
import com.mathmistake.shared.db.AndroidPlatform

actual fun platformLearningStorage(): LearningStorage = object : LearningStorage {
    private val preferences = AndroidPlatform.requireContext().getSharedPreferences("learning_drafts", Context.MODE_PRIVATE)
    override fun read(scope: String): String? = preferences.getString(scope, null)
    override fun write(scope: String, value: String) {
        check(preferences.edit().putString(scope, value).commit()) { "本机草稿保存失败" }
    }
}
