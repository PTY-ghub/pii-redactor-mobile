package io.piiredactor.mobile

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtLoggingLevel
import ai.onnxruntime.OrtSession
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import org.json.JSONObject
import zxingcpp.BarcodeReader
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Native ONNX Runtime + zxing-cpp inference manager with opaque frameHandle pool.
 * Must be invoked from a background worker thread (managed by NativeBridgePlugin).
 */
class OrtInferenceManager(private val context: Context) {
    private val nextFrameId = AtomicLong(1L)
    private val framePool = ConcurrentHashMap<Long, Bitmap>()

    @Volatile
    private var env: OrtEnvironment? = null
    @Volatile
    private var modelsRootDir: File? = null

    private val barcodeReader by lazy {
        BarcodeReader().apply {
            options.tryHarder = true
            options.tryRotate = true
        }
    }

    @Synchronized
    fun ensureModelsExtracted(): File {
        modelsRootDir?.let { if (it.isDirectory) return it }

        val manifestBytes = context.assets.open("flutter_assets/assets/models/manifest.json").use {
            it.readBytes()
        }
        val sha8 = MessageDigest.getInstance("SHA-256")
            .digest(manifestBytes)
            .take(4)
            .joinToString("") { "%02x".format(it) }

        val baseDir = File(context.noBackupFilesDir, "models")
        baseDir.mkdirs()
        val targetDir = File(baseDir, sha8)
        val readyMarker = File(targetDir, ".ready")

        if (!readyMarker.isFile) {
            val tmpDir = File(baseDir, "${sha8}.tmp")
            if (tmpDir.exists()) tmpDir.deleteRecursively()
            tmpDir.mkdirs()

            val manifestJson = JSONObject(manifestBytes.toString(Charsets.UTF_8))
            val models = manifestJson.getJSONArray("models")
            for (i in 0 until models.length()) {
                val name = models.getJSONObject(i).getString("name")
                val outFile = File(tmpDir, name)
                context.assets.open("flutter_assets/assets/models/$name").use { input ->
                    FileOutputStream(outFile).use { output ->
                        input.copyTo(output, bufferSize = 64 * 1024)
                    }
                }
            }
            File(tmpDir, ".ready").writeText("ok")
            if (targetDir.exists()) targetDir.deleteRecursively()
            if (!tmpDir.renameTo(targetDir)) {
                throw IllegalStateException("Atomic model dir rename failed")
            }
            baseDir.listFiles()?.forEach { child ->
                if (child.name != sha8 && !child.name.endsWith(".tmp")) {
                    child.deleteRecursively()
                }
            }
        }

        modelsRootDir = targetDir
        return targetDir
    }

    @Synchronized
    private fun ensureOrtEnv(): OrtEnvironment {
        env?.let { return it }
        val created = OrtEnvironment.getEnvironment(OrtLoggingLevel.ORT_LOGGING_LEVEL_FATAL)
        env = created
        return created
    }

    private fun createSessionOptions(): OrtSession.SessionOptions {
        val cores = Runtime.getRuntime().availableProcessors()
        val threads = max(1, min(2, cores / 2))
        return OrtSession.SessionOptions().apply {
            setIntraOpNumThreads(threads)
            // Use pure CPU EP (no XNNPACK) to avoid dynamic-shape SIGSEGV/SIGILL on diverse
            // ARM64 SoCs and ~150 MB extra mmap overhead on x86_64/Berberis emulators.
            setCPUArenaAllocator(false)
            setMemoryPatternOptimization(false)
            setOptimizationLevel(OrtSession.SessionOptions.OptLevel.BASIC_OPT)
        }
    }

    private fun openStageSession(modelFileName: String): OrtSession {
        val dir = ensureModelsExtracted()
        val opts = createSessionOptions()
        return try {
            ensureOrtEnv().createSession(File(dir, modelFileName).absolutePath, opts)
        } finally {
            opts.close()
        }
    }

