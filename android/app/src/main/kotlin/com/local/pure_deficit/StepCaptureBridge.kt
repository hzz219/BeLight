package com.local.pure_deficit

import android.app.Activity
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

internal class StepCaptureBridge(private val host: Activity) : MethodChannel.MethodCallHandler {
    companion object {
        const val REQUEST = 706
    }

    private val scope = MainScope()
    private var pending: MethodChannel.Result? = null
    private var picking = false

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "pickStepCount") return result.notImplemented()
        if (pending != null || host.isDestroyed || host.isFinishing) return result.success(null)
        pending = result
        picking = true
        try {
            val picker = Intent(Intent.ACTION_OPEN_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE)
                .setType("image/*")
                .putExtra(Intent.EXTRA_LOCAL_ONLY, true)
            host.startActivityForResult(picker, REQUEST)
        } catch (_: Exception) {
            picking = false
            pending = null
            result.error("PICK", "无法打开选图", null)
        }
    }

    fun complete(resultCode: Int, data: Intent?) {
        val result = pending ?: return
        if (!picking) return
        picking = false
        if (resultCode != Activity.RESULT_OK) {
            pending = null
            return result.success(null)
        }
        val uri = data?.data
        if (uri == null || uri.scheme != ContentResolver.SCHEME_CONTENT) {
            pending = null
            return result.error("READ", "无法读取图片", null)
        }
        val context = host.applicationContext
        scope.launch {
            val count = withContext(Dispatchers.IO) { readStepImage(context, uri) }
            pending = null
            if (count == null) result.error("OCR", "未识别到当日步数", null)
            else result.success(count)
        }
    }

    fun close() {
        scope.cancel()
        picking = false
        pending?.success(null)
        pending = null
    }
}

// Only the selected URI is opened. Neither image bytes nor OCR text leave this call.
internal fun readStepImage(context: Context, uri: Uri): Int? {
    val resolver = context.contentResolver
    return try {
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, options) }
        if (options.outWidth !in 32..32768 || options.outHeight !in 32..32768) return null
        options.inJustDecodeBounds = false
        options.inSampleSize = 1
        while (options.outWidth.toLong() * options.outHeight / options.inSampleSize / options.inSampleSize > 4_000_000 ||
            maxOf(options.outWidth, options.outHeight) / options.inSampleSize > 4096) {
            options.inSampleSize *= 2
        }
        val bitmap = resolver.openInputStream(uri)?.use {
            BitmapFactory.decodeStream(it, null, options)
        } ?: return null
        try {
            recognizeSteps(bitmap)
        } finally {
            bitmap.recycle()
        }
    } catch (_: Exception) {
        null
    } catch (_: OutOfMemoryError) {
        null
    }
}

private fun recognizeSteps(bitmap: Bitmap): Int? {
    val recognizer = TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build())
    try {
        val result = Tasks.await(recognizer.process(InputImage.fromBitmap(bitmap, 0)))
        val lines = result.textBlocks.flatMap { it.lines }.mapNotNull {
            val box = it.boundingBox ?: return@mapNotNull null
            StepLine(it.text, box.left, box.top, box.right, box.bottom)
        }
        return stepCandidate(lines)
    } finally {
        recognizer.close()
    }
}
