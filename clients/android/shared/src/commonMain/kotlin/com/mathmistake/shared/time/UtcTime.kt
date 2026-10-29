package com.mathmistake.shared.time

/**
 * 最小 UTC 时间工具：epoch 秒 ↔ ISO-8601（RFC 3339）字符串。
 * 为避免在骨架阶段引入 kotlinx-datetime 依赖而内联实现；
 * 仅覆盖协议中出现的形态：2026-10-09T08:00:00Z / +08:00 偏移 / 可选小数秒。
 */
object UtcTime {

    fun parseIsoToEpochSec(iso: String): Long {
        val s = iso.trim()
        require(s.length >= 20 && s[4] == '-' && s[7] == '-' && (s[10] == 'T' || s[10] == 't')) {
            "非法 ISO-8601 时间: $iso"
        }
        val year = s.substring(0, 4).toInt()
        val month = s.substring(5, 7).toInt()
        val day = s.substring(8, 10).toInt()
        val hour = s.substring(11, 13).toInt()
        val minute = s.substring(14, 16).toInt()
        val second = s.substring(17, 19).toInt()
        var i = 19
        // 跳过小数秒（协议精度只到秒）
        if (i < s.length && s[i] == '.') {
            i++
            while (i < s.length && s[i].isDigit()) i++
        }
        val offsetSec: Long = when {
            i >= s.length -> 0L
            s[i] == 'Z' || s[i] == 'z' -> 0L
            s[i] == '+' || s[i] == '-' -> {
                val sign = if (s[i] == '+') 1L else -1L
                val oh = s.substring(i + 1, i + 3).toInt()
                val om = s.substring(i + 4, i + 6).toInt()
                sign * (oh * 3600L + om * 60L)
            }
            else -> throw IllegalArgumentException("非法 ISO-8601 时区后缀: $iso")
        }
        val days = daysFromCivil(year, month, day)
        return days * SECONDS_PER_DAY + hour * 3600L + minute * 60L + second - offsetSec
    }

    fun formatEpochSec(epochSec: Long): String {
        val days = epochSec.floorDiv(SECONDS_PER_DAY)
        var rem = epochSec.mod(SECONDS_PER_DAY)
        val (y, m, d) = civilFromDays(days)
        val hh = (rem / 3600).toInt(); rem %= 3600
        val mm = (rem / 60).toInt()
        val ss = (rem % 60).toInt()
        fun Int.pad(w: Int = 2) = toString().padStart(w, '0')
        return "${y.pad(4)}-${m.pad()}-${d.pad()}T${hh.pad()}:${mm.pad()}:${ss.pad()}Z"
    }

    private const val SECONDS_PER_DAY = 86_400L

    // Howard Hinnant 的 civil calendar 算法（公历，全整数范围有效）
    private fun daysFromCivil(y: Int, m: Int, d: Int): Long {
        val yy = if (m <= 2) y - 1 else y
        val era = yy.toLong().floorDiv(400)
        val yoe = yy - era * 400 // [0, 399]
        val mp = (m + 9) % 12L  // Mar=0 … Feb=11
        val doy = (153 * mp + 2) / 5 + d - 1
        val doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    private fun civilFromDays(z: Long): Triple<Int, Int, Int> {
        val zz = z + 719468
        val era = zz.floorDiv(146097)
        val doe = zz.mod(146097) // [0, 146096]
        val yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365 // [0, 399]
        val y = yoe + era * 400
        val doy = doe - (365 * yoe + yoe / 4 - yoe / 100) // [0, 365]
        val mp = (5 * doy + 2) / 153 // [0, 11]
        val d = doy - (153 * mp + 2) / 5 + 1 // [1, 31]
        val m = if (mp < 10) mp + 3 else mp - 9 // [1, 12]
        return Triple((if (m <= 2) y + 1 else y).toInt(), m.toInt(), d.toInt())
    }
}
