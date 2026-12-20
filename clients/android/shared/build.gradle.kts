import com.android.build.api.dsl.KotlinMultiplatformAndroidLibraryTarget
import org.gradle.api.plugins.ExtensionAware

plugins {
    alias(libs.plugins.kotlinMultiplatform)
    alias(libs.plugins.kotlinCompose)
    alias(libs.plugins.composeMultiplatform)
    alias(libs.plugins.kotlinSerialization)
    // AGP 9 起 com.android.library 与 KMP 互斥，改用 Android-KMP 库插件
    alias(libs.plugins.androidMultiplatformLibrary)
    alias(libs.plugins.sqldelight)
}

kotlin {
    // SQLDelight 插件进入 buildscript classpath 后 Kotlin DSL 的类型安全 accessor 不再生成
    // `android {}`（会回退到 KGP 已弃用的 androidTarget 成员函数），故直接用 ExtensionAware API。
    (this as ExtensionAware).extensions.configure<KotlinMultiplatformAndroidLibraryTarget>("android") {
        namespace = "com.exercitare.shared"
        compileSdk = 37 // CMP 1.12 的 androidx.compose 依赖要求 ≥37
        minSdk = 26

        // commonTest 同时在 Android host（JVM）侧执行
        withHostTest {}
    }

    // 桌面（Windows 经 Compose Desktop；开发期在本机 macOS 上编译同一 target）
    jvm()

    jvmToolchain(17)

    compilerOptions {
        freeCompilerArgs.add("-Xexpect-actual-classes")
    }

    sourceSets {
        commonMain.dependencies {
            // Compose Multiplatform 1.12 起 compose.* 依赖记法弃用，改为直接声明坐标
            implementation("org.jetbrains.compose.runtime:runtime:1.12.1")
            implementation("org.jetbrains.compose.foundation:foundation:1.12.1")
            implementation("org.jetbrains.compose.material3:material3:1.9.0")
            implementation(libs.latex.renderer)
            implementation(libs.latex.fonts.katex)

            api(libs.kotlinx.coroutines.core)
            api(libs.kotlinx.serialization.json)

            implementation(libs.ktor.client.core)
            implementation(libs.ktor.client.contentnegotiation)
            implementation(libs.ktor.serialization.kotlinx.json)

            // 本地持久化：SQLDelight（SSOT，协议 §1；schema 见 commonMain/sqldelight）
            implementation(libs.sqldelight.runtime)
        }
        commonTest.dependencies {
            implementation(kotlin("test"))
            implementation(libs.kotlinx.coroutines.test)
            implementation(libs.ktor.client.mock)
        }
        androidMain.dependencies {
            implementation(libs.ktor.client.cio)
            implementation(libs.sqldelight.android.driver)
            // PDF 预览：SAF 另存为（rememberLauncherForActivityResult）；版本与 androidApp 一致，离线可解析
            implementation(libs.androidx.activity.compose)
            // token 静态加密：EncryptedSharedPreferences（master key 进 Android Keystore）
            implementation(libs.androidx.security.crypto)
            implementation(libs.mlkit.text.recognition.chinese)
            implementation(libs.pdfbox.android)
        }
        findByName("jvmMain")?.dependencies {
            implementation(libs.ktor.client.cio)
            implementation(libs.sqldelight.sqlite.driver)
            implementation(libs.pdfbox)
            implementation(libs.imageio.webp)
        }
        findByName("jvmTest")?.dependencies {
            implementation(compose.desktop.currentOs)
        }
    }
}

sqldelight {
    databases {
        create("SyncDatabase") {
            packageName.set("com.exercitare.shared.db")
        }
    }
}

// 测试不得读写真实用户目录（desktop 的库、草稿与令牌都落在 ~/.exercitare）。
tasks.withType<Test>().configureEach {
    val home = layout.buildDirectory.dir("test-home")
    doFirst { home.get().asFile.apply { deleteRecursively(); mkdirs() } }
    systemProperty("user.home", home.get().asFile.absolutePath)
}
