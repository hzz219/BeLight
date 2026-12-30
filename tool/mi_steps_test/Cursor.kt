package android.database
class Cursor(val data: List<List<Any?>>, val count: Int = data.size) : java.io.Closeable {
    companion object { const val FIELD_TYPE_INTEGER = 1 }
    var closed = false
    var position = -1
    var failAt = -1
    fun moveToNext(): Boolean {
        check(++position != failAt)
        return position < data.size
    }
    fun getColumnIndexOrThrow(name: String) =
        listOf("_mode","_id","_steps","_end_time","_begin_time").indexOf(name).also { require(it >= 0) }
    fun getType(index: Int) = if (data[position][index] is Long) 1 else 0
    fun getLong(index: Int) = data[position][index] as Long
    override fun close() { closed = true }
}
