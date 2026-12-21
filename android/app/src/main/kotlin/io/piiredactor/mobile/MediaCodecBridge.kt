package io.piiredactor.mobile

import android.content.Context
import android.content.res.AssetFileDescriptor
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.drawable.AnimatedImageDrawable
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.system.Os
import android.system.OsConstants
import androidx.exifinterface.media.ExifInterface
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileDescriptor
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

private const val MAX_FILE_BYTES = 50L * 1024L * 1024L
private const val MAX_MEM_PIPE_IMAGE_BYTES = 25 * 1024 * 1024
private const val PDF_MAX_PAGE_PIXELS = 12_000_000.0
private const val PDF_MAX_PAGE_SIDE = 4096.0

class MediaCodecBridge(private val context: Context) {
    private data class SourceEntry(
        val mimeType: String,
        val isPdf: Boolean,
        val pfd: ParcelFileDescriptor?,
        val memBytes: ByteArray?,
        val fileBytes: Long,
        val exifOrientation: Int,
        val hasCameraExif: Boolean,
        val width: Int,
        val height: Int,
        val pageCount: Int,
        val isAnimated: Boolean,
    )

    private val nextHandle = AtomicLong(1L)
    private val sources = ConcurrentHashMap<Long, SourceEntry>()

    /** Registers in-memory JPEG bytes (e.g. CameraX capture) with zero disk persistence. */
    fun registerMemoryImageBytes(jpegBytes: ByteArray): Long {
        if (jpegBytes.isEmpty()) {
            throw FlutterError("ERR_MEDIA_CORRUPT", "Empty image buffer", null)
        }
        if (jpegBytes.size > MAX_MEM_PIPE_IMAGE_BYTES) {
            throw FlutterError("ERR_FILE_TOO_LARGE", "Exceeds 25 MB memory limit", null)
        }
        val entry = buildSourceEntry("image/jpeg", false, null, jpegBytes, jpegBytes.size.toLong())
        val handle = nextHandle.getAndIncrement()
        sources[handle] = entry
        return handle
    }

    fun registerUri(uri: Uri): Long {
        val resolver = context.contentResolver
        val rawMime = (resolver.getType(uri) ?: "application/octet-stream").lowercase()
        val isPdf = rawMime == "application/pdf"

        val pfd = try {
            resolver.openFileDescriptor(uri, "r")
        } catch (_: Throwable) {
            null
        }

        if (pfd != null && isSeekable(pfd.fileDescriptor)) {
            val size = pfd.statSize.takeIf { it >= 0 } ?: probeSizeViaLseek(pfd.fileDescriptor)
            val entry = buildSourceEntry(rawMime, isPdf, pfd, null, size)
            val handle = nextHandle.getAndIncrement()
            sources[handle] = entry
            return handle
        }

        pfd?.close()

        // Non-seekable pipe fallback: zero-disk Os.memfd_create for PDF, bounded RAM buffer for image.
        val input = resolver.openInputStream(uri)
            ?: throw FlutterError("ERR_MEDIA_CORRUPT", "Stream unavailable", null)

        if (isPdf) {
            val memFd = Os.memfd_create("pii_pdf", 0)
            var total = 0L
            try {
                FileOutputStream(memFd).use { out ->
                    input.use { inp ->
                        val buf = ByteArray(64 * 1024)
                        while (true) {
                            val n = inp.read(buf)
                            if (n <= 0) break
                            total += n
                            if (total > MAX_FILE_BYTES) {
                                throw FlutterError("ERR_FILE_TOO_LARGE", "Exceeds 50 MB", null)
                            }
                            out.write(buf, 0, n)
                        }
                    }
                }
                Os.lseek(memFd, 0L, OsConstants.SEEK_SET)
                val dupPfd = ParcelFileDescriptor.dup(memFd)
                Os.close(memFd)
                val entry = buildSourceEntry(rawMime, true, dupPfd, null, total)
                val handle = nextHandle.getAndIncrement()
                sources[handle] = entry
                return handle
            } catch (t: Throwable) {
                try {
                    Os.close(memFd)
                } catch (_: Throwable) {}
                throw t
            }
        } else {
            val baos = ByteArrayOutputStream()
            input.use { inp ->
                val buf = ByteArray(64 * 1024)
                while (true) {
                    val n = inp.read(buf)
                    if (n <= 0) break
                    if (baos.size() + n > MAX_MEM_PIPE_IMAGE_BYTES) {
                        throw FlutterError("ERR_FILE_TOO_LARGE", "Image pipe exceeds 25 MB", null)
                    }
                    baos.write(buf, 0, n)
                }
            }
            val bytes = baos.toByteArray()
            val entry = buildSourceEntry(rawMime, false, null, bytes, bytes.size.toLong())
            val handle = nextHandle.getAndIncrement()
            sources[handle] = entry
            return handle
        }
    }