    fun registerFrame(bitmap: Bitmap): FrameInfoDto {
        val handle = nextFrameId.getAndIncrement()
        framePool[handle] = bitmap
        return FrameInfoDto(handle, bitmap.width.toLong(), bitmap.height.toLong())
    }

    fun runOcrDetSync(frameHandle: Long): DetProbMapDto {
        val bmp = framePool[frameHandle]
            ?: throw IllegalArgumentException("Invalid frameHandle")
        val srcW = bmp.width
        val srcH = bmp.height

        val limitSide = 1280.0
        val ratio = if (max(srcW, srcH) > limitSide) {
            limitSide / max(srcW, srcH).toDouble()
        } else {
            1.0
        }
        val resizedW = max(32, (srcW * ratio).roundToInt())
        val resizedH = max(32, (srcH * ratio).roundToInt())
        val padW = ((resizedW + 31) / 32) * 32
        val padH = ((resizedH + 31) / 32) * 32

        val scaled = Bitmap.createScaledBitmap(bmp, resizedW, resizedH, true)
        val pixels = IntArray(resizedW * resizedH)
        scaled.getPixels(pixels, 0, resizedW, 0, 0, resizedW, resizedH)
        if (scaled !== bmp) scaled.recycle()

        val planeSize = padW * padH
        val inputData = FloatArray(3 * planeSize)
        val meanB = 0.485f
        val meanG = 0.456f
        val meanR = 0.406f
        val invStdB = 1.0f / 0.229f
        val invStdG = 1.0f / 0.224f
        val invStdR = 1.0f / 0.225f
        val inv255 = 1.0f / 255.0f

        for (y in 0 until resizedH) {
            val srcRow = y * resizedW
            val dstRow = y * padW
            for (x in 0 until resizedW) {
                val c = pixels[srcRow + x]
                val r = ((c ushr 16) and 0xFF) * inv255
                val g = ((c ushr 8) and 0xFF) * inv255
                val b = (c and 0xFF) * inv255
                val idx = dstRow + x
                inputData[idx] = (b - meanB) * invStdB
                inputData[planeSize + idx] = (g - meanG) * invStdG
                inputData[2 * planeSize + idx] = (r - meanR) * invStdR
            }
        }

        val ortEnv = ensureOrtEnv()
        val shape = longArrayOf(1, 3, padH.toLong(), padW.toLong())

        openStageSession("ch_PP-OCRv4_det_infer.onnx").use { session ->
            val inputName = session.inputNames.first()
            var outW = 0
            var outH = 0
            lateinit var probBytes: ByteArray
            OnnxTensor.createTensor(ortEnv, FloatBuffer.wrap(inputData), shape).use { tensor ->
                session.run(mapOf(inputName to tensor)).use { results ->
                    val outTensor = results[0] as OnnxTensor
                    val outBuf = outTensor.floatBuffer
                    val outShape = outTensor.info.shape
                    outH = outShape[2].toInt()
                    outW = outShape[3].toInt()
                    val count = outH * outW
                    probBytes = ByteArray(count)
                    for (i in 0 until count) {
                        probBytes[i] = (outBuf.get(i).coerceIn(0f, 1f) * 255f).roundToInt().toByte()
                    }
                }
            }

            // Secondary low-res pass (limitSide=448) reuses the same open session (~25 ms) to catch
            // oversized thin-stroke display/logo letters (e.g. "PCB") beyond DBNet's single-scale RF.
            if (max(srcW, srcH) >= 900 && outW > 0 && outH > 0) {
                try {
                    val lowLimit = 448.0
                    val lowRatio = lowLimit / max(srcW, srcH).toDouble()
                    val lowW = max(32, (srcW * lowRatio).roundToInt())
                    val lowH = max(32, (srcH * lowRatio).roundToInt())
                    val lowPadW = ((lowW + 31) / 32) * 32
                    val lowPadH = ((lowH + 31) / 32) * 32
                    val lowBmp = Bitmap.createScaledBitmap(bmp, lowW, lowH, true)
                    val lowPixels = IntArray(lowW * lowH)
                    lowBmp.getPixels(lowPixels, 0, lowW, 0, 0, lowW, lowH)
                    if (lowBmp !== bmp) lowBmp.recycle()

                    // Separable 5x5 dark-stroke thickening (channel min-filter) makes oversized
                    // ultra-thin display/logo letters (e.g. "PCB") visible to DBNet at 448px.
                    val erodedPixels = erodeRgb5x5(lowPixels, lowW, lowH)

                    val lowPlane = lowPadW * lowPadH
                    val lowInput = FloatArray(3 * lowPlane)
                    for (y in 0 until lowH) {
                        val sRow = y * lowW
                        val dRow = y * lowPadW
                        for (x in 0 until lowW) {
                            val c = erodedPixels[sRow + x]
                            val r = ((c ushr 16) and 0xFF) * inv255
                            val g = ((c ushr 8) and 0xFF) * inv255
                            val b = (c and 0xFF) * inv255
                            val idx = dRow + x
                            lowInput[idx] = (b - meanB) * invStdB
                            lowInput[lowPlane + idx] = (g - meanG) * invStdG
                            lowInput[2 * lowPlane + idx] = (r - meanR) * invStdR
                        }
                    }
                    val lowShape = longArrayOf(1, 3, lowPadH.toLong(), lowPadW.toLong())
                    OnnxTensor.createTensor(ortEnv, FloatBuffer.wrap(lowInput), lowShape).use { lowTensor ->
                        session.run(mapOf(inputName to lowTensor)).use { lowRes ->
                            val lt = lowRes[0] as OnnxTensor
                            val lb = lt.floatBuffer
                            val ls = lt.info.shape
                            val lh = ls[2].toInt()
                            val lw = ls[3].toInt()
                            // Build coarse occupancy mask of primary detections on lowW x lowH grid
                            // (dilated by 2 cells) so the eroded secondary pass NEVER bridges
                            // adjacent normal text lines, and ONLY fills blank regions (e.g. "PCB").
                            val primaryOcc = BooleanArray(lowW * lowH)
                            for (y in 0 until min(resizedH, outH)) {
                                val ly = ((y.toDouble() / resizedH) * lowH).toInt().coerceIn(0, lowH - 1)
                                val srcRow = y * outW
                                for (x in 0 until min(resizedW, outW)) {
                                    if ((probBytes[srcRow + x].toInt() and 0xFF) >= 76) {
                                        val lx = ((x.toDouble() / resizedW) * lowW).toInt().coerceIn(0, lowW - 1)
                                        primaryOcc[ly * lowW + lx] = true
                                    }
                                }
                            }
                            val blocked = BooleanArray(lowW * lowH)
                            for (y in 0 until lowH) {
                                for (x in 0 until lowW) {
                                    if (!primaryOcc[y * lowW + x]) continue
                                    val y0 = max(0, y - 3)
                                    val y1 = min(lowH - 1, y + 3)
                                    val x0 = max(0, x - 3)
                                    val x1 = min(lowW - 1, x + 3)
                                    for (yy in y0..y1) {
                                        val r = yy * lowW
                                        for (xx in x0..x1) {
                                            blocked[r + xx] = true
                                        }
                                    }
                                }
                            }
                            for (y in 0 until min(resizedH, outH)) {
                                val ly = ((y.toDouble() / resizedH) * lowH).toInt().coerceIn(0, lh - 1)
                                val dstRow = y * outW
                                val srcRow = ly * lw
                                val occRow = ly * lowW
                                for (x in 0 until min(resizedW, outW)) {
                                    val lx = ((x.toDouble() / resizedW) * lowW).toInt().coerceIn(0, lw - 1)
                                    if (lx < lowW && ly < lowH && blocked[occRow + lx]) continue
                                    val lv = (lb.get(srcRow + lx).coerceIn(0f, 1f) * 255f).roundToInt()
                                    val cur = probBytes[dstRow + x].toInt() and 0xFF
                                    if (lv > cur) {
                                        probBytes[dstRow + x] = lv.toByte()
                                    }
                                }
                            }
                        }
                    }
                } catch (_: Throwable) {
                    // Best-effort secondary scale; primary pass already succeeded.
                }
            }

            return DetProbMapDto(
                width = outW.toLong(),
                height = outH.toLong(),
                srcWidth = srcW.toLong(),
                srcHeight = srcH.toLong(),
                resizedWidth = resizedW.toLong(),
                resizedHeight = resizedH.toLong(),
                probMap = probBytes
            )
        }
    }

