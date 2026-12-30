package android.os
object Build {
    var MANUFACTURER = "Xiaomi"
    var BRAND = "POCO"
    object VERSION { var SDK_INT = 36 }
}
class CancellationSignal {
    @Volatile var cancelled = false
    fun cancel() { cancelled = true }
    fun throwIfCanceled() { check(!cancelled) }
}