    private fun isSeekable(fd: FileDescriptor): Boolean {
        return try {
            Os.lseek(fd, 0L, OsConstants.SEEK_CUR)
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun probeSizeViaLseek(fd: FileDescriptor): Long {
        return try {
            val end = Os.lseek(fd, 0L, OsConstants.SEEK_END)
            Os.lseek(fd, 0L, OsConstants.SEEK_SET)
            end
        } catch (_: Throwable) {
            0L
        }
    }

    private fun buildSourceEntry(
        mime: String,
        isPdf: Boolean,
        pfd: ParcelFileDescriptor?,
        memBytes: ByteArray?,
        size: Long,
    ): SourceEntry {
        if (size > MAX_FILE_BYTES) {
            pfd?.close()
            throw FlutterError("ERR_FILE_TOO_LARGE", "Exceeds 50 MB", null)
        }
        if (isPdf) {
            val fd = pfd ?: throw FlutterError("ERR_MEDIA_CORRUPT", "Missing PDF fd", null)
            val dup = ParcelFileDescriptor.dup(fd.fileDescriptor)
            try {
                Os.lseek(dup.fileDescriptor, 0L, OsConstants.SEEK_SET)
                PdfRenderer(dup).use { renderer ->
                    val count = renderer.pageCount
                    var w = 595
                    var h = 842
                    if (count > 0) {
                        renderer.openPage(0).use { page ->
                            w = page.width
                            h = page.height
                        }
                    }
                    return SourceEntry(
                        mimeType = mime,
                        isPdf = true,
                        pfd = fd,
                        memBytes = null,
                        fileBytes = size,
                        exifOrientation = ExifInterface.ORIENTATION_NORMAL,
                        hasCameraExif = false,
                        width = w,
                        height = h,
                        pageCount = count,
                        isAnimated = false,
                    )
                }
            } catch (_: SecurityException) {
                fd.close()
                throw FlutterError("ERR_PDF_ENCRYPTED", "Encrypted PDF", null)
            } catch (e: FlutterError) {
                fd.close()
                throw e
            } catch (_: Throwable) {
                fd.close()
                throw FlutterError("ERR_MEDIA_CORRUPT", "Corrupt PDF", null)
            } finally {
                try {
                    dup.close()
                } catch (_: Throwable) {}
            }
        } else {
            var orientation = ExifInterface.ORIENTATION_NORMAL
            var hasCameraExif = false
            try {
                val exif = if (memBytes != null) {
                    ExifInterface(ByteArrayInputStream(memBytes))
                } else {
                    val dup = ParcelFileDescriptor.dup(pfd!!.fileDescriptor)
                    try {
                        Os.lseek(dup.fileDescriptor, 0L, OsConstants.SEEK_SET)
                        ExifInterface(dup.fileDescriptor)
                    } finally {
                        dup.close()
                    }
                }
                orientation = exif.getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL
                )
                // Only treat genuine optical camera metadata (focal length / exposure / aperture)
                // as a camera photo; OEM system screenshots often embed MAKE/MODEL without optics.
                hasCameraExif = !exif.getAttribute(ExifInterface.TAG_FOCAL_LENGTH).isNullOrBlank() ||
                    !exif.getAttribute(ExifInterface.TAG_EXPOSURE_TIME).isNullOrBlank() ||
                    !exif.getAttribute(ExifInterface.TAG_F_NUMBER).isNullOrBlank() ||
                    !exif.getAttribute(ExifInterface.TAG_APERTURE_VALUE).isNullOrBlank()
            } catch (_: Throwable) {
                // Non-EXIF image (e.g. PNG/BMP)
            }

            var outW = 0
            var outH = 0
            var isAnimated = false
            try {
                val source = createImageSource(pfd, memBytes)
                val drawable = ImageDecoder.decodeDrawable(source) { decoder, info, _ ->
                    outW = info.size.width
                    outH = info.size.height
                    isAnimated = info.isAnimated
                    decoder.setTargetSize(1, 1)
                }
                if (drawable is AnimatedImageDrawable) {
                    isAnimated = true
                }
            } catch (_: Throwable) {
                pfd?.close()
                throw FlutterError("ERR_MEDIA_CORRUPT", "Cannot decode image header", null)
            }

            return SourceEntry(
                mimeType = mime,
                isPdf = false,
                pfd = pfd,
                memBytes = memBytes,
                fileBytes = size,
                exifOrientation = orientation,
                hasCameraExif = hasCameraExif,
                width = outW,
                height = outH,
                pageCount = 1,
                isAnimated = isAnimated,
            )
        }
    }

    private fun createImageSource(pfd: ParcelFileDescriptor?, memBytes: ByteArray?): ImageDecoder.Source {
        if (memBytes != null) {
            return ImageDecoder.createSource(ByteBuffer.wrap(memBytes))
        }
        val baseFd = pfd!!.fileDescriptor
        return ImageDecoder.createSource {
            val dup = ParcelFileDescriptor.dup(baseFd)
            Os.lseek(dup.fileDescriptor, 0L, OsConstants.SEEK_SET)
            AssetFileDescriptor(dup, 0L, AssetFileDescriptor.UNKNOWN_LENGTH)
        }
    }

    fun probeMediaHeader(sourceHandle: Long): MediaHeaderDto {
        val e = sources[sourceHandle]
            ?: throw FlutterError("ERR_MEDIA_CORRUPT", "Unknown source handle", null)
        return MediaHeaderDto(
            sourceHandle = sourceHandle,
            mimeType = e.mimeType,
            fileBytes = e.fileBytes,
            width = e.width.toLong(),
            height = e.height.toLong(),
            pageCount = e.pageCount.toLong(),
            isPdf = e.isPdf,
            isAnimated = e.isAnimated,
            hasCameraExif = e.hasCameraExif,
            errorCode = null,
        )
    }

    fun decodeBitmap(sourceHandle: Long, spec: FrameDecodeSpecDto): Bitmap {
        val e = sources[sourceHandle]
            ?: throw FlutterError("ERR_MEDIA_CORRUPT", "Unknown source handle", null)
        if (e.isPdf) {
            return renderPdfPageBitmap(e, spec.pageIndex.toInt(), spec.maxLongEdge.toInt())
        }

        val cropTop = spec.cropTop.toInt()
        val cropHeight = spec.cropHeight.toInt()
        val maxLong = spec.maxLongEdge.toInt()

        // Unified ImageDecoder path (handles EXIF rotation, HEIC/WebP/progressive JPEG/PNG,
        // and safe region cropping in rotated coordinate space without closed-FD hazards).
        val source = createImageSource(e.pfd, e.memBytes)
        val bmp = ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            decoder.isMutableRequired = true
            val w = info.size.width
            val h = info.size.height
            if (cropTop >= 0 && cropHeight > 0) {
                val safeTop = cropTop.coerceIn(0, max(0, h - 1))
                val bottom = min(h, safeTop + cropHeight)
                if (bottom > safeTop) {
                    decoder.crop = Rect(0, safeTop, w, bottom)
                }
            } else if (maxLong > 0 && max(w, h) > maxLong) {
                val ratio = maxLong.toDouble() / max(w, h).toDouble()
                decoder.setTargetSize(
                    max(1, (w * ratio).roundToInt()),
                    max(1, (h * ratio).roundToInt())
                )
            }
        }
        val normalized = if (bmp.config != Bitmap.Config.ARGB_8888) {
            bmp.copy(Bitmap.Config.ARGB_8888, true).also { bmp.recycle() }
        } else {
            bmp
        }
        return if (cropTop >= 0 && cropHeight > 0 && maxLong > 0) {
            downscaleIfNeeded(normalized, maxLong)
        } else {
            normalized
        }
    }

