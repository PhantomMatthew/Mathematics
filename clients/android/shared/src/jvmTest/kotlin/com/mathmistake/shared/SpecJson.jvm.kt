package com.mathmistake.shared

actual fun loadSpecJson(): String =
    requireNotNull(Thread.currentThread().contextClassLoader.getResource("review_algorithm_test_cases.json")) {
        "commonTest/resources/review_algorithm_test_cases.json 不在 classpath"
    }.readText()
