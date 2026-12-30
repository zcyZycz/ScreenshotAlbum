package com.dsh.screenshotalbum

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapRegionDecoder
import android.graphics.Rect
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.Comparator
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.PriorityBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

class ThumbnailStore(context: Context) {
    private val cacheDir = File(context.applicationContext.cacheDir, "thumbs").apply { mkdirs() }
    private val mainHandler = Handler(Looper.getMainLooper())
    private val seqGen = AtomicLong(0)
    private val inFlight = ConcurrentHashMap<String, RequestHandle>()
    private val readyPaths = ConcurrentHashMap<String, String>()

    private val maxBytes: Long = 120L * 1024L * 1024L

    @Volatile
    private var lastPruneMs: Long = 0L

    private var executor: ThreadPoolExecutor = createExecutor(4)

    @Volatile
    private var currentConcurrency: Int = 4

    private class RequestHandle(
        val key: String,
        val cancelFlag: AtomicBoolean = AtomicBoolean(false),
    )

    private class PrioritizedTask(
        val priority: Long,
        val seq: Long,
        private val action: () -> Unit,
    ) : Runnable, Comparable<PrioritizedTask> {
        override fun run() = action()

        override fun compareTo(other: PrioritizedTask): Int {
            val pCmp = other.priority.compareTo(this.priority)
            if (pCmp != 0) return pCmp
            return if (priority >= 10L) {
                other.seq.compareTo(this.seq)
            } else {
                this.seq.compareTo(other.seq)
            }
        }
    }

    private fun createExecutor(threads: Int): ThreadPoolExecutor {
        return ThreadPoolExecutor(
            threads,
            threads,
            30L,
            TimeUnit.SECONDS,
            PriorityBlockingQueue(),
        ).apply { allowCoreThreadTimeOut(true) }
    }

    @Synchronized
    fun setConcurrency(threads: Int) {
        val clamped = threads.coerceIn(1, 6)
        if (clamped == currentConcurrency) return
        if (clamped > currentConcurrency) {
            executor.maximumPoolSize = clamped
            executor.corePoolSize = clamped
        } else {
            executor.corePoolSize = clamped
            executor.maximumPoolSize = clamped
        }
        currentConcurrency = clamped
    }

    fun getThumbnail(
        path: String,
        size: Long,
        mtimeMs: Long,
        reqW: Int,
        reqH: Int,
        priority: Long,
        callback: (String?) -> Unit,
    ) {
        val key = cacheKey(path, size, mtimeMs, reqW, reqH)
        val memHit = readyPaths[key]
        if (memHit != null) {
            callback(memHit)
            return
        }
        val cached = File(cacheDir, "$key.webp")
        if (cached.exists() && cached.length() > 0L) {
            cached.setLastModified(System.currentTimeMillis())
            readyPaths[key] = cached.absolutePath
            callback(cached.absolutePath)
            return
        }

        val handle = RequestHandle(key)
        inFlight[path]?.cancelFlag?.set(true)
        inFlight[path] = handle

        executor.execute(
            PrioritizedTask(priority = priority, seq = seqGen.incrementAndGet()) {
                var resultPath: String? = null
                try {
                    if (!handle.cancelFlag.get()) {
                        resultPath = generateThumbnail(
                            srcPath = path,
                            key = key,
                            dstFile = cached,
                            reqW = reqW,
                            reqH = reqH,
                            handle = handle,
                        )
                    }
                } finally {
                    inFlight.remove(path, handle)
                    mainHandler.post { callback(resultPath) }
                }
            },
        )
    }