    private fun renderPdfPageBitmap(e: SourceEntry, pageIndex: Int, maxLongEdge: Int): Bitmap {
        val dup = ParcelFileDescriptor.dup(e.pfd!!.fileDescriptor)
        try {
            Os.lseek(dup.fileDescriptor, 0L, OsConstants.SEEK_SET)
            PdfRenderer(dup).use { renderer ->
                renderer.openPage(pageIndex).use { page ->
                    val wPt = page.width.toDouble()
                    val hPt = page.height.toDouble()
                    val effectiveMaxSide = if (maxLongEdge > 0) {
                        min(PDF_MAX_PAGE_SIDE, maxLongEdge.toDouble())
                    } else {
                        PDF_MAX_PAGE_SIDE
                    }
                    val scaleByDpi = 200.0 / 72.0
                    val scaleBySide = effectiveMaxSide / max(1.0, max(wPt, hPt))
                    val scaleByPixels = sqrt(PDF_MAX_PAGE_PIXELS / max(1.0, wPt * hPt))
                    val scale = min(scaleByDpi, min(scaleBySide, scaleByPixels))
                    val outW = max(1, (wPt * scale).roundToInt())
                    val outH = max(1, (hPt * scale).roundToInt())
                    val bmp = Bitmap.createBitmap(outW, outH, Bitmap.Config.ARGB_8888)
                    // Mandatory white background fill so transparent PDFs never render black.
                    bmp.eraseColor(Color.WHITE)
                    page.render(bmp, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    return bmp
                }
            }
        } finally {
            dup.close()
        }
    }

    fun decodePreviewJpeg(sourceHandle: Long, spec: FrameDecodeSpecDto): ByteArray {
        val bmp = decodeBitmap(sourceHandle, spec)
        try {
            val baos = ByteArrayOutputStream()
            bmp.compress(Bitmap.CompressFormat.JPEG, 85, baos)
            return baos.toByteArray()
        } finally {
            bmp.recycle()
        }
    }

    fun commitImageBurnIn(
        sourceHandle: Long,
        masks: List<NormalizedBoxDto>,
        outPath: String,
        maxLongEdge: Int,
        jpegQuality: Int,
        asPng: Boolean,
    ) {
        val bmp = decodeBitmap(
            sourceHandle,
            FrameDecodeSpecDto(pageIndex = 0, maxLongEdge = maxLongEdge.toLong(), cropTop = -1, cropHeight = -1)
        )
        val mutable = if (bmp.isMutable) bmp else bmp.copy(Bitmap.Config.ARGB_8888, true).also { bmp.recycle() }
        try {
            burnMasks(mutable, masks)
            val target = File(outPath)
            target.parentFile?.mkdirs()
            val tmp = File("$outPath.tmp")
            FileOutputStream(tmp).use { fos ->
                if (asPng) {
                    mutable.compress(Bitmap.CompressFormat.PNG, 100, fos)
                } else {
                    mutable.compress(Bitmap.CompressFormat.JPEG, jpegQuality, fos)
                }
            }
            if (target.exists()) target.delete()
            if (!tmp.renameTo(target)) {
                tmp.delete()
                throw FlutterError("ERR_EXPORT_WRITE_FAILED", "Atomic rename failed", null)
            }
        } finally {
            mutable.recycle()
        }
    }

    fun renderBurnedTileRgb(
        sourceHandle: Long,
        cropTop: Int,
        cropHeight: Int,
        masks: List<NormalizedBoxDto>,
    ): ByteArray {
        val e = sources[sourceHandle]
            ?: throw FlutterError("ERR_MEDIA_CORRUPT", "Unknown source handle", null)
        val bmp = decodeBitmap(
            sourceHandle,
            FrameDecodeSpecDto(
                pageIndex = 0,
                maxLongEdge = 0,
                cropTop = cropTop.toLong(),
                cropHeight = cropHeight.toLong()
            )
        )
        val mutable = if (bmp.isMutable) bmp else bmp.copy(Bitmap.Config.ARGB_8888, true).also { bmp.recycle() }
        try {
            val canvas = Canvas(mutable)
            val paint = Paint().apply {
                color = Color.BLACK
                style = Paint.Style.FILL
            }
            val fullW = e.width.toFloat()
            val fullH = e.height.toFloat()
            for (m in masks) {
                val left = (m.x0.toFloat() * fullW)
                val right = (m.x1.toFloat() * fullW)
                val top = (m.y0.toFloat() * fullH) - cropTop
                val bottom = (m.y1.toFloat() * fullH) - cropTop
                if (bottom > 0f && top < mutable.height.toFloat()) {
                    canvas.drawRect(left, top, right, bottom, paint)
                }
            }
            val w = mutable.width
            val h = mutable.height
            val pixels = IntArray(w * h)
            mutable.getPixels(pixels, 0, w, 0, 0, w, h)
            val rgb = ByteArray(w * h * 3)
            var outIdx = 0
            for (c in pixels) {
                rgb[outIdx++] = ((c ushr 16) and 0xFF).toByte()
                rgb[outIdx++] = ((c ushr 8) and 0xFF).toByte()
                rgb[outIdx++] = (c and 0xFF).toByte()
            }
            return rgb
        } finally {
            mutable.recycle()
        }
    }

    fun renderPdfPageJpegWithMasks(
        sourceHandle: Long,
        pageIndex: Int,
        masks: List<NormalizedBoxDto>,
        maxDpi: Int,
        jpegQuality: Int,
    ): PageJpegResultDto {
        val e = sources[sourceHandle]
            ?: throw FlutterError("ERR_MEDIA_CORRUPT", "Unknown source handle", null)
        val dup = ParcelFileDescriptor.dup(e.pfd!!.fileDescriptor)
        try {
            Os.lseek(dup.fileDescriptor, 0L, OsConstants.SEEK_SET)
            PdfRenderer(dup).use { renderer ->
                renderer.openPage(pageIndex).use { page ->
                    val wPt = page.width.toDouble()
                    val hPt = page.height.toDouble()
                    val scaleByDpi = maxDpi.toDouble() / 72.0
                    val scaleBySide = PDF_MAX_PAGE_SIDE / max(1.0, max(wPt, hPt))
                    val scaleByPixels = sqrt(PDF_MAX_PAGE_PIXELS / max(1.0, wPt * hPt))
                    val scale = min(scaleByDpi, min(scaleBySide, scaleByPixels))
                    val outW = max(1, (wPt * scale).roundToInt())
                    val outH = max(1, (hPt * scale).roundToInt())
                    val bmp = Bitmap.createBitmap(outW, outH, Bitmap.Config.ARGB_8888)
                    try {
                        bmp.eraseColor(Color.WHITE)
                        page.render(bmp, null, null, PdfRenderer.Page.RENDER_MODE_FOR_PRINT)
                        burnMasks(bmp, masks)
                        val baos = ByteArrayOutputStream()
                        bmp.compress(Bitmap.CompressFormat.JPEG, jpegQuality, baos)
                        return PageJpegResultDto(
                            jpegBytes = baos.toByteArray(),
                            pageWidthPt = wPt,
                            pageHeightPt = hPt,
                        )
                    } finally {
                        bmp.recycle()
                    }
                }
            }
        } finally {
            dup.close()
        }
    }

    private fun burnMasks(bmp: Bitmap, masks: List<NormalizedBoxDto>) {
        if (masks.isEmpty()) return
        val canvas = Canvas(bmp)
        val paint = Paint().apply {
            color = Color.BLACK
            style = Paint.Style.FILL
            isAntiAlias = false
        }
        val w = bmp.width.toFloat()
        val h = bmp.height.toFloat()
        for (m in masks) {
            val poly = m.polygonPoints
            if (poly != null && poly.size >= 8) {
                val path = Path().apply {
                    moveTo(poly[0].toFloat() * w, poly[1].toFloat() * h)
                    lineTo(poly[2].toFloat() * w, poly[3].toFloat() * h)
                    lineTo(poly[4].toFloat() * w, poly[5].toFloat() * h)
                    lineTo(poly[6].toFloat() * w, poly[7].toFloat() * h)
                    close()
                }
                canvas.drawPath(path, paint)
            } else {
                canvas.drawRect(
                    m.x0.toFloat() * w,
                    m.y0.toFloat() * h,
                    m.x1.toFloat() * w,
                    m.y1.toFloat() * h,
                    paint
                )
            }
        }
    }

    private fun downscaleIfNeeded(bmp: Bitmap, maxLongEdge: Int): Bitmap {
        if (maxLongEdge <= 0) return bmp
        val longEdge = max(bmp.width, bmp.height)
        if (longEdge <= maxLongEdge) return bmp
        val ratio = maxLongEdge.toDouble() / longEdge.toDouble()
        val scaled = Bitmap.createScaledBitmap(
            bmp,
            max(1, (bmp.width * ratio).roundToInt()),
            max(1, (bmp.height * ratio).roundToInt()),
            true
        )
        if (scaled !== bmp) bmp.recycle()
        return scaled
    }

    fun disposeSourceHandle(sourceHandle: Long) {
        sources.remove(sourceHandle)?.pfd?.close()
    }

    fun closeAll() {
        sources.values.forEach { it.pfd?.close() }
        sources.clear()
    }
}
