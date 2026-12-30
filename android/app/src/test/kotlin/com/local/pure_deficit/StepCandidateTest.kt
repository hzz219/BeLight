package com.local.pure_deficit

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class StepCandidateTest {
    private fun parse(vararg rows: String) = stepCandidate(rows.mapIndexed { i, s ->
        StepLine(s, 0, i * 60, 500, i * 60 + 40)
    })

    @Test fun readsPersonalProgress() {
        assertEquals(4321, parse("每日活动", "步数 4,321 / 8,000 步"))
        assertEquals(4321, parse("今日步数：４，３２１步／８，０００步"))
        assertEquals(4321, parse("我的步数", "4 321", "步", "目标8000"))
        assertEquals(4321, parse("华为运动健康", "今日", "4321步", "距离", "3.51公里"))
        assertEquals(4321, parse("小米运动健康", "步数", "4321 / 8000"))
        assertEquals(4321, parse("微信运动", "我的步数", "4321"))
        assertEquals(4321, parse("今日步数4321步 目标8000步"))
        assertEquals(4321, stepCandidate(listOf(
            StepLine("目标8000", 300, 10, 500, 42),
            StepLine("4321步", 110, 5, 240, 45),
            StepLine("步数", 0, 10, 80, 42)
        )))
    }

    @Test fun rejectsUnreliableCounts() {
        for (s in listOf("排行榜", "好友", "排名", "昨日", "昨天", "前天", "周报", "今日部分", "已含")) {
            assertNull(parse("微信运动", s, "我的步数", "4321步"))
        }
        for (s in listOf("目标步数8000步", "目标 8000 步", "热量4321千卡", "21:23", "步数0步",
            "步数100001步", "步数-4步", "步数4.321公里", "步数4,32步", "4321", "8000步")) {
            assertNull(parse(s))
        }
        assertNull(parse("每日活动", "消耗", "321 / 500", "千卡"))
        assertNull(parse("今日部分 0 步", "已含 3,000 步"))
        assertNull(parse("今日步数", "4321步", "我的步数", "5000步"))
        assertNull(parse("每日活动", "321/500", "千卡"))
        assertNull(parse("今日步数", "321", "千卡"))
        assertNull(parse("今日步数 0 / 8,000步"))
        assertNull(parse("步数目标", "8000步"))
        assertNull(parse("微信运动", "目标", "8000步"))
    }
}
