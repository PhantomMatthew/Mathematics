package com.mathmistake.shared

/** 从 commonTest/resources 加载复习算法用例 spec（平台相关：JVM 走 classpath）。 */
expect fun loadSpecJson(): String
