package com.local.pure_deficit

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class CounterWindowTest {
    @Test fun coldReplayThenMovement() {
        val samples = CounterWindow(50000)
        assertNull(samples.accept(50000))
        assertEquals(50120L, samples.accept(50120))
    }

    @Test fun timeoutAndCancellation() {
        var samples: CounterWindow? = CounterWindow(50000)
        assertNull(samples?.timeout())
        assertNull(samples?.accept(50000))
        assertEquals(50000L, samples?.timeout())
        samples = null
        assertNull(samples?.timeout())
    }

    @Test fun baselineAndRebootPassThrough() {
        assertEquals(50000L, CounterWindow(null).accept(50000))
        assertEquals(40L, CounterWindow(50000).accept(40))
    }
}
