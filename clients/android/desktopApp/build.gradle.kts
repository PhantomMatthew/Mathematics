plugins {
    alias(libs.plugins.kotlinJvm)
    alias(libs.plugins.kotlinCompose)
    alias(libs.plugins.composeMultiplatform)
}

kotlin {
    jvmToolchain(17)
}

compose.desktop {
    application {
        mainClass = "com.mathmistake.desktop.MainKt"

        nativeDistributions {
            // Windows 目标产物（在 Windows 上打包）；macOS 上 package 产出本机 dmg
            targetFormats(
                org.jetbrains.compose.desktop.application.dsl.TargetFormat.Dmg,
                org.jetbrains.compose.desktop.application.dsl.TargetFormat.Msi,
                org.jetbrains.compose.desktop.application.dsl.TargetFormat.Exe,
            )
            packageName = "MathematicsMistakes"
            // jpackage 要求首段非零（0.1.0 会被拒），正式发布再对齐语义化版本
            packageVersion = "1.0.0"
            description = "数学错题本桌面客户端"
        }
    }
}

dependencies {
    implementation(project(":shared"))
    implementation(compose.desktop.currentOs)
}
