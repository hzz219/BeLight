package com.local.pure_deficit

import java.time.ZoneId
import java.time.ZonedDateTime
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.*
import org.junit.Assert.*
import org.junit.Test

class VivoStepsTest {
    private val zone = ZoneId.of("Asia/Shanghai")
    private val midnight = ZonedDateTime.of(2026, 12, 30, 0, 0, 0, 0, zone).toInstant().toEpochMilli()
    private val start = midnight + 14_400_000L
    private val end = start + 1_000L
    private val snapshot = VivoSnapshot()
    private suspend fun read(
        from: Long = start, to: Long = end, now: () -> Long = { to },
        owner: () -> String? = { "signed" }, source: VivoSnapshot = snapshot,
        request: (Boolean) -> Any? = { if (it) 2497 else 1 }
    ) = source.read(from, to, now, { zone }, owner, request)

    @Test fun phoneCompatibility() {
        assertTrue(VivoSnapshot.phone("vivo", "iQOO", "Z10 Turbo+"))
        assertTrue(VivoSnapshot.phone("VIVO", "vivo", "V123"))
        assertFalse(VivoSnapshot.phone("other", "iQOO", "V123"))
        assertFalse(VivoSnapshot.phone("vivo", "other", "V123"))
        assertFalse(VivoSnapshot.phone("vivo", "iQOO", "unknown"))
    }

    @Test fun replyCompatibility() {
        fun decode(vararg fields: Pair<String, Any?>): Long? {
            val map = mapOf(*fields)
            return VivoSnapshot.decode(true, map.keys) {
                check(it in setOf("ret_code", "step"))
                map[it]
            }
        }
        assertEquals(2497L, decode("step" to 2497, "ret_code" to 0, "calorie" to 3f, "distance" to 5f))
        assertEquals(0L, decode("step" to 0L))
        assertEquals(2497L, decode("step" to 2497, "extraMetric" to 42))
        assertNull(decode("step" to 2497, "errorCode" to 7))
        assertNull(decode("step" to 0, "ret_code" to 1))
        assertNull(decode("step" to 0, "ret_code" to null))
        assertNull(decode("step" to 0, "error" to true))
        assertNull(decode("distance" to 1))
        assertNull(VivoSnapshot.decode(false, setOf("step")) { 1 })
        assertEquals(1L, VivoSnapshot.decode(false, setOf("can_step")) { 1 })
    }

    @Test fun repeatedTotalAndRealZero() = runBlocking {
        repeat(2) { assertEquals(2497L, read()) }
        assertEquals(0L, read { if (it) 0L else 1 })
        assertEquals(200000L, read { if (it) 200000 else 1 })
        for (v in listOf(null, -1, 200001, Long.MAX_VALUE, "0", 1.5, Double.NaN, true))
            assertNull(read { if (it) v else 1 })
    }

    @Test fun noAccessOrCapability() = runBlocking {
        assertNull(read(owner = { null }) { fail("unauthorized") })
        for (v in listOf(null, 0, 2, true, "1")) {
            assertNull(read { assertFalse(it); v })
        }
        assertNull(read { throw SecurityException() })
        assertNull(read { if (it) throw IllegalStateException() else 1 })
        for (stop in 2..3) {
            var count = 0
            assertNull(read(owner = { if (++count == stop) null else "signed" }))
        }
        var n = 0
        assertNull(read(owner = { (++n).toString() }) { assertFalse(it); 1 })
    }

    @Test fun ledgerAndCalendar() = runBlocking {
        assertEquals(2497L, read(to = start))
        assertNull(read(from = midnight))
        assertNull(read(from = start - 86400000L, to = start - 1))
        assertNull(read(now = { end - 1 }))
        assertNull(read(now = { end + 60001L }))
        val last = midnight + 86400000L - 1
        var time = last
        assertNull(read(to = last, now = { time }) { if (it) time++; 1 })
        var tz = zone
        assertNull(snapshot.read(start, end, { end }, { tz }, { "signed" }) {
            tz = ZoneId.of("UTC")
            1
        })
    }

    @Test fun timeoutAndOverlap() = runBlocking {
        val source = VivoSnapshot(250)
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        val finished = CountDownLatch(1)
        val task = async(start = CoroutineStart.UNDISPATCHED) {
            read(source = source) {
                assertFalse(it)
                entered.countDown()
                release.await(3, TimeUnit.SECONDS)
                finished.countDown()
                1
            }
        }
        try {
            assertTrue(entered.await(2, TimeUnit.SECONDS))
            assertNull(read(source = source) { fail("overlap") })
            assertNull(task.await())
            assertNull(read(source = source) { fail("still blocked") })
        } finally {
            release.countDown()
            assertTrue(finished.await(2, TimeUnit.SECONDS))
        }
    }
}
