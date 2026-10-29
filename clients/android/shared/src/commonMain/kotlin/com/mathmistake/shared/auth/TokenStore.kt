package com.mathmistake.shared.auth

import com.mathmistake.shared.model.TokenPair

/**
 * TokenPair 持久化（协议 §11：JWT 鉴权；/auth/refresh 轮换语义要求新 refresh 也落库）。
 * 平台实现：android=EncryptedSharedPreferences（KVTokenStore + Keystore master key），
 * desktop=用户目录配置文件（~/.mathmistakes/auth.json，权限收紧 0600/0700）。
 */
interface TokenStore {
    suspend fun load(): TokenPair?
    suspend fun save(tokens: TokenPair)
    suspend fun clear()
}

/** 各平台默认 TokenStore。 */
expect fun createPlatformTokenStore(): TokenStore