    /** Separable 5x5 RGB channel min-filter (morphological erosion) to thicken thin dark strokes. */
    private fun erodeRgb5x5(src: IntArray, w: Int, h: Int): IntArray {
        val tmp = IntArray(w * h)
        val out = IntArray(w * h)
        for (y in 0 until h) {
            val row = y * w
            for (x in 0 until w) {
                val x0 = max(0, x - 2)
                val x1 = min(w - 1, x + 2)
                var mr = 255
                var mg = 255
                var mb = 255
                for (k in x0..x1) {
                    val c = src[row + k]
                    val r = (c ushr 16) and 0xFF
                    val g = (c ushr 8) and 0xFF
                    val b = c and 0xFF
                    if (r < mr) mr = r
                    if (g < mg) mg = g
                    if (b < mb) mb = b
                }
                tmp[row + x] = (mr shl 16) or (mg shl 8) or mb
            }
        }
        for (y in 0 until h) {
            val y0 = max(0, y - 2)
            val y1 = min(h - 1, y + 2)
            val row = y * w
            for (x in 0 until w) {
                var mr = 255
                var mg = 255
                var mb = 255
                for (k in y0..y1) {
                    val c = tmp[k * w + x]
                    val r = (c ushr 16) and 0xFF
                    val g = (c ushr 8) and 0xFF
                    val b = c and 0xFF
                    if (r < mr) mr = r
                    if (g < mg) mg = g
                    if (b < mb) mb = b
                }
                out[row + x] = (mr shl 16) or (mg shl 8) or mb
            }
        }
        return out
    }

