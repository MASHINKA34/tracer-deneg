package ru.milionchik.app

import android.Manifest
import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.time.OffsetDateTime
import java.time.format.DateTimeFormatter
import java.util.concurrent.Executors
import java.util.concurrent.Future

internal class ReceiptQrChannel(
    private val activity: Activity,
    messenger: BinaryMessenger,
) {
    companion object {
        private const val CAMERA_PERMISSION = 0x5150
        private const val CAMERA = 0x5151
        private const val IMAGE = 0x5152
        private val timestamp = DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSSxxx")

        fun validText(text: String?): Boolean = text != null && text.length <= 512 && text.isNotBlank()
    }

    private class Job(val method: String, val result: MethodChannel.Result) {
        val started = SystemClock.elapsedRealtime()
        var imageTask: Future<*>? = null

        fun log(outcome: String, cause: Throwable? = null) {
            val elapsed = SystemClock.elapsedRealtime() - started
            val success = outcome in setOf("start", "success", "cancel", "total", "manual")
            val level = if (success) "INFO" else "WARN"
            // Сообщение исключения и стек провайдера могут содержать URI документа.
            val reason = if (cause == null) "" else " type=${cause.javaClass.simpleName}"
            val message = "${OffsetDateTime.now().format(timestamp)} $level [receiptQr] " +
                "source=$method job=$started result=$outcome elapsedMs=$elapsed$reason"
            Log.println(if (success) Log.INFO else Log.WARN, "milionchik", message)
        }
    }

    private val channel = MethodChannel(messenger, "ru.milionchik.app/receipt-qr")
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private var pending: Job? = null

    fun attach() {
        channel.setMethodCallHandler { call, result ->
            if (call.method == "cancelImage" && call.arguments == null) {
                pending?.takeIf { it.method == "image" }?.let {
                    it.imageTask?.cancel(true)
                    finish(it)
                }
                result.success(null)
                return@setMethodCallHandler
            }
            if (call.method != "camera" && call.method != "image") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val job = Job(call.method, result)
            if (pending != null) {
                job.log("busy")
                result.error("busy", null, null)
                return@setMethodCallHandler
            }
            pending = job
            job.log("start")
            try {
                when {
                    call.arguments != null -> finish(job, error = "invalid")
                    call.method == "image" -> {
                        val pick = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "image/*"
                            putExtra(Intent.EXTRA_LOCAL_ONLY, true)
                            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, false)
                        }
                        activity.startActivityForResult(pick, IMAGE)
                    }
                    !activity.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY) ->
                        finish(job, error = "unavailable")
                    activity.checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED ->
                        activity.requestPermissions(arrayOf(Manifest.permission.CAMERA), CAMERA_PERMISSION)
                    else -> openCamera(job)
                }
            } catch (e: Exception) {
                finish(job, error = "unavailable", cause = e)
            }
        }
    }

    fun detach() {
        channel.setMethodCallHandler(null)
        pending?.let { finish(it, error = "unavailable") }
        worker.shutdownNow()
    }

    private fun openCamera(job: Job) {
        try {
            val intent = Intent(activity, ReceiptQrActivity::class.java).putExtra(ReceiptQrActivity.JOB, job.started)
            activity.startActivityForResult(intent, CAMERA)
        } catch (e: Exception) {
            finish(job, error = "unavailable", cause = e)
        }
    }

    fun onPermissionResult(requestCode: Int, grants: IntArray): Boolean {
        if (requestCode != CAMERA_PERMISSION) return false
        val job = pending?.takeIf { it.method == "camera" } ?: return true
        when {
            grants.isEmpty() -> finish(job)
            grants.singleOrNull() == PackageManager.PERMISSION_GRANTED -> openCamera(job)
            else -> finish(job, error = "denied")
        }
        return true
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != CAMERA && requestCode != IMAGE) return false
        val job = pending ?: return true
        if ((requestCode == CAMERA) != (job.method == "camera")) return true
        if (resultCode == Activity.RESULT_CANCELED) {
            finish(job)
        } else if (requestCode == CAMERA) {
            when (resultCode) {
                Activity.RESULT_OK -> {
                    val text = data?.getStringExtra(ReceiptQrActivity.TEXT)
                    if (validText(text)) finish(job, text) else finish(job, error = "invalid")
                }
                ReceiptQrActivity.DENIED -> finish(job, error = "denied")
                ReceiptQrActivity.INVALID -> finish(job, error = "invalid")
                ReceiptQrActivity.TOTAL -> finish(
                    job,
                    total = ReceiptTotal(
                        data?.getStringExtra(ReceiptQrActivity.AMOUNT),
                        data?.getStringExtra(ReceiptQrActivity.DATE),
                    ),
                )
                else -> finish(job, error = "unavailable")
            }
        } else {
            try {
                val clip = data?.clipData
                val uri = data?.data ?: clip?.takeIf { it.itemCount == 1 }?.getItemAt(0)?.uri
                when {
                    resultCode != Activity.RESULT_OK -> finish(job, error = "read_failed")
                    (clip?.itemCount ?: 0) > 1 -> finish(job, error = "multiple")
                    uri == null || uri.scheme != ContentResolver.SCHEME_CONTENT ->
                        finish(job, error = "read_failed")
                    else -> readImage(job, uri)
                }
            } catch (e: Exception) {
                finish(job, error = "read_failed", cause = e)
            }
        }
        return true
    }

    private fun readImage(job: Job, uri: Uri) {
        val resolver = activity.applicationContext.contentResolver
        job.imageTask = worker.submit {
            try {
                val frame = ReceiptQrImage.read(resolver, uri)
                val scan = ReceiptQrReader.read(frame, photo = true)
                if (Thread.currentThread().isInterrupted) return@submit
                when (scan.kind) {
                    ReceiptQrReader.Kind.FISCAL -> main.post { finish(job, scan.text) }
                    ReceiptQrReader.Kind.MULTIPLE -> main.post { finish(job, error = "multiple") }
                    else -> {
                        val total = readReceiptTotal(activity.applicationContext, frame, "image", job.started)
                        main.post {
                            if (scan.kind == ReceiptQrReader.Kind.OTHER && total.amount == null) {
                                finish(job, error = "invalid")
                            } else {
                                finish(job, total = total)
                            }
                        }
                    }
                }
            } catch (e: ReceiptQrImage.Failure) {
                main.post { finish(job, error = e.code) }
            } catch (e: OutOfMemoryError) {
                main.post { finish(job, error = "too_large", cause = e) }
            } catch (e: Exception) {
                main.post { finish(job, error = "read_failed", cause = e) }
            }
        }
    }

    private fun finish(
        job: Job,
        text: String? = null,
        error: String? = null,
        cause: Throwable? = null,
        total: ReceiptTotal? = null,
    ) {
        if (pending !== job) return
        pending = null
        val outcome = when {
            error != null -> error
            text != null -> "success"
            total == null -> "cancel"
            total.amount == null -> "manual"
            else -> "total"
        }
        job.log(outcome, cause)
        if (error == null) job.result.success(total?.asMap() ?: text) else job.result.error(error, null, null)
    }
}
