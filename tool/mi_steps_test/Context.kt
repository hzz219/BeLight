package android.content
import android.database.Cursor
import android.os.CancellationSignal

open class Context {
    val packageManager = android.content.pm.PackageManager()
    val contentResolver = Resolver()
    val grants = mutableSetOf("miui.permission.READ_STEPS", "android.permission.ACTIVITY_RECOGNITION")
    fun checkSelfPermission(name: String) = if (name in grants) 0 else -1
}
class Resolver {
    var calls = 0
    var cursor: Cursor? = null
    var onQuery: (CancellationSignal) -> Unit = {}
    var valid = false
    fun query(uri: String, columns: Array<String>, selection: String, args: Array<String>,
              order: String, signal: CancellationSignal): Cursor? {
        calls++
        valid = uri == "content://com.miui.providers.steps/item" &&
            columns.toSet() == setOf("_id","_begin_time","_end_time","_mode","_steps") &&
            selection == "_begin_time >= ? AND _end_time > ? AND _end_time <= ? AND _mode IN (2,3)" &&
            args.toList() == listOf("1700000000000","1700000000000","1700080000000") &&
            order == "_id ASC"
        onQuery(signal)
        return cursor
    }
}
