package com.local.pure_deficit

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.util.Size
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.core.Preview
import androidx.camera.core.UseCaseGroup
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat

/** A user-initiated, rear-camera-only capture. No image review or networking. */
class TableCameraActivity : ComponentActivity() {
    private val main by lazy { ContextCompat.getMainExecutor(this) }
    private lateinit var token: String
    private lateinit var preview: PreviewView
    private lateinit var shutter: Button
    private lateinit var light: Button
    private lateinit var status: TextView
    private var provider: ProcessCameraProvider? = null
    private var stream: Preview? = null
    private var camera: Camera? = null
    private var capture: ImageCapture? = null
    private var generation = 0
    private var interrupted = false
    private var shooting = false
    private var done = false
    private var foreground = false
    private var permissionPending = false
    private val timeout = Runnable { if (!done && !shutter.isEnabled) fail() }
    private val permission = registerForActivityResult(ActivityResultContracts.RequestPermission()) {
        permissionPending = false
        if (!it) fail() else if (foreground) start()
    }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        token = intent.getStringExtra(TableCameraBridge.TOKEN).orEmpty()
        // Recreated activities never take a photo or start a new camera session.
        // Only recoverTable can consume an already committed file after process death.
        if (state != null || !token.matches(Regex("[0-9a-f]{32}"))) {
            done = true
            finish()
            return
        }
        layout()
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() = close(RESULT_CANCELED)
        })
        if (!granted()) {
            permissionPending = true
            try {
                permission.launch(Manifest.permission.CAMERA)
            } catch (_: Exception) { fail() }
        }
    }

    private fun granted() = checkSelfPermission(Manifest.permission.CAMERA) ==
        PackageManager.PERMISSION_GRANTED

    override fun onResume() {
        super.onResume()
        foreground = true
        if (done || permissionPending) return
        if (!granted()) fail() else start()
    }

    override fun onPause() {
        foreground = false
        if (!done && !permissionPending) {
            // Stop the camera immediately. A frame already captured may still
            // finish writing. Never start another capture or upload on resume.
            if (shooting) interrupted = true
            release()
            if (shooting && !done) preview.postDelayed(timeout, 12000)
        }
        super.onPause()
    }

    override fun onDestroy() {
        done = true
        if (::preview.isInitialized) release()
        super.onDestroy()
    }

    override fun onConfigurationChanged(config: Configuration) {
        super.onConfigurationChanged(config)
        if (!done && foreground && !shooting && !permissionPending) {
            release()
            preview.post { if (foreground && !done && !shooting) start() }
        }
    }

    private fun release() {
        generation++
        preview.removeCallbacks(timeout)
        shutter.isEnabled = false
        camera?.cameraInfo?.torchState?.removeObservers(this)
        camera?.cameraInfo?.cameraState?.removeObservers(this)
        camera = null
        val owned = listOfNotNull(stream, capture)
        stream = null
        capture = null
        if (owned.isNotEmpty()) provider?.unbind(*owned.toTypedArray())
        provider = null
        light.visibility = View.INVISIBLE
    }

    private fun fail() = close(RESULT_FIRST_USER)

    private fun close(code: Int) {
        if (done) return
        done = true
        val outcome = if (interrupted) TableCameraBridge.INTERRUPTED else code
        setResult(outcome, Intent().putExtra(TableCameraBridge.TOKEN, token))
        release()
        finish()
    }

    private fun start() {
        if (!foreground || done || shooting || capture != null) return
        val epoch = ++generation
        status.text = "正在打开相机…"
        preview.removeCallbacks(timeout)
        preview.postDelayed(timeout, 10000)
        preview.post {
            if (epoch != generation || !foreground || done) return@post
            try {
                val future = ProcessCameraProvider.getInstance(this)
                future.addListener({
                    if (epoch != generation || !foreground || done) return@addListener
                    try {
                        val manager = future.get()
                        provider = manager
                        val selector = CameraSelector.DEFAULT_BACK_CAMERA
                        if (!manager.hasCamera(selector) || !granted()) return@addListener fail()
                        val stream = Preview.Builder().build()
                        stream.setSurfaceProvider(preview.surfaceProvider)
                        val photo = ImageCapture.Builder()
                            .setTargetRotation(preview.display.rotation)
                            .setCaptureMode(ImageCapture.CAPTURE_MODE_MINIMIZE_LATENCY)
                            .setResolutionSelector(ResolutionSelector.Builder()
                                .setResolutionStrategy(ResolutionStrategy(Size(1600,1200),
                                    ResolutionStrategy.FALLBACK_RULE_CLOSEST_LOWER_THEN_HIGHER))
                                .build())
                            .build()
                        val group = UseCaseGroup.Builder().addUseCase(stream).addUseCase(photo)
                        preview.viewPort?.let { group.setViewPort(it) }
                        val bound = manager.bindToLifecycle(this, selector, group.build())
                        this.stream = stream
                        camera = bound
                        capture = photo
                        bound.cameraInfo.cameraState.observe(this) {
                            if (epoch == generation && it.error != null) fail()
                        }
                        if (bound.cameraInfo.hasFlashUnit()) {
                            light.visibility = View.VISIBLE
                            bound.cameraInfo.torchState.observe(this) {
                                light.text = if (it == 1) "关灯" else "开灯"
                            }
                        }
                        updateReady()
                    } catch (_: Exception) { fail() }
                }, main)
            } catch (_: Exception) { fail() }
        }
    }

    private fun updateReady() {
        if (done || shooting || !foreground || capture == null) return
        val ready = preview.previewStreamState.value == PreviewView.StreamState.STREAMING
        shutter.isEnabled = ready
        shutter.alpha = if (ready) 1f else .45f
        status.text = if (ready) "按一次快门，拍完自动返回" else "正在打开相机…"
        preview.removeCallbacks(timeout)
        if (!ready) preview.postDelayed(timeout, 10000)
    }

    private fun shoot() {
        val photo = capture ?: return
        if (done || shooting || !foreground || !shutter.isEnabled) return
        if (!granted()) return fail()
        shooting = true
        shutter.isEnabled = false
        shutter.alpha = .45f
        light.isEnabled = false
        status.text = "正在保存…"
        preview.postDelayed(timeout, 12000)
        try {
            val tmp = TableCameraBridge.file(this, token, true)
            val target = TableCameraBridge.file(this, token)
            photo.targetRotation = preview.display.rotation
            photo.takePicture(ImageCapture.OutputFileOptions.Builder(tmp).build(), main,
                object : ImageCapture.OnImageSavedCallback {
                    override fun onImageSaved(result: ImageCapture.OutputFileResults) {
                        try {
                            if (done) return
                            if (!granted() || tmp.length() !in 1L..16777216L ||
                                target.exists() || !tmp.renameTo(target)) return fail()
                            close(RESULT_OK)
                        } catch (_: Exception) { fail() } finally { tmp.delete() }
                    }
                    override fun onError(error: ImageCaptureException) {
                        tmp.delete()
                        fail()
                    }
                })
        } catch (_: Exception) { fail() }
    }

    private fun dp(n: Int) = (n * resources.displayMetrics.density).toInt()
    private fun control(title: String) = Button(this).apply {
        text = title
        isAllCaps = false
        textSize = 16f
        setTextColor(Color.WHITE)
        backgroundTintList = null
        setBackgroundColor(Color.TRANSPARENT)
        minWidth = 0
        minimumWidth = 0
        setPadding(0,0,0,0)
    }

    private fun layout() {
        WindowCompat.setDecorFitsSystemWindows(window, false)
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.rgb(10,17,26))
        }
        ViewCompat.setOnApplyWindowInsetsListener(root) { view, insets ->
            val pad = insets.getInsets(WindowInsetsCompat.Type.systemBars() or
                WindowInsetsCompat.Type.displayCutout())
            view.setPadding(pad.left,pad.top,pad.right,pad.bottom)
            insets
        }
        val top = LinearLayout(this).apply { gravity = Gravity.CENTER_VERTICAL }
        top.addView(control("返回").apply { setOnClickListener { close(RESULT_CANCELED) } },dp(68),dp(56))
        top.addView(TextView(this).apply {
            text = "拍整桌"
            textSize = 19f
            gravity = Gravity.CENTER
            setTextColor(Color.WHITE)
        },LinearLayout.LayoutParams(0,-2,1f))
        light = control("开灯").apply {
            visibility = View.INVISIBLE
            setOnClickListener {
                val bound = camera ?: return@setOnClickListener
                try {
                    val task = bound.cameraControl.enableTorch(bound.cameraInfo.torchState.value != 1)
                    task.addListener({
                        try { task.get() } catch (_: Exception) {
                            if (!done && bound == camera && !shooting) status.text = "无法开灯，仍可拍照"
                        }
                    },main)
                } catch (_: Exception) { status.text = "无法开灯，仍可拍照" }
            }
        }
        top.addView(light,dp(68),dp(56))
        root.addView(top,-1,-2)
        root.addView(TextView(this).apply {
            text = "把整桌菜放进画面，尽量避开人脸"
            setTextColor(Color.WHITE)
            textSize = 14f
            gravity = Gravity.CENTER
            setPadding(dp(12),0,dp(12),dp(12))
        },-1,-2)
        preview = PreviewView(this).apply {
            implementationMode = PreviewView.ImplementationMode.COMPATIBLE
            scaleType = PreviewView.ScaleType.FIT_CENTER
        }
        root.addView(preview,LinearLayout.LayoutParams(-1,0,1f))
        status = TextView(this).apply {
            gravity = Gravity.CENTER
            textSize = 14f
            setTextColor(Color.rgb(197,219,241))
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
            setPadding(0,dp(8),0,dp(6))
        }
        root.addView(status,-1,-2)
        val ring = FrameLayout(this).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setStroke(dp(3),Color.WHITE)
            }
        }
        shutter = control("").apply {
            contentDescription = "拍下整桌"
            isEnabled = false
            alpha = .45f
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.WHITE)
            }
            setOnClickListener { shoot() }
        }
        ring.addView(shutter,FrameLayout.LayoutParams(dp(62),dp(62),Gravity.CENTER))
        root.addView(ring,LinearLayout.LayoutParams(dp(78),dp(78)).apply {
            gravity = Gravity.CENTER_HORIZONTAL
            bottomMargin = dp(16)
        })
        setContentView(root)
        preview.previewStreamState.observe(this) { updateReady() }
    }
}
