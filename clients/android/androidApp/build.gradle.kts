plugins {
    alias(libs.plugins.androidApplication)
    alias(libs.plugins.kotlinCompose)
    alias(libs.plugins.composeMultiplatform)
    // AGP 9 起 Kotlin 支持内置于 AGP（built-in Kotlin，Kotlin 2.2.10），
    // 不再需要 org.jetbrains.kotlin.android
    // Firebase 项目配置由部署提供；插件类先加载但不应用，无配置时仍可本地构建。
    alias(libs.plugins.googleServices) apply false
}

if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
}

android {
    namespace = "com.mathmistake.android"
    compileSdk = 37 // CMP 1.12 的 androidx.compose 依赖要求 ≥37

    defaultConfig {
        applicationId = "com.mathmistake.android"
        minSdk = 26
        targetSdk = 35
        versionCode = 1
        versionName = "0.1.0"
    }

    buildTypes {
        release {
            // 混淆 + 资源压缩；无签名配置时 assembleRelease 仅做编译验证（产出未签名 APK）
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
    }
}

dependencies {
    implementation(project(":shared"))
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.work.ktx)
    implementation(platform(libs.firebase.bom))
    implementation(libs.firebase.messaging)
    // ML Kit 端侧 OCR 预览（仅录入等待期本地反馈，权威结果以服务端 OCR 为准）
    implementation(libs.mlkit.text.recognition.chinese)
    implementation(compose.preview)
}