    fun cropAndRunOcrClsRecSync(frameHandle: Long, quads: List<QuadDto>): List<RecTokenRawDto> {
        val bmp = framePool[frameHandle]
            ?: throw IllegalArgumentException("Invalid frameHandle")
        if (quads.isEmpty()) return emptyList()

        val ortEnv = ensureOrtEnv()
        val paint = Paint(Paint.FILTER_BITMAP_FLAG)
        val outputs = ArrayList<RecTokenRawDto>(quads.size)

        var clsSess: OrtSession? = null
        var clsInputName: String? = null
        try {
            openStageSession("ch_PP-OCRv4_rec_infer.onnx").use { recSess ->
                val recInputName = recSess.inputNames.first()
                for ((qIdx, q) in quads.withIndex()) {
                    val pts = q.points
                    if (pts.size < 8) continue
                    val cropW = max(
                        hypot(pts[2] - pts[0], pts[3] - pts[1]),
                        hypot(pts[4] - pts[6], pts[5] - pts[7])
                    ).roundToInt().coerceIn(4, 2048)
                    val cropH = max(
                        hypot(pts[6] - pts[0], pts[7] - pts[1]),
                        hypot(pts[4] - pts[2], pts[5] - pts[3])
                    ).roundToInt().coerceIn(4, 512)

                    var lineBmp: Bitmap? = null
                    var recBmp: Bitmap? = null
                    try {
                        val cropped = Bitmap.createBitmap(cropW, cropH, Bitmap.Config.ARGB_8888)
                        val matrix = Matrix()
                        val srcPts = floatArrayOf(
                            pts[0].toFloat(), pts[1].toFloat(),
                            pts[2].toFloat(), pts[3].toFloat(),
                            pts[4].toFloat(), pts[5].toFloat(),
                            pts[6].toFloat(), pts[7].toFloat()
                        )
                        val dstPts = floatArrayOf(
                            0f, 0f,
                            cropW.toFloat(), 0f,
                            cropW.toFloat(), cropH.toFloat(),
                            0f, cropH.toFloat()
                        )
                        matrix.setPolyToPoly(srcPts, 0, dstPts, 0, 4)
                        Canvas(cropped).drawBitmap(bmp, matrix, paint)

                        lineBmp = if (cropH.toFloat() / cropW.toFloat() >= 1.5f) {
                            val rot = Matrix().apply { postRotate(-90f) }
                            Bitmap.createBitmap(cropped, 0, 0, cropW, cropH, rot, true).also {
                                cropped.recycle()
                            }
                        } else {
                            cropped
                        }

                        if (lineBmp.width.toFloat() / lineBmp.height.toFloat() < 2.5f) {
                            if (clsSess == null) {
                                clsSess = openStageSession("ch_ppocr_mobile_v2.0_cls_infer.onnx")
                                clsInputName = clsSess!!.inputNames.first()
                            }
                            if (isUpsideDown(ortEnv, clsSess!!, clsInputName!!, lineBmp)) {
                                val rot180 = Matrix().apply { postRotate(180f) }
                                val rotated = Bitmap.createBitmap(
                                    lineBmp, 0, 0, lineBmp.width, lineBmp.height, rot180, true
                                )
                                lineBmp.recycle()
                                lineBmp = rotated
                            }
                        }

                        val recH = 48
                        val recW = ((lineBmp.width.toFloat() / lineBmp.height.toFloat()) * recH)
                            .roundToInt()
                            .coerceIn(16, 1024)
                        recBmp = Bitmap.createScaledBitmap(lineBmp, recW, recH, true)
                        if (recBmp !== lineBmp) {
                            lineBmp.recycle()
                            lineBmp = null
                        }

                        val pixels = IntArray(recW * recH)
                        recBmp.getPixels(pixels, 0, recW, 0, 0, recW, recH)
                        recBmp.recycle()
                        recBmp = null

                        val plane = recW * recH
                        val recInput = FloatArray(3 * plane)
                        val scale = 1.0f / 127.5f
                        for (i in 0 until plane) {
                            val c = pixels[i]
                            recInput[i] = (c and 0xFF) * scale - 1.0f
                            recInput[plane + i] = ((c ushr 8) and 0xFF) * scale - 1.0f
                            recInput[2 * plane + i] = ((c ushr 16) and 0xFF) * scale - 1.0f
                        }

                        val shape = longArrayOf(1, 3, recH.toLong(), recW.toLong())
                        OnnxTensor.createTensor(ortEnv, FloatBuffer.wrap(recInput), shape).use { tensor ->
                            recSess.run(mapOf(recInputName to tensor)).use { results ->
                                val outTensor = results[0] as OnnxTensor
                                val outShape = outTensor.info.shape
                                val timeSteps = outShape[1].toInt()
                                val numClasses = outShape[2].toInt()
                                val buf = outTensor.floatBuffer

                                val tokenIds = IntArray(timeSteps)
                                val maxProbs = DoubleArray(timeSteps)
                                for (t in 0 until timeSteps) {
                                    val rowOff = t * numClasses
                                    var bestIdx = 0
                                    var bestVal = buf.get(rowOff)
                                    for (c in 1 until numClasses) {
                                        val v = buf.get(rowOff + c)
                                        if (v > bestVal) {
                                            bestVal = v
                                            bestIdx = c
                                        }
                                    }
                                    tokenIds[t] = bestIdx
                                    maxProbs[t] = bestVal.toDouble()
                                }
                                outputs.add(
                                    RecTokenRawDto(
                                        quadIndex = qIdx.toLong(),
                                        tokenIds = tokenIds,
                                        maxProbs = maxProbs,
                                        timeSteps = timeSteps.toLong()
                                    )
                                )
                            }
                        }
                    } catch (_: Throwable) {
                        // Skip malformed or OOM-prone individual quad without aborting the page.
                    } finally {
                        if (recBmp != null && !recBmp.isRecycled) recBmp.recycle()
                        if (lineBmp != null && !lineBmp.isRecycled) lineBmp.recycle()
                    }
                }
            }
        } finally {
            try {
                clsSess?.close()
            } catch (_: Throwable) {}
        }
        return outputs
    }

