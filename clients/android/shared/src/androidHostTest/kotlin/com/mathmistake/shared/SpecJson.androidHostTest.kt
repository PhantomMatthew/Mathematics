package com.mathmistake.shared

/** android hostTest 运行在本机 JVM（host）上，与 jvmTest 同走 classpath 资源加载。 */
actual fun loadSpecJson(): String =
    requireNotNull(Thread.currentThread().contextClassLoader.getResource("review_algorithm_test_cases.json")) {
        "commonTest/resources/review_algorithm_test_cases.json 不在 classpath"
    }.readText()
