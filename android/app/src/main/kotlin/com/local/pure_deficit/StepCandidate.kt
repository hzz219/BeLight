package com.local.pure_deficit

internal data class StepLine(
    val text: String, val left: Int, val top: Int, val right: Int, val bottom: Int
) {
    val height get() = bottom - top
    val center get() = (top + bottom) / 2
}

private val forbidden = Regex(
    "排行|排名|名次|榜单|冠军|获赞|战胜|他人|她的步数|他的步数|历史步数|前日|目标步数设置|" +
        "好友|朋友|点赞|赞过|步数榜|昨日|昨天|前天|上周|周报|月报|平均步数|今日部分|已含|基础步数|" +
        "过去7天|日均|累计步数|本周|本月|我的名次|昨日步数|对方|好友动态|步数挑战"
)
private val dashboard = Regex("每日活动|今日活动|运动健康|小米运动|华为健康|微信运动|今日步数|今天步数|我的步数|步数统计")
private val label = Regex("(?:今日|今天|我的|当日|当前)?(?:行走)?步数(?:\\(步\\))?[:]?|(?:今日|今天|我的)[:]?")
private const val NUMBER = """(?:[1-9]\d{0,2}(?:,| )\d{3}|[1-9]\d{0,5})"""
private val value = Regex("""($NUMBER)(步)?(?:(/|目标:?|/目标:?)($NUMBER)步?)?""")

// A widget may share an OCR line with other icons or numbers.
private val progressWithUnit = Regex("""(?<![\d,.+\-/])($NUMBER)步?/($NUMBER)步""")
private val nonStep = Regex("目标|消耗|热量|卡路里|距离|公里|千卡|大卡|kcal|分钟|时长", RegexOption.IGNORE_CASE)

private fun normalize(text: String): String = text.map {
    if (it in '！'..'～') it - 0xfee0 else it
}.joinToString("").trim().replace(Regex("""\s+"""), " ")
    .replace(Regex("""(?<!\d) | (?!\d)"""), "")

private fun rowTexts(lines: List<StepLine>): List<String> {
    val rows = mutableListOf<MutableList<StepLine>>()
    for (line in lines.sortedBy { it.center }) {
        val row = rows.lastOrNull()
        if (row != null && line.center - row.first().center <= maxOf(line.height, row.first().height) / 2) {
            row.add(line)
        } else rows.add(mutableListOf(line))
    }
    return rows.map { row ->
        // Do not combine adjacent numeric columns into a single larger number.
        normalize(row.sortedBy { it.left }.joinToString(" ") { it.text })
    }
}

internal fun stepCandidate(lines: List<StepLine>): Int? {
    val rows = rowTexts(lines)
    if (rows.any(forbidden::containsMatchIn)) return null
    val candidates = mutableSetOf<Int>()
    fun add(text: String) {
        val count = text.filter(Char::isDigit).toIntOrNull() ?: return
        if (count in 1..100000) candidates.add(count)
    }
    for ((index, row) in rows.withIndex()) {
        val before = rows.getOrNull(index - 1).orEmpty()
        val after = rows.getOrNull(index + 1).orEmpty()
        if (before.contains("目标") && !row.startsWith("今日步数")) continue
        for (ratio in progressWithUnit.findAll(row)) {
            val prefix = row.substring(0, ratio.range.first)
            if ("步数" in prefix && "目标" !in prefix && "总计" !in prefix && !prefix.endsWith("/")) {
                add(ratio.groupValues[1])
            }
        }

        val prefix = label.find(row)?.takeIf { it.range.first == 0 }?.value.orEmpty()
        val match = value.matchEntire(row.removePrefix(prefix)) ?: continue
        val unit = match.groupValues[2].isNotEmpty() || after == "步" || row.endsWith("步")
        if (!unit && after.matches(Regex("千卡|公里|大卡|kcal|米|分钟|卡路里", RegexOption.IGNORE_CASE))) continue
        val nearby = rows.subList(maxOf(0, index - 3), index + 1)
        val personal = nearby.any(dashboard::containsMatchIn)
        val name = prefix.ifEmpty { before }
        val explicit = label.matches(name) && name.contains("步数")
        if (prefix.isEmpty() && nonStep.containsMatchIn(before)) continue
        if (explicit || (unit && (label.matches(name) || personal))) {
            add(match.groupValues[1])
        }
    }
    return candidates.singleOrNull()
}