    private fun isUpsideDown(
        ortEnv: OrtEnvironment,
        clsSess: OrtSession,
        inputName: String,
        bmp: Bitmap
    ): Boolean {
        val targetH = 48
        val targetW = 192
        val resizedW = ((bmp.width.toFloat() / bmp.height.toFloat()) * targetH)
            .roundToInt()
            .coerceIn(1, targetW)
        val scaled = Bitmap.createScaledBitmap(bmp, resizedW, targetH, true)
        val pixels = IntArray(resizedW * targetH)
        scaled.getPixels(pixels, 0, resizedW, 0, 0, resizedW, targetH)
        if (scaled !== bmp) scaled.recycle()

        val plane = targetW * targetH
        val input = FloatArray(3 * plane)
        val scale = 1.0f / 127.5f
        for (y in 0 until targetH) {
            val sRow = y * resizedW
            val dRow = y * targetW
            for (x in 0 until resizedW) {
                val c = pixels[sRow + x]
                val idx = dRow + x
                input[idx] = (c and 0xFF) * scale - 1.0f
                input[plane + idx] = ((c ushr 8) and 0xFF) * scale - 1.0f
                input[2 * plane + idx] = ((c ushr 16) and 0xFF) * scale - 1.0f
            }
        }
        val shape = longArrayOf(1, 3, targetH.toLong(), targetW.toLong())
        OnnxTensor.createTensor(ortEnv, FloatBuffer.wrap(input), shape).use { tensor ->
            clsSess.run(mapOf(inputName to tensor)).use { results ->
                val outBuf = (results[0] as OnnxTensor).floatBuffer
                val p0 = outBuf.get(0)
                val p1 = outBuf.get(1)
                return p1 > p0 && p1 >= 0.9f
            }
        }
    }

