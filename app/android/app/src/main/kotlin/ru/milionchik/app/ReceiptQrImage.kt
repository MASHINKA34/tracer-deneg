package ru.milionchik.app

import android.content.ContentResolver
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.SystemClock
import android.util.Log
import com.google.zxing.LuminanceSource
import com.google.zxing.RGBLuminanceSource
import java.time.OffsetDateTime
import java.time.format.DateTimeFormatter

/** Не передаём в журнал ни URI, ни текст, ни исключение от внешней библиотеки с данными кадра. */
internal fun readReceiptTotal(context: Context, frame: LuminanceSource, source: String, job: Long): ReceiptTotal {
    val start = SystemClock.elapsedRealtime()
    var reason: String? = null
    val result = try {
        if (minOf(frame.width, frame.height) < 24 || maxOf(frame.width, frame.height) > minOf(frame.width, frame.height) * 12) {
            ReceiptTotal()
        } else {
            ReceiptOcr { path -> context.assets.open(path).use { it.readBytes() } }.read(frame)
        }
    } catch (e: InterruptedException) {
        Thread.currentThread().interrupt()
        reason = "cancelled"
        ReceiptTotal()
    } catch (e: Exception) {
        reason = e.javaClass.simpleName
        ReceiptTotal()
    } catch (e: LinkageError) {
        reason = e.javaClass.simpleName
        ReceiptTotal()
    } catch (e: OutOfMemoryError) {
        reason = "memory"
        ReceiptTotal()
    }
    val elapsed = SystemClock.elapsedRealtime() - start
    val level = if (reason == null) "INFO" else "WARN"
    val status = if (result.amount == null) "manual" else "total"
    val time = OffsetDateTime.now().format(DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSSxxx"))
    Log.println(
        if (reason == null) Log.INFO else Log.WARN, "milionchik",
        "$time $level [receiptOcr] source=$source job=$job result=$status " +
            "date=${result.date != null} elapsedMs=$elapsed" + (reason?.let { " reason=$it" } ?: ""),
    )
    return result
}

/** Однократное чтение с ограничением и файла, и распакованного изображения. */
internal object ReceiptQrImage {
    private const val MAX_BYTES = 12 * 1024 * 1024
    private const val MAX_SOURCE_SIDE = 16_384
    private const val MAX_SOURCE_PIXELS = 64_000_000L
    private const val MAX_SIDE = 3072
    private const val MAX_PIXELS = 3 * 1024 * 1024

    class Failure(val code: String) : Exception()

    fun read(resolver: ContentResolver, uri: Uri) = luminance(loadBitmap(resolver, uri))

    private fun loadBitmap(resolver: ContentResolver, uri: Uri): Bitmap {
        // Провайдер может не знать размер. Лишний байт отличает ровно 12 МБ от превышения.
        val bytes = ByteArray(MAX_BYTES + 1)
        var size = 0
        val stream = resolver.openInputStream(uri) ?: throw Failure("read_failed")
        stream.use { input ->
            while (size < bytes.size) {
                val count = input.read(bytes, size, bytes.size - size)
                if (count < 0) break
                if (count == 0 || Thread.currentThread().isInterrupted) throw Failure("read_failed")
                size += count
            }
        }
        if (size > MAX_BYTES) throw Failure("too_large")
        if (size == 0) throw Failure("read_failed")

        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, size, options)
        val width = options.outWidth
        val height = options.outHeight
        if (width <= 0 || height <= 0) throw Failure("read_failed")
        if (width > MAX_SOURCE_SIDE || height > MAX_SOURCE_SIDE || width.toLong() * height > MAX_SOURCE_PIXELS) {
            throw Failure("too_large")
        }

        var sample = 1
        while (oversized((width + sample - 1) / sample, (height + sample - 1) / sample)) {
            sample *= 2
        }
        options.inJustDecodeBounds = false
        options.inSampleSize = sample
        options.inScaled = false
        options.inPreferredConfig = Bitmap.Config.ARGB_8888
        return BitmapFactory.decodeByteArray(bytes, 0, size, options) ?: throw Failure("read_failed")
    }

    private fun oversized(width: Int, height: Int): Boolean =
        width > MAX_SIDE || height > MAX_SIDE || width.toLong() * height > MAX_PIXELS

    private fun luminance(bitmap: Bitmap): RGBLuminanceSource {
        val width = bitmap.width
        val height = bitmap.height
        val pixels = try {
            if (oversized(width, height)) throw Failure("too_large")
            IntArray(width * height).also { pixels ->
                bitmap.getPixels(pixels, 0, width, 0, 0, width, height)
                if (bitmap.hasAlpha()) {
                    // Прозрачный фон QR в PNG иначе воспринимается как чёрный.
                    for (i in pixels.indices) if (pixels[i] ushr 24 == 0) pixels[i] = -1
                }
            }
        } finally {
            bitmap.recycle()
        }
        return RGBLuminanceSource(width, height, pixels)
    }
}
