package com.local.pure_deficit

// TYPE_STEP_COUNTER may replay the last value immediately, even in a fresh
// process. Keep that sample as a fallback while waiting for real movement.
internal class CounterWindow(private val previous: Long?) {
    private var repeated: Long? = null
    fun accept(value: Long): Long? {
        if (value != previous) return value
        repeated = value
        return null
    }

    fun timeout(): Long? = repeated
}