    fun runYunetFaceSync(frameHandle: Long): YunetRawOutputDto {
        val bmp = framePool[frameHandle]
            ?: throw IllegalArgumentException("Invalid frameHandle")
        val srcW = bmp.width
        val srcH = bmp.height
        // face_detection_yunet_2023mar.onnx has static input shape [1, 3, 640, 640].
        val fixedSize = 640
        val ratio = fixedSize.toDouble() / max(srcW, srcH).toDouble()
        val inW = max(1, min(fixedSize, (srcW * ratio).roundToInt()))
        val inH = max(1, min(fixedSize, (srcH * ratio).roundToInt()))

        val scaled = Bitmap.createScaledBitmap(bmp, inW, inH, true)
        val pixels = IntArray(inW * inH)
        scaled.getPixels(pixels, 0, inW, 0, 0, inW, inH)
        if (scaled !== bmp) scaled.recycle()

        val plane = fixedSize * fixedSize
        val input = FloatArray(3 * plane)
        for (y in 0 until inH) {
            val sRow = y * inW
            val dRow = y * fixedSize
            for (x in 0 until inW) {
                val c = pixels[sRow + x]
                val idx = dRow + x
                input[idx] = (c and 0xFF).toFloat()
                input[plane + idx] = ((c ushr 8) and 0xFF).toFloat()
                input[2 * plane + idx] = ((c ushr 16) and 0xFF).toFloat()
            }
        }

        val ortEnv = ensureOrtEnv()
        val shape = longArrayOf(1, 3, fixedSize.toLong(), fixedSize.toLong())

        openStageSession("face_detection_yunet_2023mar.onnx").use { session ->
            val inputName = session.inputNames.first()
            OnnxTensor.createTensor(ortEnv, FloatBuffer.wrap(input), shape).use { tensor ->
                session.run(mapOf(inputName to tensor)).use { results ->
                    val tensorsBytes = ArrayList<ByteArray>(results.size())
                    for (i in 0 until results.size()) {
                        val t = results[i] as OnnxTensor
                        val fb = t.floatBuffer
                        val bb = ByteBuffer.allocate(fb.remaining() * 4).order(ByteOrder.LITTLE_ENDIAN)
                        while (fb.hasRemaining()) {
                            bb.putFloat(fb.get())
                        }
                        tensorsBytes.add(bb.array())
                    }
                    return YunetRawOutputDto(
                        inputWidth = inW.toLong(),
                        inputHeight = inH.toLong(),
                        srcWidth = srcW.toLong(),
                        srcHeight = srcH.toLong(),
                        tensorsBytes = tensorsBytes
                    )
                }
            }
        }
    }

