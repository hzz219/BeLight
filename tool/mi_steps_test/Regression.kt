package com.local.pure_deficit

import android.app.Activity
import android.content.pm.Provider
import android.database.Cursor
import android.os.Build
import kotlinx.coroutines.runBlocking
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

private const val START = 1700000000000L
private const val END = 1700080000000L
private fun row(id: Long = 1, mode: Long = 2, steps: Any? = 20L,
                begin: Long = START, finish: Long = END) =
    listOf(mode, id, steps, finish, begin)

fun main() = runBlocking {
    val a = Activity()
    val pm = a.packageManager
    val resolver = a.contentResolver
    val main = Thread.currentThread()
    suspend fun read() = MiSteps.read(a, START, END)
    suspend fun expect(expected: Long?, vararg rows: List<Any?>) {
        val calls = resolver.calls
        val cursor = Cursor(rows.toList())
        resolver.cursor = cursor
        check(read() == expected)
        check(cursor.closed && resolver.valid && resolver.calls == calls + 1)
    }
    suspend fun unavailable() {
        check(!MiSteps.available(a) && read() == null && resolver.calls == 0)
    }
    for (name in listOf("POCO", "Xiaomi", "redmi")) {
        Build.BRAND = name
        check(MiSteps.available(a))
    }
    Build.BRAND = "Other"
    unavailable()
    Build.BRAND = "Redmi"
    Build.MANUFACTURER = "Other"
    unavailable()
    Build.MANUFACTURER = "Xiaomi"
    pm.phone = false
    unavailable()
    pm.phone = true
    pm.provider = null
    unavailable()
    val p = Provider()
    pm.provider = p
    p.exported = false
    unavailable()
    p.exported = true
    p.applicationInfo.flags = 0
    unavailable()
    p.applicationInfo.flags = 128
    p.enabled = false
    unavailable()
    p.enabled = true
    a.grants.clear()
    check(MiSteps.available(a) && read() == null)
    a.grants.add("android.permission.ACTIVITY_RECOGNITION")
    check(read() == null)
    a.grants.clear()
    a.grants.add("miui.permission.READ_STEPS")
    Build.VERSION.SDK_INT = 29
    check(read() == null && resolver.calls == 0)
    Build.VERSION.SDK_INT = 23
    expect(20, row())
    Build.VERSION.SDK_INT = 36
    a.grants.add("android.permission.ACTIVITY_RECOGNITION")
    val calls = resolver.calls
    for ((s,e) in listOf(END to START, START to START, START/1000 to END/1000,
        START to START + 27*3600000, Long.MAX_VALUE-1 to Long.MAX_VALUE)) {
        check(MiSteps.read(a,s,e) == null)
    }
    check(resolver.calls == calls)
    var offMain = false
    resolver.onQuery = { offMain = Thread.currentThread() !== main }
    repeat(2) {
        expect(50, row(), row(), row(2,3,30L), row(3,11), row(4,0),
            row(5,begin=START-1), row(6,finish=END+1), row(7,finish=START),
            row(8,begin=START/1000,finish=END/1000))
    }
    check(offMain)
    expect(null)
    expect(null, row(mode=11))
    expect(null, row(), row(steps=19L))
    expect(null, row(begin=END,finish=END-1))
    expect(0, row(steps=0L))
    expect(200000, row(steps=200000L))
    expect(null, row(steps=200000L), row(2))
    for (bad in listOf(null, "5", 0.5, -1L, Long.MAX_VALUE)) expect(null, row(), row(2,steps=bad))
    expect(null, *Array(4097) { row() })
    for (cursor in listOf(Cursor(listOf(row()),2), Cursor(listOf(row())).apply { failAt = 1 })) {
        resolver.cursor = cursor
        check(read() == null && cursor.closed)
    }
    resolver.cursor = null
    check(read() == null)
    resolver.onQuery = { throw SecurityException() }
    check(read() == null)
    val cancelled = CountDownLatch(1)
    resolver.onQuery = { signal ->
        val deadline = System.nanoTime() + 8_000_000_000L
        while (!signal.cancelled && System.nanoTime() < deadline) Thread.sleep(10)
        if (signal.cancelled) cancelled.countDown()
    }
    check(read() == null && cancelled.await(2, TimeUnit.SECONDS))
    println("MiSteps JVM regression passed")
}
