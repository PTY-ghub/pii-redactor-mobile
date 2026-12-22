package io.piiredactor.mobile

import android.Manifest
import android.app.Activity
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.provider.MediaStore
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.fragment.app.FragmentActivity
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

private const val REQUEST_CODE_PICK_MEDIA = 41021
private const val REQUEST_CODE_PAPER_CAMERA = 41022
private const val REQUEST_CODE_CAMERA_PERM = 41023
private const val REQUEST_CODE_PICK_VAULT_BACKUP = 41024
private const val VAULT_BACKUP_MAX_BYTES = 2 * 1024 * 1024
private const val CACHE_GRACE_MS = 5L * 60L * 1000L
private const val CACHE_MAX_SESSIONS = 5
private const val CACHE_MAX_BYTES = 100L * 1024L * 1024L

class NativeBridgePlugin(
    private val activity: FragmentActivity,
    private val intakeFlutterApi: NativeIntakeFlutterApi,
) : CoreHostApi, OnnxInferenceHostApi {
    private val appContext: Context = activity.applicationContext
    private val worker: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    private val mediaBridge = MediaCodecBridge(appContext)
    private val ortManager = OrtInferenceManager(appContext)
    private val vaultBridge = VaultKeystoreBridge(appContext)

    private val intakeLock = Any()
    private val pendingShareHandles = ArrayList<Long>()
    private var isFlutterIntakeReady: Boolean = false

    @Volatile
    private var pendingPickCallback: ((Result<List<Long>>) -> Unit)? = null
    @Volatile
    private var pendingCameraCallback: ((Result<Long?>) -> Unit)? = null
    @Volatile
    private var pendingVaultBackupPickCallback: ((Result<String?>) -> Unit)? = null

    private fun fileProviderAuthority(): String = "${appContext.packageName}.fileprovider"

    private fun <T> runBg(callback: (Result<T>) -> Unit, block: () -> T) {
        worker.execute {
            val result = try {
                Result.success(block())
            } catch (e: FlutterError) {
                Result.failure(e)
            } catch (t: Throwable) {
                Result.failure(FlutterError("ERR_UNKNOWN_NATIVE", t.javaClass.simpleName, null))
            }
            mainHandler.post { callback(result) }
        }
    }

    private fun enqueueOrDeliverHandles(handles: List<Long>) {
        if (handles.isEmpty()) return
        val shouldDeliverNow: Boolean
        synchronized(intakeLock) {
            shouldDeliverNow = isFlutterIntakeReady
            if (!shouldDeliverNow) {
                pendingShareHandles.addAll(handles)
            }
        }
        if (shouldDeliverNow) {
            mainHandler.post {
                intakeFlutterApi.onIncomingIntakeHandles(handles) {}
            }
        }
    }

    fun handleIncomingShareIntent(intent: Intent?) {
        if (intent == null) return
        val action = intent.action ?: return
        val uris = ArrayList<Uri>()
        if (action == Intent.ACTION_SEND) {
            val uri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(Intent.EXTRA_STREAM)
            }
            if (uri != null) uris.add(uri)
        } else if (action == Intent.ACTION_SEND_MULTIPLE) {
            val list = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
            }
            if (list != null) uris.addAll(list)
        }
        if (uris.isEmpty()) return

        worker.execute {
            val handles = ArrayList<Long>()
            for (u in uris) {
                try {
                    handles.add(mediaBridge.registerUri(u))
                } catch (_: Throwable) {
                    // Invalid URI skipped cleanly without logging raw URI.
                }
            }
            if (handles.isNotEmpty()) {
                enqueueOrDeliverHandles(handles)
            }
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode == REQUEST_CODE_PICK_VAULT_BACKUP) {
            val cb = pendingVaultBackupPickCallback
            pendingVaultBackupPickCallback = null
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                cb?.invoke(Result.success(null))
                return true
            }
            val uri = data.data!!
            if (cb != null) {
                runBg(cb) {
                    readVaultBackupEnvelopeFromUri(uri)
                }
            }
            return true
        }
        if (requestCode == REQUEST_CODE_PAPER_CAMERA) {
            val cb = pendingCameraCallback
            pendingCameraCallback = null
            if (resultCode != Activity.RESULT_OK) {
                cb?.invoke(Result.success(null))
                return true
            }
            val jpegBytes = PaperCameraActivity.consumeCapturedJpeg()
            if (jpegBytes == null || jpegBytes.isEmpty()) {
                cb?.invoke(Result.success(null))
                return true
            }
            if (cb != null) {
                runBg(cb) {
                    mediaBridge.registerMemoryImageBytes(jpegBytes)
                }
            } else {
                // MainActivity was recreated after low-memory kill while camera was open:
                // deliver captured frame via intake queue so selection is never lost.
                worker.execute {
                    try {
                        val h = mediaBridge.registerMemoryImageBytes(jpegBytes)
                        enqueueOrDeliverHandles(listOf(h))
                    } catch (_: Throwable) {}
                }
            }
            return true
        }
        if (requestCode != REQUEST_CODE_PICK_MEDIA) return false
        val cb = pendingPickCallback
        pendingPickCallback = null

        if (resultCode != Activity.RESULT_OK || data == null) {
            cb?.invoke(Result.success(emptyList()))
            return true
        }

        val uris = ArrayList<Uri>()
        val clip = data.clipData
        if (clip != null) {
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i).uri?.let { uris.add(it) }
            }
        } else {
            data.data?.let { uris.add(it) }
        }

        if (cb != null) {
            runBg(cb) {
                val handles = ArrayList<Long>(uris.size)
                for (u in uris) {
                    try {
                        handles.add(mediaBridge.registerUri(u))
                    } catch (_: Throwable) {
                        // Skip unreadable/corrupt individual URI without crashing the batch.
                    }
                }
                if (handles.isEmpty() && uris.isNotEmpty()) {
                    throw FlutterError("ERR_MEDIA_CORRUPT", "Unable to open selected file", null)
                }
                handles
            }
        } else if (uris.isNotEmpty()) {
            // MainActivity was recreated after low-memory kill while SAF picker was open:
            // deliver selected files via intake queue so the user never bounces back to empty Home.
            worker.execute {
                val handles = ArrayList<Long>(uris.size)
                for (u in uris) {
                    try {
                        handles.add(mediaBridge.registerUri(u))
                    } catch (_: Throwable) {}
                }
                if (handles.isNotEmpty()) {
                    enqueueOrDeliverHandles(handles)
                }
            }
        }
        return true
    }

    private fun readVaultBackupEnvelopeFromUri(uri: Uri): String {
        val stream = appContext.contentResolver.openInputStream(uri)
            ?: throw FlutterError("ERR_VAULT_BACKUP_AUTH_FAILED", "Cannot open backup stream", null)
        stream.use { inp ->
            val out = ByteArrayOutputStream()
            val buf = ByteArray(16 * 1024)
            var total = 0
            while (true) {
                val read = inp.read(buf)
                if (read <= 0) break
                total += read
                if (total > VAULT_BACKUP_MAX_BYTES) {
                    throw FlutterError("ERR_FILE_TOO_LARGE", "Vault backup exceeds 2 MB limit", null)
                }
                out.write(buf, 0, read)
            }
            return out.toByteArray().toString(Charsets.UTF_8)
        }
    }

    override fun getRuntimePaths(callback: (Result<RuntimePathsDto>) -> Unit) {
        runBg(callback) {
            val modelsDir = ortManager.ensureModelsExtracted()
            RuntimePathsDto(
                modelsDir = modelsDir.absolutePath,
                dataDir = appContext.noBackupFilesDir.absolutePath,
                cacheDir = appContext.cacheDir.absolutePath
            )
        }
    }

    override fun pickMediaSources(
        allowMultiple: Boolean,
        kind: MediaPickKind,
        callback: (Result<List<Long>>) -> Unit
    ) {
        mainHandler.post {
            // Settle any dangling previous callback cleanly so Pigeon never leaks or double-replies.
            pendingPickCallback?.invoke(Result.success(emptyList()))
            pendingPickCallback = callback
            val mimeTypes = when (kind) {
                MediaPickKind.PHOTOS -> arrayOf("image/*")
                MediaPickKind.DOCUMENTS -> arrayOf("application/pdf", "image/*")
                MediaPickKind.ANY -> arrayOf("image/*", "application/pdf")
            }
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
                putExtra(Intent.EXTRA_MIME_TYPES, mimeTypes)
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, allowMultiple)
            }
            try {
                @Suppress("DEPRECATION")
                activity.startActivityForResult(intent, REQUEST_CODE_PICK_MEDIA)
            } catch (_: Throwable) {
                pendingPickCallback = null
                callback(Result.success(emptyList()))
            }
        }
    }

    override fun consumePendingIntakeHandles(callback: (Result<List<Long>>) -> Unit) {
        val drained: List<Long>
        synchronized(intakeLock) {
            isFlutterIntakeReady = true
            drained = ArrayList(pendingShareHandles)
            pendingShareHandles.clear()
        }
        callback(Result.success(drained))
    }

    override fun importImageFromClipboard(callback: (Result<Long?>) -> Unit) {
        mainHandler.post {
            val cm = appContext.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            val clip = try {
                cm.primaryClip
            } catch (_: Throwable) {
                null
            }
            if (clip == null || clip.itemCount == 0) {
                callback(Result.success(null))
                return@post
            }

            var targetUri: Uri? = null
            for (i in 0 until clip.itemCount) {
                val uri = clip.getItemAt(i)?.uri ?: continue
                val mime = try {
                    appContext.contentResolver.getType(uri)
                } catch (_: Throwable) {
                    null
                }
                val descIsImage = clip.description?.hasMimeType("image/*") == true
                if ((mime != null && mime.startsWith("image/")) || descIsImage) {
                    targetUri = uri
                    break
                }
            }

            if (targetUri == null) {
                callback(Result.success(null))
                return@post
            }

            val resolvedUri = targetUri
            runBg(callback) {
                mediaBridge.registerUri(resolvedUri)
            }
        }
    }

    override fun capturePaperDocumentInMemory(callback: (Result<Long?>) -> Unit) {
        mainHandler.post {
            pendingCameraCallback?.invoke(Result.success(null))
            pendingCameraCallback = callback
            val granted = ContextCompat.checkSelfPermission(
                appContext,
                Manifest.permission.CAMERA
            ) == PackageManager.PERMISSION_GRANTED
            if (granted) {
                launchPaperCameraActivity()
            } else {
                ActivityCompat.requestPermissions(
                    activity,
                    arrayOf(Manifest.permission.CAMERA),
                    REQUEST_CODE_CAMERA_PERM
                )
            }
        }
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        @Suppress("UNUSED_PARAMETER") permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST_CODE_CAMERA_PERM) return false
        val cb = pendingCameraCallback ?: return true
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        if (granted) {
            launchPaperCameraActivity()
        } else {
            pendingCameraCallback = null
            cb(Result.success(null))
        }
        return true
    }

    private fun launchPaperCameraActivity() {
        val intent = Intent(activity, PaperCameraActivity::class.java)
        @Suppress("DEPRECATION")
        activity.startActivityForResult(intent, REQUEST_CODE_PAPER_CAMERA)
    }

    override fun authenticateForVaultReveal(reason: String, callback: (Result<Boolean>) -> Unit) {
        mainHandler.post {
            val authenticators = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                BiometricManager.Authenticators.BIOMETRIC_STRONG or
                    BiometricManager.Authenticators.BIOMETRIC_WEAK or
                    BiometricManager.Authenticators.DEVICE_CREDENTIAL
            } else {
                BiometricManager.Authenticators.BIOMETRIC_WEAK or
                    BiometricManager.Authenticators.DEVICE_CREDENTIAL
            }
            val bm = BiometricManager.from(appContext)
            val canAuth = bm.canAuthenticate(authenticators)
            if (canAuth != BiometricManager.BIOMETRIC_SUCCESS) {
                callback(Result.success(true))
                return@post
            }

            var settled = false
            fun finish(ok: Boolean) {
                if (!settled) {
                    settled = true
                    callback(Result.success(ok))
                }
            }

            try {
                val executor = ContextCompat.getMainExecutor(activity)
                val prompt = BiometricPrompt(
                    activity,
                    executor,
                    object : BiometricPrompt.AuthenticationCallback() {
                        override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                            finish(true)
                        }

                        override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                            finish(false)
                        }
                    }
                )
                val info = BiometricPrompt.PromptInfo.Builder()
                    .setTitle("人脸或指纹验证")
                    .setSubtitle(reason)
                    .setAllowedAuthenticators(authenticators)
                    .build()
                prompt.authenticate(info)
            } catch (_: Throwable) {
                finish(false)
            }
        }
    }

    override fun probeMediaHeader(sourceHandle: Long, callback: (Result<MediaHeaderDto>) -> Unit) {
        runBg(callback) { mediaBridge.probeMediaHeader(sourceHandle) }
    }

    override fun disposeSourceHandle(sourceHandle: Long, callback: (Result<Unit>) -> Unit) {
        runBg(callback) { mediaBridge.disposeSourceHandle(sourceHandle) }
    }

    override fun decodeInferenceFrame(
        sourceHandle: Long,
        spec: FrameDecodeSpecDto,
        callback: (Result<FrameInfoDto>) -> Unit
    ) {
        runBg(callback) {
            val bmp = mediaBridge.decodeBitmap(sourceHandle, spec)
            ortManager.registerFrame(bmp)
        }
    }

    override fun runOcrDet(frameHandle: Long, callback: (Result<DetProbMapDto>) -> Unit) {
        runBg(callback) { ortManager.runOcrDetSync(frameHandle) }
    }

    override fun cropAndRunOcrClsRec(
        frameHandle: Long,
        quads: List<QuadDto>,
        callback: (Result<List<RecTokenRawDto>>) -> Unit
    ) {
        runBg(callback) { ortManager.cropAndRunOcrClsRecSync(frameHandle, quads) }
    }

    override fun runYunetFace(frameHandle: Long, callback: (Result<YunetRawOutputDto>) -> Unit) {
        runBg(callback) { ortManager.runYunetFaceSync(frameHandle) }
    }

    override fun scanBarcodes(
        frameHandle: Long,
        callback: (Result<List<NormalizedBoxDto>>) -> Unit
    ) {
        runBg(callback) { ortManager.scanBarcodesSync(frameHandle) }
    }

    override fun extractFrameProxyRgb(
        frameHandle: Long,
        maxWidth: Long,
        callback: (Result<ProxyRgbDto?>) -> Unit
    ) {
        runBg(callback) { ortManager.extractFrameProxyRgbSync(frameHandle, maxWidth.toInt()) }
    }

    override fun releaseFrame(frameHandle: Long, callback: (Result<Unit>) -> Unit) {
        runBg(callback) { ortManager.releaseFrameSync(frameHandle) }
    }

    override fun decodePreviewTile(
        sourceHandle: Long,
        spec: FrameDecodeSpecDto,
        callback: (Result<ByteArray>) -> Unit
    ) {
        runBg(callback) { mediaBridge.decodePreviewJpeg(sourceHandle, spec) }
    }

    override fun commitImageBurnIn(
        sourceHandle: Long,
        masks: List<NormalizedBoxDto>,
        outPath: String,
        maxLongEdge: Long,
        jpegQuality: Long,
        asPng: Boolean,
        callback: (Result<Unit>) -> Unit
    ) {
        runBg(callback) {
            mediaBridge.commitImageBurnIn(
                sourceHandle,
                masks,
                outPath,
                maxLongEdge.toInt(),
                jpegQuality.toInt(),
                asPng
            )
        }
    }

    override fun renderBurnedTileRgb(
        sourceHandle: Long,
        cropTop: Long,
        cropHeight: Long,
        masks: List<NormalizedBoxDto>,
        callback: (Result<ByteArray>) -> Unit
    ) {
        runBg(callback) {
            mediaBridge.renderBurnedTileRgb(
                sourceHandle,
                cropTop.toInt(),
                cropHeight.toInt(),
                masks
            )
        }
    }

    override fun renderPdfPageJpegWithMasks(
        sourceHandle: Long,
        pageIndex: Long,
        masks: List<NormalizedBoxDto>,
        maxDpi: Long,
        jpegQuality: Long,
        callback: (Result<PageJpegResultDto>) -> Unit
    ) {
        runBg(callback) {
            mediaBridge.renderPdfPageJpegWithMasks(
                sourceHandle,
                pageIndex.toInt(),
                masks,
                maxDpi.toInt(),
                jpegQuality.toInt()
            )
        }
    }

    override fun loadEncryptedVaultJson(callback: (Result<String?>) -> Unit) {
        runBg(callback) { vaultBridge.loadPlaintextJson() }
    }

    override fun saveEncryptedVaultJson(plainJson: String, callback: (Result<Unit>) -> Unit) {
        runBg(callback) { vaultBridge.savePlaintextJson(plainJson) }
    }

    override fun resetEncryptedVault(callback: (Result<Unit>) -> Unit) {
        runBg(callback) { vaultBridge.resetVault() }
    }

    override fun sealVaultBackup(
        plainJson: String,
        passphrase: String,
        callback: (Result<String>) -> Unit
    ) {
        runBg(callback) { vaultBridge.sealVaultBackup(plainJson, passphrase) }
    }

    override fun openVaultBackup(
        envelopeJson: String,
        passphrase: String,
        callback: (Result<String>) -> Unit
    ) {
        runBg(callback) { vaultBridge.openVaultBackup(envelopeJson, passphrase) }
    }

    override fun pickAndReadVaultBackupEnvelope(callback: (Result<String?>) -> Unit) {
        mainHandler.post {
            pendingVaultBackupPickCallback?.invoke(Result.success(null))
            pendingVaultBackupPickCallback = callback
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
            }
            try {
                @Suppress("DEPRECATION")
                activity.startActivityForResult(intent, REQUEST_CODE_PICK_VAULT_BACKUP)
            } catch (_: Throwable) {
                pendingVaultBackupPickCallback = null
                callback(Result.success(null))
            }
        }
    }

    override fun getProvisioningStatus(callback: (Result<ProvisioningStatusDto?>) -> Unit) {
        callback(Result.success(null))
    }

    override fun shareExportFiles(
        paths: List<String>,
        mimeType: String,
        callback: (Result<Unit>) -> Unit
    ) {
        mainHandler.post {
            try {
                val uris = ArrayList<Uri>(paths.size)
                val auth = fileProviderAuthority()
                for (p in paths) {
                    uris.add(FileProvider.getUriForFile(appContext, auth, File(p)))
                }
                val shareIntent = if (uris.size == 1) {
                    Intent(Intent.ACTION_SEND).apply {
                        type = mimeType
                        putExtra(Intent.EXTRA_STREAM, uris[0])
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                } else {
                    Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                        type = mimeType
                        putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                }

                val chooser = Intent.createChooser(shareIntent, "分享脱敏文件").apply {
                    putExtra(
                        Intent.EXTRA_EXCLUDE_COMPONENTS,
                        arrayOf(ComponentName(appContext, MainActivity::class.java))
                    )
                }
                activity.startActivity(chooser)
                callback(Result.success(Unit))
            } catch (_: Throwable) {
                callback(Result.failure(FlutterError("ERR_EXPORT_WRITE_FAILED", "Share failed", null)))
            }
        }
    }

    override fun copyImageSensitive(path: String, callback: (Result<Unit>) -> Unit) {
        mainHandler.post {
            try {
                val uri = FileProvider.getUriForFile(appContext, fileProviderAuthority(), File(path))
                val clip = ClipData.newUri(appContext.contentResolver, "Redacted Image", uri)
                val extras = PersistableBundle().apply {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
                    } else {
                        putBoolean("android.content.extra.IS_SENSITIVE", true)
                    }
                }
                clip.description.extras = extras
                val cm = appContext.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                cm.setPrimaryClip(clip)
                callback(Result.success(Unit))
            } catch (_: Throwable) {
                callback(Result.failure(FlutterError("ERR_EXPORT_WRITE_FAILED", "Copy failed", null)))
            }
        }
    }

    override fun saveToPublicStorage(
        path: String,
        mimeType: String,
        callback: (Result<String>) -> Unit
    ) {
        runBg(callback) {
            val src = File(path)
            val isImage = mimeType.startsWith("image/")
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, src.name)
                put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
                put(
                    MediaStore.MediaColumns.RELATIVE_PATH,
                    if (isImage) {
                        "${Environment.DIRECTORY_PICTURES}/PII-Redactor"
                    } else {
                        "${Environment.DIRECTORY_DOCUMENTS}/PII-Redactor"
                    }
                )
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val collection = if (isImage) {
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI
            } else {
                MediaStore.Files.getContentUri("external")
            }
            val resolver = appContext.contentResolver
            val uri = resolver.insert(collection, values)
                ?: throw FlutterError("ERR_EXPORT_WRITE_FAILED", "MediaStore insert failed", null)
            try {
                resolver.openOutputStream(uri)?.use { out ->
                    FileInputStream(src).use { inp -> inp.copyTo(out, 64 * 1024) }
                } ?: throw FlutterError("ERR_EXPORT_WRITE_FAILED", "MediaStore stream null", null)
                values.clear()
                values.put(MediaStore.MediaColumns.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
                src.name
            } catch (t: Throwable) {
                resolver.delete(uri, null, null)
                throw t
            }
        }
    }

    override fun sweepExpiredCache(
        activeSessionId: String?,
        forceAll: Boolean,
        callback: (Result<CacheStatsDto>) -> Unit
    ) {
        runBg(callback) {
            val exportsDir = File(appContext.cacheDir, "exports")
            if (!exportsDir.isDirectory) {
                return@runBg CacheStatsDto(
                    fileCount = 0L,
                    totalBytes = 0L,
                    inboxRemainingCount = 0L
                )
            }
            val now = System.currentTimeMillis()
            val dirs = exportsDir.listFiles { f -> f.isDirectory }
                ?.sortedByDescending { it.lastModified() }
                ?: emptyList()

            var keptSessions = 0
            var totalBytes = 0L
            var totalFiles = 0L

            for (dir in dirs) {
                val isActive = !activeSessionId.isNullOrEmpty() && dir.name == activeSessionId
                val hasTmp = dir.listFiles()?.any { it.name.endsWith(".tmp") } == true
                if (!forceAll && (isActive || hasTmp)) {
                    val sz = dirSize(dir)
                    totalBytes += sz.first
                    totalFiles += sz.second
                    keptSessions++
                    continue
                }

                val ageMs = now - dir.lastModified()
                val sz = dirSize(dir)
                val shouldDelete = forceAll ||
                    (ageMs >= CACHE_GRACE_MS && (keptSessions >= CACHE_MAX_SESSIONS || totalBytes + sz.first > CACHE_MAX_BYTES))
                if (shouldDelete) {
                    dir.deleteRecursively()
                } else {
                    totalBytes += sz.first
                    totalFiles += sz.second
                    keptSessions++
                }
            }

            if (forceAll) {
                mainHandler.post { clearOwnClipboardIfMatched() }
            }
            CacheStatsDto(
                fileCount = totalFiles,
                totalBytes = totalBytes,
                inboxRemainingCount = 0L
            )
        }
    }

    private fun clearOwnClipboardIfMatched() {
        try {
            val cm = appContext.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            val clip = cm.primaryClip ?: return
            if (clip.itemCount > 0) {
                val uri = clip.getItemAt(0).uri
                if (uri != null && uri.authority == fileProviderAuthority()) {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        cm.clearPrimaryClip()
                    }
                }
            }
        } catch (_: Throwable) {}
    }

    private fun dirSize(dir: File): Pair<Long, Long> {
        var bytes = 0L
        var files = 0L
        dir.walkTopDown().forEach { f ->
            if (f.isFile) {
                bytes += f.length()
                files++
            }
        }
        return Pair(bytes, files)
    }

    fun close() {
        worker.execute {
            mediaBridge.closeAll()
            ortManager.close()
        }
        worker.shutdown()
    }
}