    fun prewarmThumbnails(
        items: List<Map<String, Any>>,
        priority: Long,
        callback: (Map<String, String>) -> Unit,
    ) {
        if (items.isEmpty()) {
            mainHandler.post { callback(emptyMap()) }
            return
        }
        val results = ConcurrentHashMap<String, String>()
        val remaining = AtomicInteger(items.size)

        fun completeOne() {
            if (remaining.decrementAndGet() == 0) {
                mainHandler.post { callback(HashMap(results)) }
            }
        }

        for (item in items) {
            val path = item["path"] as? String
            if (path == null) {
                completeOne()
                continue
            }
            val size = (item["size"] as? Number)?.toLong() ?: 0L
            val mtimeMs = (item["mtime"] as? Number)?.toLong() ?: 0L
            val reqW = (item["w"] as? Number)?.toInt() ?: 340
            val reqH = (item["h"] as? Number)?.toInt() ?: 600
            val key = cacheKey(path, size, mtimeMs, reqW, reqH)
            val memHit = readyPaths[key]
            if (memHit != null) {
                results[path] = memHit
                completeOne()
                continue
            }
            val cached = File(cacheDir, "$key.webp")
            if (cached.exists() && cached.length() > 0L) {
                readyPaths[key] = cached.absolutePath
                results[path] = cached.absolutePath
                completeOne()
                continue
            }
            try {
                executor.execute(
                    PrioritizedTask(priority = priority, seq = seqGen.incrementAndGet()) {
                        try {
                            val out = generateThumbnail(
                                srcPath = path,
                                key = key,
                                dstFile = cached,
                                reqW = reqW,
                                reqH = reqH,
                                handle = RequestHandle(key),
                            )
                            if (out != null) {
                                results[path] = out
                            }
                        } finally {
                            completeOne()
                        }
                    },
                )
            } catch (_: Exception) {
                completeOne()
            }
        }
    }

    fun cancelThumbnails(paths: List<String>) {
        for (p in paths) {
            inFlight.remove(p)?.cancelFlag?.set(true)
        }
    }

    fun evictPaths(paths: List<String>) {
        cancelThumbnails(paths)
        if (paths.isEmpty()) return
        val prefixes = paths.map { "${shortSha(it)}_" }.toSet()
        for (key in readyPaths.keys) {
            if (prefixes.any { key.startsWith(it) }) {
                readyPaths.remove(key)
            }
        }
        executor.execute(
            PrioritizedTask(priority = 5L, seq = seqGen.incrementAndGet()) {
                val files = cacheDir.listFiles() ?: return@PrioritizedTask
                for (f in files) {
                    if (prefixes.any { f.name.startsWith(it) }) {
                        f.delete()
                    }
                }
            },
        )
    }

    fun clearCache() {
        for (h in inFlight.values) {
            h.cancelFlag.set(true)
        }
        inFlight.clear()
        readyPaths.clear()
        cacheDir.listFiles()?.forEach { it.delete() }
    }

