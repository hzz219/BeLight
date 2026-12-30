package com.local.pure_deficit

import java.util.Calendar
import org.junit.Assert.*
import org.junit.Test

class StepNotificationRulesTest {
    private val rules = StepNotificationRules
    @Test fun formats() {
        listOf("今日步数 5,229 步", "今日步数 5,229 / 8,000 步", "今日已走 5229 步，距离 4.02 公里，消耗 141 千卡",
            "今日步数 ５，２２９ 步\n走路消耗 141 千卡", "今天步数：５２２９／８０００步",
            "今日步数 5,229 / 8,000 步\n距离 4.02 公里，消耗 141 千卡",
            "今日步数\n5229", "今日 5229 步", "Today: 5,229 Steps", "Steps: 5229 Today",
            "今日目标 5229/8000 已走").forEach { assertEquals(it, 5229, rules.parse(it, false)) }
        listOf("Steps: 5,229", "目标 5229/8000 已走", "已走 5229/8000 步", "步数 5 229 步",
            "华为运动健康\n5229 步").forEach {
            assertEquals(it, 5229, rules.parse(it, true))
            assertNull(it, rules.parse(it, false))
        }
    }
    @Test fun exclusions() {
        listOf("昨日步数5229步","好友今日步数5229步","今日步数 5229 步 60%","今日达标5229步","今日目标5229步",
            "今日步数目标 5229/8000 步","今日步数 5229步，还差100步","今日步数 5,229 千卡", "今日步数 5,229 公里", "今日步数 5229 千卡","今日步数 5229 公里",
            "今日步数 5229 步/分","今日步数 5229步 增加22步","今日步数+5229步","今日步数 5229 步 排名2",
            "今日步数 5229 步\n步数5555步","今日步数 5229 步 12/28","今日锻炼 5229步","本周累计5229步",
            "距离达标还差 5229 步","今日步数999999步","今日步数100,000步","今日步数0步","今日步数5,22步",
            "今日步数 5.229 步","今日步数 123步 456步","今日步数 5229步\nYesterday", "5229", "5/8000",
            "今日步数 5229/8000 千卡", "步频 133", "Steps remaining 5229", "Steps +5229", "1".repeat(513)
        ).forEach { assertNull(it, rules.parse(it, true)) }
    }
    @Test fun profileAndSelection() {
        val h = "com.huawei.health"
        assertTrue(rules.eligible(h,h,true))
        assertFalse(rules.eligible(h,h,false))
        assertFalse(rules.eligible(h,"com.vivo.health",true))
        assertFalse(rules.eligible(h,"com.tencent.mm",true))
        assertFalse(rules.eligible("com.tencent.mm","com.tencent.mm",true))
        assertEquals(4, rules.apps.size)
    }
    @Test fun dateBoundary() {
        val start = Calendar.getInstance().apply { clear(); set(2026,11,29,4,0,0) }.timeInMillis
        val hour = 3600000L
        val end = start + hour
        assertTrue(rules.validWindow(start,start,start))
        assertTrue(rules.validWindow(start,end,end+100))
        assertFalse(rules.validWindow(start,end,end-1))
        assertFalse(rules.validWindow(start,end,end+16000))
        assertFalse(rules.validWindow(start-24*hour,start-1,start-1))
        assertFalse(rules.validWindow(start,start+20*hour,start+20*hour))
        assertFalse(rules.validWindow(start-24*hour,end,end))
        assertFalse(rules.fresh(start,end,start-1,0))
        assertFalse(rules.fresh(start,end,end+1,0))
        assertFalse(rules.fresh(start,end,end,start-1))
        assertFalse(rules.fresh(start,end,end,end+1))
        assertFalse(rules.fresh(start,end+7*hour,end,0))
        assertTrue(rules.fresh(start,end,end,end))
        assertTrue(rules.fresh(start,end,start,0))
        assertTrue(rules.fresh(start,end,end,start-1,true))
        assertFalse(rules.fresh(start,end,end,end+1,true))
        assertFalse(rules.fresh(start,end,start-1,start-1,true))
    }
}