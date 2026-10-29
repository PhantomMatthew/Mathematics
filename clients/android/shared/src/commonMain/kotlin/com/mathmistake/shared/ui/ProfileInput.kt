package com.mathmistake.shared.ui

/** 资料表单校验（openapi.yaml PATCH /users/me：nickname maxLength 50，grade 1-12）。头像需 STS 直传流程，暂不提供。 */
const val NICKNAME_MAX_LENGTH = 50
val GRADE_RANGE = 1..12

/** 校验通过的资料（昵称已去首尾空白）。 */
data class ProfileInput(val nickname: String, val grade: Int)

sealed interface ProfileValidation {
    data class Valid(val input: ProfileInput) : ProfileValidation
    data class Invalid(val message: String) : ProfileValidation
}

fun validateProfile(nickname: String, gradeText: String): ProfileValidation {
    val name = nickname.trim()
    if (name.isEmpty()) return ProfileValidation.Invalid("请输入昵称")
    if (name.length > NICKNAME_MAX_LENGTH) return ProfileValidation.Invalid("昵称不能超过 $NICKNAME_MAX_LENGTH 个字符")
    val grade = gradeText.trim().toIntOrNull()
    if (grade == null || grade !in GRADE_RANGE) return ProfileValidation.Invalid("年级须为 1–12 的整数")
    return ProfileValidation.Valid(ProfileInput(name, grade))
}
