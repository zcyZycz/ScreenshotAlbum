package com.dsh.screenshotalbum

import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

class AppIconStore(context: Context) {
    private val appContext = context.applicationContext
    private val iconRoot = File(appContext.cacheDir, "package_icons").apply { mkdirs() }
    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor = Executors.newFixedThreadPool(2)
    private val readyPaths = ConcurrentHashMap<String, String>()
    private val pkgLocks = ConcurrentHashMap<String, Any>()
    private val safeNameRegex = Regex("[^A-Za-z0-9._-]")

    @Volatile
    private var destroyed = false

    fun listCachedIconPaths(sizePx: Int): Map<String, String> {
        if (destroyed || sizePx <= 0) return emptyMap()
        val targetPx = sizePx.coerceIn(48, 192)
        val suffix = "_$targetPx.webp"
        val out = HashMap<String, String>()
        val dirs = iconRoot.listFiles() ?: return out
        for (pkgDir in dirs) {
            if (!pkgDir.isDirectory) continue
            val pkg = pkgDir.name
            val children = pkgDir.listFiles() ?: continue
            var best: File? = null
            for (child in children) {
                if (!child.isFile || !child.name.endsWith(suffix) || child.length() <= 0L) {
                    continue
                }
                if (best == null || child.lastModified() > best.lastModified()) {
                    best = child
                }
            }
            if (best != null) {
                out[pkg] = best.absolutePath
            }
        }
        return out
    }

    fun getAppIcon(
        packages: List<String>,
        sizePx: Int,
        callback: (String?) -> Unit,
    ) {
        if (destroyed || packages.isEmpty()) {
            callback(null)
            return
        }
        val targetPx = sizePx.coerceIn(48, 192)
        for (pkg in packages) {
            val memKey = "$pkg|$targetPx"
            val cached = readyPaths[memKey]
            if (cached != null) {
                callback(cached)
                return
            }
        }

        try {
            executor.execute {
                if (destroyed) return@execute
                val resolved = resolveFirstAvailable(packages, targetPx)
                if (!destroyed) {
                    mainHandler.post {
                        if (!destroyed) {
                            callback(resolved)
                        }
                    }
                }
            }
        } catch (_: RejectedExecutionException) {
            callback(null)
        }
    }

    private fun resolveFirstAvailable(packages: List<String>, sizePx: Int): String? {
        val pm = appContext.packageManager
        for (pkg in packages) {
            if (pkg.isEmpty()) continue
            val memKey = "$pkg|$sizePx"
            val hit = readyPaths[memKey]
            if (hit != null && File(hit).isFile) {
                return hit
            }
            if (hit != null) {
                readyPaths.remove(memKey, hit)
            }
            val path = tryResolvePackage(pm, pkg, sizePx)
            if (path != null) {
                readyPaths[memKey] = path
                return path
            }
        }
        return null
    }

    private fun tryResolvePackage(
        pm: PackageManager,
        packageName: String,
        sizePx: Int,
    ): String? {
        return try {
            val pkgInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(0L))
            } else {
                @Suppress("DEPRECATION")
                pm.getPackageInfo(packageName, 0)
            }
            val versionStamp = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                "${pkgInfo.longVersionCode}_${pkgInfo.lastUpdateTime}"
            } else {
                @Suppress("DEPRECATION")
                "${pkgInfo.versionCode}_${pkgInfo.lastUpdateTime}"
            }
            val safePkg = packageName.replace(safeNameRegex, "_")
            val lock = pkgLocks.computeIfAbsent(safePkg) { Any() }
            synchronized(lock) {
                val pkgDir = File(iconRoot, safePkg)
                val targetFile = File(pkgDir, "${versionStamp}_$sizePx.webp")
                if (targetFile.isFile && targetFile.length() > 0L) {
                    return targetFile.absolutePath
                }
                val prefix = "${versionStamp}_"
                pkgDir.listFiles()?.forEach { child ->
                    if (!child.name.startsWith(prefix)) {
                        child.deleteRecursively()
                    }
                }
                pkgDir.mkdirs()

                val drawable = pm.getApplicationIcon(packageName)
                saveDrawable(drawable, targetFile, sizePx)
                targetFile.absolutePath
            }
        } catch (_: PackageManager.NameNotFoundException) {
            null
        } catch (_: Exception) {
            null
        }
    }

    private fun saveDrawable(drawable: Drawable, outFile: File, sizePx: Int) {
        val bitmap = Bitmap.createBitmap(sizePx, sizePx, Bitmap.Config.ARGB_8888)
        var tmp: File? = null
        try {
            val canvas = Canvas(bitmap)
            drawable.setBounds(0, 0, sizePx, sizePx)
            drawable.draw(canvas)

            tmp = File.createTempFile(outFile.name, ".tmp", outFile.parentFile)
            @Suppress("DEPRECATION")
            val format = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                Bitmap.CompressFormat.WEBP_LOSSY
            } else {
                Bitmap.CompressFormat.WEBP
            }
            val ok = FileOutputStream(tmp).use { fos ->
                bitmap.compress(format, 90, fos)
            }
            if (!ok || !tmp.renameTo(outFile)) {
                throw IOException("Failed to save icon ${outFile.name}")
            }
            tmp = null
        } finally {
            tmp?.delete()
            if (!bitmap.isRecycled) {
                bitmap.recycle()
            }
        }
    }

    fun destroy() {
        destroyed = true
        executor.shutdownNow()
        readyPaths.clear()
    }
}
