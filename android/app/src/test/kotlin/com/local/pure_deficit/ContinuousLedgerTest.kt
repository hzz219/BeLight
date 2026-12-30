package com.local.pure_deficit

import java.time.Instant

import org.junit.Test

class ContinuousLedgerTest {
    @Test fun dailyBoundaryAndSessionOwnership() {
        val start = Instant.parse("2026-12-28T15:59:59Z").toEpochMilli()
        fun now(ms: Long) = StepClock(start + ms, 100000L + ms, "Asia/Shanghai", "8")
        val ledger = ContinuousLedger(now(0))
        fun sample(raw: Long, at: Long, delivery: Long = at) =
            ledger.sample(raw, now(at).elapsed * 1000000, now(delivery))
        fun read(ms: Long) = ledger.snapshot(now(ms))
        check(read(0) == mapOf("status" to "running", "count" to null, "day" to "2026-12-28"))
        sample(100,-1000,0)
        check(read(0)["count"] == null && read(0)["raw"] == 100L)
        sample(110,2000)
        check(read(2000)["count"] == 10L && read(2000)["day"] == "2026-12-28")
        sample(110,3000)
        sample(114,2500,3100)
        check(read(3200)["elapsed"] == 102000L && read(3200)["time"] == start+2000)
        val four = 14401000L
        check(read(four)["day"] == "2026-12-29" && "raw" !in read(four) && read(four)["count"] == null)
        sample(120,four-1000,four+2000)
        check(read(four+2000)["count"] == null)
        sample(125,four+1000,four+2500)
        check(read(four+2500) == mapOf("status" to "running","day" to "2026-12-29",
            "count" to 5L,"time" to start+four+1000,"elapsed" to 101000L+four,
            "raw" to 125L,"zone" to "Asia/Shanghai","boot" to "8"))
        sample(125,four+1000,four+2600)
        sample(129,four+3000)
        check(read(four+3000)["count"] == 9L)
        val next = four+86400000
        sample(200,next)
        check(read(next)["count"] == 1L)
        fun rejects(test: () -> Unit) = check(runCatching(test).isFailure)
        rejects { ledger.snapshot(now(next).copy(boot="9")) }
        rejects { ledger.snapshot(now(next).copy(zone="UTC")) }
        rejects { ledger.snapshot(now(next).copy(wall=start+next-3000)) }
        rejects { ledger.snapshot(now(0)) }
        rejects { sample(1,next+1) }
        rejects { sample(210,next+100,next+2) }

        val queued = ContinuousLedger(now(0))
        queued.sample(20, 98000000000, now(0))
        queued.sample(25, 99000000000, now(0))
        queued.sample(28, 101000000000, now(1000))
        check(queued.snapshot(now(1000))["count"] == 3L)
        rejects { queued.snapshot(now(1100).copy(wall=start+900)) }

        val night = ContinuousLedger(now(0))
        night.sample(50,100000000000,now(0))
        night.sample(62,now(four+3600000).elapsed*1000000,now(four+3600000))
        check(night.snapshot(now(four+3600000))["count"] == 12L)
        val gate = StepGate()
        check(!gate.clear(null) && gate.state("a")=="stopped")
        val first = gate.begin("a")
        check(gate.state("a")=="pending" && !gate.clear("b"))
        check(gate.clear("a") && !gate.activate(first))
        val second = gate.begin("b")
        check(!gate.activate(first) && gate.activate(second) && !gate.activate(second))
        check(gate.state("a")=="mismatch" && gate.state(null)=="mismatch")
        check(!gate.clear("a") && gate.state("b")=="running")
        check(gate.clear(null) && gate.state("b")=="stopped")
        check(StepGate().state("b")=="stopped")
    }
}
