package com.dsh.screenshotalbum

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.graphics.Color
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.FileObserver
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.Settings
import android.view.WindowManager
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsControllerCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

class MainActivity : FlutterActivity() {
    companion object {
        private const val PLATFORM_CHANNEL = "com.dsh.screenshotalbum/platform"
        private const val MEDIA_EVENTS_CHANNEL = "com.dsh.screenshotalbum/media_changes"
        private const val REQUEST_READ_STORAGE = 1001
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val backgroundExecutor = Executors.newSingleThreadExecutor()

    private var eventSink: EventChannel.EventSink? = null
    private var contentObserver: ContentObserver? = null
    private var fileObserver: FileObserver? = null
    private var watchedDirPath: String? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var thumbnailStore: ThumbnailStore? = null
    private var appIconStore: AppIconStore? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        thumbnailStore = ThumbnailStore(this)
        appIconStore = AppIconStore(this)
        applyEdgeToEdge(isDark = isNightMode())
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PLATFORM_CHANNEL)
            .setMethodCallHandler { call, result -> handleMethod(call, result) }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, MEDIA_EVENTS_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    startObservingMedia()
                }

                override fun onCancel(arguments: Any?) {
                    stopObservingMedia()
                    eventSink = null
                }
            })
    }

    override fun onDestroy() {
        pendingPermissionResult?.success(false)
        pendingPermissionResult = null
        stopObservingMedia()
        thumbnailStore?.destroy()
        thumbnailStore = null
        appIconStore?.destroy()
        appIconStore = null
        backgroundExecutor.shutdown()
        super.onDestroy()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_READ_STORAGE) {
            val granted = grantResults.isNotEmpty() &&
                grantResults.all { it == PackageManager.PERMISSION_GRANTED }
            pendingPermissionResult?.success(granted)
            pendingPermissionResult = null
        }
    }

    private fun bootstrapPayload(
        extPath: String,
        cachePath: String,
        filesPath: String,
        hasPerm: Boolean,
        icons: Map<String, String>,
    ): Map<String, Any> = mapOf(
        "externalStoragePath" to extPath,
        "cacheDirPath" to cachePath,
        "filesDirPath" to filesPath,
        "hasStoragePermission" to hasPerm,
        "cachedIcons" to icons,
    )

    private fun handleMethod(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "bootstrapStartup" -> {
                val iconSizePx = call.argument<Number>("iconSizePx")?.toInt() ?: 96
                val extPath = Environment.getExternalStorageDirectory().absolutePath
                val cachePath = cacheDir.absolutePath
                val filesPath = filesDir.absolutePath
                val hasPerm = hasStoragePermission()
                val store = appIconStore
                if (iconSizePx <= 0 || store == null || backgroundExecutor.isShutdown) {
                    result.success(bootstrapPayload(extPath, cachePath, filesPath, hasPerm, emptyMap()))
                    return
                }
                try {
                    backgroundExecutor.execute {
                        val icons = store.listCachedIconPaths(iconSizePx)
                        mainHandler.post {
                            replySafe {
                                result.success(bootstrapPayload(extPath, cachePath, filesPath, hasPerm, icons))
                            }
                        }
                    }
                } catch (_: RejectedExecutionException) {
                    replySafe {
                        result.success(bootstrapPayload(extPath, cachePath, filesPath, hasPerm, emptyMap()))
                    }
                }
            }
            "reportFullyDrawn" -> {
                try {
                    reportFullyDrawn()
                } catch (_: Exception) {}
                result.success(true)
            }
            "hasStoragePermission" -> result.success(hasStoragePermission())
            "requestStoragePermission" -> requestStoragePermission(result)
            "getExternalStoragePath" -> result.success(Environment.getExternalStorageDirectory().absolutePath)
            "resolveAppLabels" -> {
                val packages = call.argument<List<String>>("packages") ?: emptyList()
                resolveAppLabels(packages, result)
            }
            "getAppIcon" -> {
                val store = appIconStore
                val packages = call.argument<List<String>>("packages") ?: emptyList()
                val sizePx = call.argument<Number>("sizePx")?.toInt() ?: 96
                if (store == null || packages.isEmpty()) {
                    result.success(null)
                    return
                }
                store.getAppIcon(packages, sizePx) { path ->
                    replySafe { result.success(path) }
                }
            }
            "openEditor" -> {
                val path = call.argument<String>("path")
                if (path.isNullOrEmpty()) {
                    result.success(false)
                } else {
                    result.success(ShotProvider.openEditor(this, File(path)))
                }
            }
            "notifyMediaChanged" -> {
                val paths = call.argument<List<String>>("paths") ?: emptyList()
                if (paths.isNotEmpty()) {
                    MediaScannerConnection.scanFile(this, paths.toTypedArray(), null, null)
                }
                result.success(true)
            }
            "setWatchDir" -> {
                val path = call.argument<String>("path")
                updateFileObserver(path)
                result.success(true)
            }
            "syncSystemBars" -> {
                val isDark = call.argument<Boolean>("isDark") ?: isNightMode()
                applyEdgeToEdge(isDark)
                result.success(true)
            }
            "getThumbnail" -> {
                val store = thumbnailStore
                val path = call.argument<String>("path")
                if (store == null || path.isNullOrEmpty()) {
                    result.success(null)
                    return
                }
                val size = call.argument<Number>("size")?.toLong() ?: 0L
                val mtime = call.argument<Number>("mtime")?.toLong() ?: 0L
                val reqW = call.argument<Number>("w")?.toInt() ?: 340
                val reqH = call.argument<Number>("h")?.toInt() ?: 600
                val priority = call.argument<Number>("priority")?.toLong() ?: 10L
                store.getThumbnail(path, size, mtime, reqW, reqH, priority) { out ->
                    replySafe { result.success(out) }
                }
            }
            "prewarmThumbnails" -> {
                val store = thumbnailStore
                val items = call.argument<List<Map<String, Any>>>("items") ?: emptyList()
                val priority = call.argument<Number>("priority")?.toLong() ?: 1L
                if (store == null || items.isEmpty()) {
                    result.success(emptyMap<String, String>())
                    return
                }
                store.prewarmThumbnails(items, priority) { readyMap ->
                    replySafe { result.success(readyMap) }
                }
            }
            "cancelThumbnails" -> {
                val paths = call.argument<List<String>>("paths") ?: emptyList()
                thumbnailStore?.cancelThumbnails(paths)
                result.success(true)
            }
            "evictThumbnails" -> {
                val paths = call.argument<List<String>>("paths") ?: emptyList()
                thumbnailStore?.evictPaths(paths)
                result.success(true)
            }
            "setThumbnailConcurrency" -> {
                val threads = call.argument<Number>("threads")?.toInt() ?: 4
                thumbnailStore?.setConcurrency(threads)
                result.success(true)
            }
            "clearThumbnailCache" -> {
                thumbnailStore?.clearCache()
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun requiredLegacyPermissions(): Array<String> {
        return if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.Q) {
            arrayOf(
                Manifest.permission.READ_EXTERNAL_STORAGE,
                Manifest.permission.WRITE_EXTERNAL_STORAGE,
            )
        } else {
            arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
    }

    private fun hasStoragePermission(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            return Environment.isExternalStorageManager()
        }
        return requiredLegacyPermissions().all {
            checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED
        }
    }

    private fun requestStoragePermission(result: MethodChannel.Result) {
        if (hasStoragePermission()) {
            result.success(true)
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                startActivity(
                    Intent(
                        Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                        Uri.parse("package:$packageName"),
                    ),
                )
            } catch (_: Exception) {
                try {
                    startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
                } catch (_: Exception) {}
            }
            result.success(false)
            return
        }
        pendingPermissionResult?.success(false)
        pendingPermissionResult = result
        requestPermissions(requiredLegacyPermissions(), REQUEST_READ_STORAGE)
    }

    private fun resolveAppLabels(packages: List<String>, result: MethodChannel.Result) {
        if (backgroundExecutor.isShutdown) {
            result.success(emptyMap<String, String>())
            return
        }
        backgroundExecutor.execute {
            val pm = packageManager
            val wanted = packages.toHashSet()
            val labels = HashMap<String, String>()
            try {
                for (info in pm.getInstalledApplications(0)) {
                    if (wanted.contains(info.packageName)) {
                        val label = pm.getApplicationLabel(info).toString()
                        if (label.isNotEmpty()) {
                            labels[info.packageName] = label
                        }
                    }
                }
            } catch (_: Exception) {}
            mainHandler.post {
                replySafe { result.success(labels) }
            }
        }
    }

    private fun applyEdgeToEdge(isDark: Boolean) {
        WindowCompat.setDecorFitsSystemWindows(window, false)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.VANILLA_ICE_CREAM) {
            @Suppress("DEPRECATION")
            window.statusBarColor = Color.TRANSPARENT
            @Suppress("DEPRECATION")
            window.navigationBarColor = Color.TRANSPARENT
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val attrs = window.attributes
            attrs.layoutInDisplayCutoutMode =
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
            window.attributes = attrs
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val attrs = window.attributes
            @Suppress("DEPRECATION")
            attrs.layoutInDisplayCutoutMode =
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            window.attributes = attrs
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isStatusBarContrastEnforced = false
            window.isNavigationBarContrastEnforced = false
        }
        val controller = WindowInsetsControllerCompat(window, window.decorView)
        controller.isAppearanceLightStatusBars = !isDark
        controller.isAppearanceLightNavigationBars = !isDark
    }

    private fun isNightMode(): Boolean {
        val mask = resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK
        return mask == android.content.res.Configuration.UI_MODE_NIGHT_YES
    }

    private fun startObservingMedia() {
        if (contentObserver == null) {
            val observer = object : ContentObserver(mainHandler) {
                override fun onChange(selfChange: Boolean, uri: Uri?) {
                    emitMediaEvent("contentObserver", uri?.toString())
                }
            }
            contentResolver.registerContentObserver(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                true,
                observer,
            )
            contentObserver = observer
        }
        updateFileObserver(watchedDirPath)
    }

    private fun stopObservingMedia() {
        eventSink = null
        contentObserver?.let { contentResolver.unregisterContentObserver(it) }
        contentObserver = null
        fileObserver?.stopWatching()
        fileObserver = null
    }

    private fun updateFileObserver(dirPath: String?) {
        watchedDirPath = dirPath
        fileObserver?.stopWatching()
        fileObserver = null
        if (dirPath.isNullOrEmpty() || eventSink == null) return
        val dir = File(dirPath)
        if (!dir.isDirectory) return
        val mask = FileObserver.CLOSE_WRITE or
            FileObserver.MOVED_TO or
            FileObserver.MOVED_FROM or
            FileObserver.DELETE
        val onFileEvent: (String?) -> Unit = { path ->
            mainHandler.post { emitMediaEvent("fileObserver", path) }
        }
        val observer = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            object : FileObserver(dir, mask) {
                override fun onEvent(event: Int, path: String?) = onFileEvent(path)
            }
        } else {
            @Suppress("DEPRECATION")
            object : FileObserver(dir.absolutePath, mask) {
                override fun onEvent(event: Int, path: String?) = onFileEvent(path)
            }
        }
        observer.startWatching()
        fileObserver = observer
    }

    private inline fun replySafe(crossinline block: () -> Unit) {
        if (isDestroyed) return
        try {
            block()
        } catch (_: Exception) {}
    }

    private fun emitMediaEvent(source: String, detail: String?) {
        eventSink?.success(mapOf("source" to source, "detail" to (detail ?: "")))
    }
}
