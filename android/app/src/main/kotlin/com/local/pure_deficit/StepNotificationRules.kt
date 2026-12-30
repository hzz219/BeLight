package com.local.pure_deficit

import java.util.Calendar

internal object StepNotificationRules {
    val apps = linkedMapOf(
        "com.huawei.health" to "华为运动健康",
        "com.vivo.health" to "vivo 健康",
        "com.hihonor.health" to "荣耀运动健康",
        "com.sec.android.app.shealth" to "三星健康"
    )

    fun eligible(selected: String, actual: String, ownProfile: Boolean) =
        ownProfile && actual == selected && selected in apps

    fun validWindow(start: Long, end: Long, now: Long): Boolean {
        val day = Calendar.getInstance().apply { timeInMillis = now }
        if (day.get(Calendar.HOUR_OF_DAY) < 4 || end !in (now - 15000)..now) return false
        day.set(Calendar.HOUR_OF_DAY, 4)
        day.set(Calendar.MINUTE, 0)
        day.set(Calendar.SECOND, 0)
        day.set(Calendar.MILLISECOND, 0)
        return day.timeInMillis == start && start <= end
    }

    fun fresh(start: Long, end: Long, post: Long, event: Long, ongoing: Boolean = false) =
        post in maxOf(start, end - 6 * 3600000L)..end &&
            (event == 0L || event in start..post || (ongoing && event in 1 until start))

    private const val number = """(?:[1-9][0-9]{0,2}[, ][0-9]{3}|[1-9][0-9]{0,4})"""
    private val format = Regex(
        """(?:华为运动健康|运动健康|vivo健康|荣耀运动健康|三星健康|SamsungHealth)?[|:]?""" +
        """(今日|今天|Today)?(步数|行走步数|已走|已行走|已步行|Steps)?:?""" +
        """(目标:?)?($number)(步|Steps)?(?:/(?:目标:?)?($number)(?:步|Steps)?)?""" +
        """(已走|已行走|Today)?""" +
        """(?:(?:(?<=步)[|·,、;]?|(?<=Steps)[|·,、;]?|[|·,、;]?(?=行走|走路|消耗|热量|距离))(?:行走|走路)?(?:消耗|热量|消耗热量|距离|行走距离)?:?""" +
        """[0-9]{1,5}(?:\.[0-9]{1,2})?(?:千卡|大卡|kcal|公里|km)){0,2}""",
        RegexOption.IGNORE_CASE
    )
    private val spaces = Regex("""[\s\u00a0\u3000\u202f]+""")
    private val gap = Regex("""(?<![0-9]) | (?![0-9])""")

    fun parse(raw: String, ongoing: Boolean): Int? {
        if (raw.length > 512) return null
        val text = raw.map { if (it in '！'..'～') it - 0xfee0 else it }.joinToString("")
            .replace(spaces, " ").trim().replace(gap, "")
        val g = format.matchEntire(text)?.groupValues ?: return null
        val walked = g[7] == "已走" || g[7] == "已行走"
        if (g[3].isNotEmpty() && (!walked || g[6].isEmpty())) return null
        if (g[2].isEmpty() && g[5].isEmpty() && !walked) return null
        if (g[1].isEmpty() && !g[7].equals("Today", true) && !ongoing) return null
        fun digits(value: String) = value.replace(",", "").replace(" ", "").toInt()
        if (g[6].isNotEmpty() && digits(g[6]) !in 1..99999) return null
        return digits(g[4]).takeIf { it in 1..99999 }
    }
}