    private fun generateThumbnail(
        srcPath: String,
        key: String,
        dstFile: File,
        reqW: Int,
        reqH: Int,
        handle: RequestHandle,
    ): String? {
        if (dstFile.exists() && dstFile.length() > 0L) {
            readyPaths[key] = dstFile.absolutePath
            return dstFile.absolutePath
        }
        val srcFile = File(srcPath)
        if (!srcFile.isFile) return null

        val bmp = decodeWithBitmapFactory(srcPath, reqW, reqH, handle) ?: return null
        if (handle.cancelFlag.get()) {
            bmp.recycle()
            return null
        }

        var tmp: File? = null
        return try {
            tmp = File(cacheDir, "${dstFile.name}.${Thread.currentThread().id}.tmp")
            FileOutputStream(tmp).use { out ->
                val format = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    Bitmap.CompressFormat.WEBP_LOSSY
                } else {
                    @Suppress("DEPRECATION")
                    Bitmap.CompressFormat.WEBP
                }
                bmp.compress(format, 80, out)
            }
            if (!tmp.renameTo(dstFile)) {
                tmp.delete()
                if (!dstFile.exists()) return null
            }
            readyPaths[key] = dstFile.absolutePath
            maybePruneLru()
            dstFile.absolutePath
        } catch (_: Exception) {
            tmp?.delete()
            null
        } finally {
            bmp.recycle()
        }
    }

    private fun decodeWithBitmapFactory(
        srcPath: String,
        reqW: Int,
        reqH: Int,
        handle: RequestHandle,
    ): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(srcPath, bounds)
        val rawW = bounds.outWidth
        val rawH = bounds.outHeight
        if (rawW <= 0 || rawH <= 0 || handle.cancelFlag.get()) return null

        val isExtremeTall = rawH.toFloat() / rawW.toFloat() > 3.5f
        if (isExtremeTall) {
            val regionH = (rawW * 2.2f).toInt().coerceAtMost(rawH)
            val top = ((rawH - regionH) / 2).coerceAtLeast(0)
            var decoder: BitmapRegionDecoder? = null
            try {
                decoder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    BitmapRegionDecoder.newInstance(srcPath)
                } else {
                    @Suppress("DEPRECATION")
                    BitmapRegionDecoder.newInstance(srcPath, false)
                }
                if (decoder != null) {
                    val opts = BitmapFactory.Options().apply {
                        inSampleSize = computeInSampleSize(rawW, regionH, reqW, reqH)
                        inPreferredConfig = Bitmap.Config.RGB_565
                    }
                    val regionBmp = decoder.decodeRegion(Rect(0, top, rawW, top + regionH), opts)
                    if (regionBmp != null) {
                        return downscaleIfNeeded(regionBmp, reqW, reqH)
                    }
                }
            } catch (_: Exception) {
            } finally {
                decoder?.recycle()
            }
        }

        val opts = BitmapFactory.Options().apply {
            inSampleSize = computeInSampleSize(rawW, rawH, reqW, reqH)
            inPreferredConfig = Bitmap.Config.RGB_565
        }
        val decoded = BitmapFactory.decodeFile(srcPath, opts) ?: return null
        return downscaleIfNeeded(decoded, reqW, reqH)
    }

    private fun downscaleIfNeeded(bmp: Bitmap, reqW: Int, reqH: Int): Bitmap {
        val w = bmp.width
        val h = bmp.height
        if (w <= reqW && h <= reqH) return bmp
        val scale = minOf(reqW.toFloat() / w, reqH.toFloat() / h)
        if (scale >= 0.92f) return bmp
        val tw = (w * scale).toInt().coerceAtLeast(1)
        val th = (h * scale).toInt().coerceAtLeast(1)
        val scaled = Bitmap.createScaledBitmap(bmp, tw, th, true)
        if (scaled != bmp) bmp.recycle()
        return scaled
    }

    private fun computeInSampleSize(rawW: Int, rawH: Int, reqW: Int, reqH: Int): Int {
        var sample = 1
        while ((rawW / (sample * 2)) >= reqW && (rawH / (sample * 2)) >= reqH) {
            sample *= 2
        }
        return sample
    }

    private fun maybePruneLru() {
        val now = System.currentTimeMillis()
        if (now - lastPruneMs < 30_000L) return
        lastPruneMs = now
        val files = cacheDir.listFiles() ?: return
        var total = 0L
        for (f in files) {
            if (f.name.endsWith(".webp")) total += f.length()
        }
        if (total <= maxBytes) return
        val target = (maxBytes * 0.75).toLong()
        files.sortWith(Comparator.comparingLong { it.lastModified() })
        for (f in files) {
            if (total <= target) break
            val len = f.length()
            if (f.delete()) {
                total -= len
                readyPaths.remove(f.name.removeSuffix(".webp"))
            }
        }
    }

    private fun cacheKey(
        path: String,
        size: Long,
        mtimeMs: Long,
        reqW: Int,
        reqH: Int,
    ): String {
        val pathPart = shortSha(path)
        val metaPart = shortSha("$size|$mtimeMs|${reqW}x$reqH|bf_webp")
        return "${pathPart}_${metaPart}"
    }

    private fun shortSha(input: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(input.toByteArray())
        val hex = StringBuilder(16)
        for (i in 0 until 8) {
            hex.append(String.format("%02x", digest[i]))
        }
        return hex.toString()
    }

    fun destroy() {
        for (h in inFlight.values) {
            h.cancelFlag.set(true)
        }
        inFlight.clear()
        readyPaths.clear()
        executor.shutdownNow()
    }
}