    fun scanBarcodesSync(frameHandle: Long): List<NormalizedBoxDto> {
        val bmp = framePool[frameHandle]
            ?: throw IllegalArgumentException("Invalid frameHandle")
        val w = bmp.width.toDouble()
        val h = bmp.height.toDouble()
        val results = barcodeReader.read(bmp)
        return results.mapNotNull { r ->
            val p = r.position
            val xs = listOf(p.topLeft.x, p.topRight.x, p.bottomRight.x, p.bottomLeft.x)
            val ys = listOf(p.topLeft.y, p.topRight.y, p.bottomRight.y, p.bottomLeft.y)
            val x0 = (xs.minOrNull() ?: return@mapNotNull null).toDouble() / w
            val y0 = (ys.minOrNull() ?: return@mapNotNull null).toDouble() / h
            val x1 = (xs.maxOrNull() ?: return@mapNotNull null).toDouble() / w
            val y1 = (ys.maxOrNull() ?: return@mapNotNull null).toDouble() / h
            NormalizedBoxDto(
                x0 = x0.coerceIn(0.0, 1.0),
                y0 = y0.coerceIn(0.0, 1.0),
                x1 = x1.coerceIn(0.0, 1.0),
                y1 = y1.coerceIn(0.0, 1.0)
            )
        }
    }

    fun extractFrameProxyRgbSync(frameHandle: Long, maxWidth: Int): ProxyRgbDto? {
        val bmp = framePool[frameHandle] ?: return null
        val srcW = bmp.width
        val srcH = bmp.height
        if (srcW <= 0 || srcH <= 0) return null

        val targetW = min(max(32, maxWidth), srcW)
        val scale = targetW.toDouble() / srcW.toDouble()
        val targetH = max(32, min(2400, (srcH * scale).roundToInt()))
        val scaled = if (targetW == srcW && targetH == srcH) {
            bmp
        } else {
            Bitmap.createScaledBitmap(bmp, targetW, targetH, true)
        }
        val pixels = IntArray(targetW * targetH)
        scaled.getPixels(pixels, 0, targetW, 0, 0, targetW, targetH)
        if (scaled !== bmp) scaled.recycle()

        val rgb = ByteArray(targetW * targetH * 3)
        var j = 0
        for (c in pixels) {
            rgb[j++] = ((c ushr 16) and 0xFF).toByte()
            rgb[j++] = ((c ushr 8) and 0xFF).toByte()
            rgb[j++] = (c and 0xFF).toByte()
        }
        return ProxyRgbDto(
            width = targetW.toLong(),
            height = targetH.toLong(),
            rgbBytes = rgb
        )
    }

    fun releaseFrameSync(frameHandle: Long) {
        framePool.remove(frameHandle)?.recycle()
    }

    fun close() {
        framePool.values.forEach { if (!it.isRecycled) it.recycle() }
        framePool.clear()
    }
}
