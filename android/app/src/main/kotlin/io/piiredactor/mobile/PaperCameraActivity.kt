package io.piiredactor.mobile

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.util.Size
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import java.io.ByteArrayOutputStream
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicReference

/**
 * Zero-disk CameraX capture activity for paper documents (P1-1).
 * Captured JPEG bytes stay strictly in RAM and are never written to gallery or external storage.
 */
class PaperCameraActivity : ComponentActivity() {
    companion object {
        private val pendingCapturedJpeg = AtomicReference<ByteArray?>(null)

        fun consumeCapturedJpeg(): ByteArray? = pendingCapturedJpeg.getAndSet(null)
    }

    private lateinit var previewView: PreviewView
    private var imageCapture: ImageCapture? = null
    private lateinit var cameraExecutor: ExecutorService
    private var capturing = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        pendingCapturedJpeg.set(null)
        cameraExecutor = Executors.newSingleThreadExecutor()

        val root = FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
        }

        previewView = PreviewView(this).apply {
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT
            )
            scaleType = PreviewView.ScaleType.FILL_CENTER
        }
        root.addView(previewView)

        val topHint = TextView(this).apply {
            text = "原图不入相册"
            setTextColor(Color.WHITE)
            textSize = 13f
            setPadding(32, 16, 32, 16)
            background = GradientDrawable().apply {
                setColor(0x99000000.toInt())
                cornerRadius = 999f
            }
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.TOP or Gravity.CENTER_HORIZONTAL
            ).apply {
                topMargin = 96
            }
        }
        root.addView(topHint)

        val cancelBtn = TextView(this).apply {
            text = "取消"
            setTextColor(Color.WHITE)
            textSize = 15f
            setPadding(36, 20, 36, 20)
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM or Gravity.START
            ).apply {
                leftMargin = 48
                bottomMargin = 104
            }
            setOnClickListener {
                setResult(Activity.RESULT_CANCELED)
                finish()
            }
        }
        root.addView(cancelBtn)

        val shutterBtn = View(this).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.WHITE)
                setStroke(10, 0xCCFAF8F5.toInt())
            }
            contentDescription = "拍摄纸质单据"
            layoutParams = FrameLayout.LayoutParams(168, 168, Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL).apply {
                bottomMargin = 72
            }
            setOnClickListener { captureInMemory() }
        }
        root.addView(shutterBtn)

        setContentView(root)
        startCamera()
    }

    private fun startCamera() {
        val providerFuture = ProcessCameraProvider.getInstance(this)
        providerFuture.addListener({
            try {
                val provider = providerFuture.get()
                val selector = when {
                    provider.hasCamera(CameraSelector.DEFAULT_BACK_CAMERA) ->
                        CameraSelector.DEFAULT_BACK_CAMERA
                    provider.hasCamera(CameraSelector.DEFAULT_FRONT_CAMERA) ->
                        CameraSelector.DEFAULT_FRONT_CAMERA
                    provider.availableCameraInfos.isNotEmpty() ->
                        CameraSelector.Builder().build()
                    else -> null
                }
                if (selector == null) {
                    android.widget.Toast.makeText(
                        this,
                        "当前设备未检测到可用摄像头",
                        android.widget.Toast.LENGTH_SHORT
                    ).show()
                    setResult(Activity.RESULT_CANCELED)
                    finish()
                    return@addListener
                }
                val preview = Preview.Builder().build().also {
                    it.surfaceProvider = previewView.surfaceProvider
                }
                val resolutionSelector = ResolutionSelector.Builder()
                    .setAspectRatioStrategy(AspectRatioStrategy.RATIO_4_3_FALLBACK_AUTO_STRATEGY)
                    .setResolutionStrategy(
                        ResolutionStrategy(
                            Size(2560, 1920),
                            ResolutionStrategy.FALLBACK_RULE_CLOSEST_LOWER_THEN_HIGHER
                        )
                    )
                    .build()
                val capture = ImageCapture.Builder()
                    .setCaptureMode(ImageCapture.CAPTURE_MODE_MINIMIZE_LATENCY)
                    .setResolutionSelector(resolutionSelector)
                    .setJpegQuality(90)
                    .build()
                imageCapture = capture
                provider.unbindAll()
                provider.bindToLifecycle(this, selector, preview, capture)
            } catch (_: Throwable) {
                android.widget.Toast.makeText(
                    this,
                    "无法启动相机，请检查设备摄像头状态",
                    android.widget.Toast.LENGTH_SHORT
                ).show()
                setResult(Activity.RESULT_CANCELED)
                finish()
            }
        }, ContextCompat.getMainExecutor(this))
    }

    private fun captureInMemory() {
        val capture = imageCapture ?: return
        if (capturing) return
        capturing = true

        capture.takePicture(
            cameraExecutor,
            object : ImageCapture.OnImageCapturedCallback() {
                override fun onCaptureSuccess(image: ImageProxy) {
                    try {
                        val buffer = image.planes[0].buffer
                        val raw = ByteArray(buffer.remaining())
                        buffer.get(raw)
                        val rotation = image.imageInfo.rotationDegrees
                        val finalBytes = if (rotation != 0) {
                            rotateJpegInMemory(raw, rotation)
                        } else {
                            raw
                        }
                        pendingCapturedJpeg.set(finalBytes)
                        runOnUiThread {
                            setResult(Activity.RESULT_OK)
                            finish()
                        }
                    } catch (_: Throwable) {
                        runOnUiThread {
                            setResult(Activity.RESULT_CANCELED)
                            finish()
                        }
                    } finally {
                        image.close()
                    }
                }

                override fun onError(exception: ImageCaptureException) {
                    runOnUiThread {
                        setResult(Activity.RESULT_CANCELED)
                        finish()
                    }
                }
            }
        )
    }

    private fun rotateJpegInMemory(raw: ByteArray, degrees: Int): ByteArray {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(raw, 0, raw.size, bounds)
        val maxSide = maxOf(bounds.outWidth, bounds.outHeight)
        var sample = 1
        while (maxSide / (sample * 2) >= 2560) {
            sample *= 2
        }
        val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sample }
        val bmp = BitmapFactory.decodeByteArray(raw, 0, raw.size, decodeOpts) ?: return raw
        val matrix = Matrix().apply { postRotate(degrees.toFloat()) }
        val rotated = Bitmap.createBitmap(bmp, 0, 0, bmp.width, bmp.height, matrix, true)
        if (rotated !== bmp) bmp.recycle()
        return try {
            val baos = ByteArrayOutputStream()
            rotated.compress(Bitmap.CompressFormat.JPEG, 90, baos)
            baos.toByteArray()
        } finally {
            rotated.recycle()
        }
    }

    override fun onDestroy() {
        cameraExecutor.shutdown()
        super.onDestroy()
    }
}
