# ---------- kotlinx-serialization（官方推荐规则） ----------
# 保留序列化注解与内部类信息，序列化器由编译插件静态生成
-keepattributes *Annotation*, InnerClasses
-dontnote kotlinx.serialization.AnnotationsKt

# JSON 序列化器的 Companion / serializer() 入口
-keepclassmembers class kotlinx.serialization.json.** {
    *** Companion;
}
-keepclasseswithmembers class kotlinx.serialization.json.** {
    kotlinx.serialization.KSerializer serializer(...);
}

# 本项目模型/请求响应类的生成序列化器
-keep,includedescriptorclasses class com.mathmistake.shared.**$$serializer { *; }
-keepclassmembers class com.mathmistake.shared.** {
    *** Companion;
}
-keepclasseswithmembers class com.mathmistake.shared.** {
    kotlinx.serialization.KSerializer serializer(...);
}

# ---------- ktor client ----------
# 引擎经 ServiceLoader（HttpClientEngineContainer）发现，保留 CIO 容器与无参构造
-keep class io.ktor.client.engine.cio.** { *; }
-keepclassmembers class * implements io.ktor.client.HttpClientEngineContainer {
    <init>();
}
-dontwarn io.ktor.**
-dontwarn org.slf4j.**

# ---------- SQLDelight ----------
# 驱动无反射入口；保守保留生成的数据库类与查询模型
-keep class com.mathmistake.shared.db.** { *; }
-dontwarn app.cash.sqldelight.**

# ---------- androidx.security / tink（EncryptedSharedPreferences 依赖） ----------
-dontwarn com.google.crypto.tink.**
-dontwarn androidx.security.**

# ---------- ML Kit（端侧 OCR，官方分发自带 consumer 规则，此处仅静默告警） ----------
-dontwarn com.google.mlkit.**
