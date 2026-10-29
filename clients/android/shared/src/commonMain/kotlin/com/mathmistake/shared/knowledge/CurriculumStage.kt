package com.mathmistake.shared.knowledge

import com.mathmistake.shared.model.Curriculum

enum class CurriculumStage(val code: String, val label: String) {
    ALL("", "全部"),
    PRIMARY("primary", "小学"),
    JUNIOR("junior", "初中"),
    SENIOR("senior", "高中");

    fun matches(curriculum: Curriculum): Boolean = this == ALL || curriculum.stage == code

    fun options(curricula: List<Curriculum>, selectedId: Int?, grade: Int? = null): List<Curriculum> =
        curricula.filter { (matches(it) && it.includesGrade(grade)) || it.id == selectedId }.sortedBy { it.sortOrder }

    companion object {
        fun forGrade(grade: Int?): CurriculumStage = when (grade) {
            in 1..6 -> PRIMARY
            in 7..9 -> JUNIOR
            in 10..12 -> SENIOR
            else -> ALL
        }

        fun stageLabel(stage: String): String =
            entries.firstOrNull { it != ALL && it.code == stage }?.label ?: "学段未知"
    }
}
