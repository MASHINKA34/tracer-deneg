package ru.milionchik.app

import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

/** Одноразовый доступ к выбранному документу без разрешения на всё хранилище. */
internal class CsvPickerChannel(
    private val activity: Activity,
    messenger: BinaryMessenger,
) {
    companion object {
        private const val TAG = "CsvPicker"
        private const val REQUEST = 0x4353
        private const val MAX_BYTES = 2 * 1024 * 1024
    }

    private val channel = MethodChannel(messenger, "ru.milionchik.app/csv")
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private var pending: MethodChannel.Result? = null
    private var started = 0L

    fun attach() {
        channel.setMethodCallHandler { call, result ->
            when {
                call.method != "pick" -> result.notImplemented()
                pending != null -> result.error("busy", null, null)
                else -> open(result)
            }
        }
    }

    fun detach() {
        channel.setMethodCallHandler(null)
        pending?.let { finish(it, error = "detached") }
        worker.shutdownNow()
    }

    private fun open(result: MethodChannel.Result) {
        started = SystemClock.elapsedRealtime()
        pending = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(
                Intent.EXTRA_MIME_TYPES,
                arrayOf("text/*", "application/csv", "application/vnd.ms-excel", "application/octet-stream"),
            )
        }
        try {
            Log.i(TAG, "open job=$started")
            activity.startActivityForResult(intent, REQUEST)
        } catch (e: Exception) {
            finish(result, error = "unavailable", cause = e)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST) return false
        val result = pending ?: return true
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK) {
            finish(result)
        } else if (uri == null || uri.scheme != ContentResolver.SCHEME_CONTENT) {
            finish(result, error = "read_failed")
        } else {
            val resolver = activity.applicationContext.contentResolver
            worker.execute {
                try {
                    // Размер, сообщённый поставщиком документа, может отсутствовать.
                    val bytes = checkNotNull(resolver.openInputStream(uri)).use { input ->
                        val output = ByteArrayOutputStream()
                        val buffer = ByteArray(8192)
                        while (true) {
                            val count = input.read(buffer)
                            if (count < 0) break
                            if (output.size() + count > MAX_BYTES) return@use null
                            output.write(buffer, 0, count)
                        }
                        output.toByteArray()
                    }
                    main.post {
                        if (bytes == null) finish(result, error = "too_large")
                        else finish(result, bytes)
                    }
                } catch (e: Exception) {
                    main.post { finish(result, error = "read_failed", cause = e) }
                }
            }
        }
        return true
    }

    private fun finish(
        result: MethodChannel.Result,
        bytes: ByteArray? = null,
        error: String? = null,
        cause: Exception? = null,
    ) {
        if (pending !== result) return
        pending = null
        val elapsed = SystemClock.elapsedRealtime() - started
        val event = "pick job=$started elapsedMs=$elapsed"
        if (error == null) {
            Log.i(TAG, "$event cancelled=${bytes == null} bytes=${bytes?.size ?: 0}")
            result.success(bytes)
        } else {
            // Сообщение и путь исключения могут содержать имя личного документа.
            Log.w(TAG, "$event error=$error type=${cause?.javaClass?.simpleName}")
            result.error(error, null, null)
        }
    }
}
