pluginManagement {
    resolutionStrategy {
        eachPlugin {
            if (requested.id.id == "com.google.gms.google-services") {
                useModule("com.google.gms:google-services:${requested.version}")
            }
        }
    }
    repositories {
        // 阿里云镜像优先（本机网络经镜像可达性更好），官方仓库兜底
        maven("https://maven.aliyun.com/repository/gradle-plugin")
        maven("https://maven.aliyun.com/repository/google")
        maven("https://maven.aliyun.com/repository/public")
        gradlePluginPortal()
        google()
        mavenCentral()
    }
}

dependencyResolutionManagement {
    repositories {
        // Maven Central 优先读取 KMP 的 .module 元数据，避免镜像只有 POM 时退化为根 JAR。
        mavenCentral()
        maven("https://maven.aliyun.com/repository/google")
        maven("https://maven.aliyun.com/repository/public")
        google()
    }
}

rootProject.name = "mathematics-clients"

// Kotlin 平台客户端（Android + Windows/Compose Desktop），结构对齐 ARCHITECTURE.md §4.3：
// :shared 共享 domain/data/network/sync；:androidApp 与 :desktopApp 仅入口与平台适配。
include(":shared", ":androidApp", ":desktopApp")
