package ru.milionchik.app.update

import android.app.Activity
import android.app.PendingIntent
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.security.MessageDigest
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

internal class UpdateChannel(
    private val activity: Activity,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {
    companion object {
        const val NAME = "ru.milionchik.app/update"
        private const val SESSION_FILE = "milionchik.apk"
        private const val BUFFER = 1 shl 16

        @Volatile
        var current: UpdateChannel? = null
            private set

        private val worker: ExecutorService = Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "milionchik-update").apply { isDaemon = true }
        }
        private val main = Handler(Looper.getMainLooper())
    }

    private val context = activity.applicationContext
    private val channel = MethodChannel(messenger, NAME)

    @Volatile
    var resumed = false

    fun attach() {
        channel.setMethodCallHandler(this)
        current = this
        UpdateLog.debug { "update channel attached sdk=${Build.VERSION.SDK_INT}" }
    }

    fun detach() {
        channel.setMethodCallHandler(null)
        if (current === this) current = null
        UpdateLog.debug { "update channel detached" }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "canRequestInstalls" -> canRequestInstalls(result)
            "openInstallSettings" -> openInstallSettings(result)
            "inspectApk" -> inspectApk(call.argument<String>("path"), result)
            "install" -> install(call.argument<String>("path"), result)
            "confirmInstall" -> confirmInstall(call.argument<Int>("sessionId"), result)
            "abandonStaleSessions" -> abandonStaleSessions(result)
            else -> {
                UpdateLog.warn("unknown update channel method ${call.method} → not implemented")
                result.notImplemented()
            }
        }
    }

    fun sendStatus(sessionId: Int, status: Int, name: String, message: String?) {
        UpdateLog.debug { "install status → Dart session=$sessionId status=$name" }
        channel.invokeMethod(
            "onInstallStatus",
            mapOf(
                "sessionId" to sessionId,
                "status" to name,
                "code" to status,
                "message" to message,
            ),
        )
    }

    private fun canRequestInstalls(result: MethodChannel.Result) {
        try {
            val allowed = context.packageManager.canRequestPackageInstalls()
            UpdateLog.debug { "canRequestPackageInstalls=$allowed" }
            result.success(allowed)
        } catch (e: Exception) {
            UpdateLog.error("canRequestPackageInstalls failed: ${UpdateLog.describe(e)}", e)
            result.error("permission_check_failed", UpdateLog.describe(e), null)
        }
    }

    private fun openInstallSettings(result: MethodChannel.Result) {
        val intent = Intent(
            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
            Uri.parse("package:${context.packageName}"),
        )
        try {
            activity.startActivity(intent)
            UpdateLog.info("install sources settings opened for ${context.packageName}")
            result.success(true)
        } catch (e: ActivityNotFoundException) {
            UpdateLog.warn("no settings screen for install sources on this phone: ${UpdateLog.describe(e)} → false", e)
            result.success(false)
        } catch (e: Exception) {
            UpdateLog.error("install sources settings not opened: ${UpdateLog.describe(e)}", e)
            result.success(false)
        }
    }

    private fun inspectApk(path: String?, result: MethodChannel.Result) {
        if (path == null) {
            UpdateLog.warn("inspectApk without a path → bad_args")
            result.error("bad_args", "path is required", null)
            return
        }
        worker.execute {
            val started = SystemClock.elapsedRealtime()
            try {
                val file = File(path)
                val size = file.length()
                val digest = MessageDigest.getInstance("SHA-256")
                FileInputStream(file).use { input ->
                    val buffer = ByteArray(BUFFER)
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        digest.update(buffer, 0, read)
                    }
                }
                val sha256 = digest.digest().joinToString("") { "%02x".format(it) }
                val manager = context.packageManager
                val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    manager.getPackageArchiveInfo(path, PackageManager.PackageInfoFlags.of(0))
                } else {
                    manager.getPackageArchiveInfo(path, 0)
                }
                val elapsed = SystemClock.elapsedRealtime() - started
                UpdateLog.info(
                    "inspectApk size=$size sha256=${sha256.take(8)}… package=${info?.packageName ?: "unreadable"} " +
                        "versionCode=${info?.longVersionCode ?: "-"} in ${elapsed}ms",
                )
                val answer = mapOf(
                    "size" to size,
                    "sha256" to sha256,
                    "packageName" to info?.packageName,
                    "versionCode" to info?.longVersionCode,
                    "ownPackageName" to context.packageName,
                )
                main.post { result.success(answer) }
            } catch (e: Exception) {
                val elapsed = SystemClock.elapsedRealtime() - started
                UpdateLog.error("inspectApk failed path=$path after ${elapsed}ms: ${UpdateLog.describe(e)}", e)
                main.post { result.error("inspect_failed", UpdateLog.describe(e), null) }
            }
        }
    }

    private fun install(path: String?, result: MethodChannel.Result) {
        if (path == null) {
            UpdateLog.warn("install without a path → bad_args")
            result.error("bad_args", "path is required", null)
            return
        }
        worker.execute {
            val started = SystemClock.elapsedRealtime()
            val installer = context.packageManager.packageInstaller
            var sessionId = -1
            try {
                val file = File(path)
                val size = file.length()
                val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
                    setAppPackageName(context.packageName)
                    setSize(size)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        setPackageSource(PackageInstaller.PACKAGE_SOURCE_DOWNLOADED_FILE)
                    }
                }
                sessionId = installer.createSession(params)
                InstallSessions.created(sessionId)
                UpdateLog.info("session $sessionId created size=$size package=${context.packageName}")
                installer.openSession(sessionId).use { session ->
                    val writeStarted = SystemClock.elapsedRealtime()
                    session.openWrite(SESSION_FILE, 0, size).use { out ->
                        FileInputStream(file).use { input -> input.copyTo(out, BUFFER) }
                        session.fsync(out)
                    }
                    UpdateLog.info("session $sessionId written $size bytes in ${SystemClock.elapsedRealtime() - writeStarted}ms")
                    session.commit(statusSender(sessionId))
                }
                UpdateLog.info("session $sessionId committed in ${SystemClock.elapsedRealtime() - started}ms → waiting for the status")
                main.post { result.success(sessionId) }
            } catch (e: Exception) {
                val code = if (isNoSpace(e)) "storage" else "install_failed"
                UpdateLog.error(
                    "install session ${if (sessionId < 0) "not created" else sessionId} failed after " +
                        "${SystemClock.elapsedRealtime() - started}ms code=$code: ${UpdateLog.describe(e)}",
                    e,
                )
                if (sessionId >= 0) abandon(installer, sessionId, "write or commit failed")
                main.post { result.error(code, UpdateLog.describe(e), null) }
            }
        }
    }

    private fun confirmInstall(sessionId: Int?, result: MethodChannel.Result) {
        if (sessionId == null) {
            UpdateLog.warn("confirmInstall without a session id → bad_args")
            result.error("bad_args", "sessionId is required", null)
            return
        }
        val intent = InstallSessions.takeConfirmation(sessionId)
        if (intent == null) {
            UpdateLog.warn("confirmInstall session=$sessionId: no confirmation from Android yet → false")
            result.success(false)
            return
        }
        if (!resumed) {
            InstallSessions.putBack(sessionId, intent)
            UpdateLog.info("confirmInstall session=$sessionId while the activity is not on screen → kept, false")
            result.success(false)
            return
        }
        try {
            activity.startActivity(intent)
            UpdateLog.info("confirmation activity started session=$sessionId")
            result.success(true)
        } catch (e: Exception) {
            InstallSessions.putBack(sessionId, intent)
            UpdateLog.error("install confirmation not shown session=$sessionId: ${UpdateLog.describe(e)}", e)
            result.success(false)
        }
    }

    private fun abandonStaleSessions(result: MethodChannel.Result) {
        val started = SystemClock.elapsedRealtime()
        try {
            val installer = context.packageManager.packageInstaller
            val sessions = installer.mySessions
            var abandoned = 0
            for (session in sessions) {
                if (abandon(installer, session.sessionId, "left from an earlier run")) abandoned++
            }
            UpdateLog.info(
                "stale install sessions found=${sessions.size} abandoned=$abandoned in ${SystemClock.elapsedRealtime() - started}ms",
            )
            result.success(abandoned)
        } catch (e: Exception) {
            UpdateLog.error("stale install sessions not abandoned: ${UpdateLog.describe(e)}", e)
            result.error("abandon_failed", UpdateLog.describe(e), null)
        }
    }

    private fun abandon(installer: PackageInstaller, sessionId: Int, reason: String): Boolean =
        try {
            installer.abandonSession(sessionId)
            InstallSessions.forget(sessionId)
            UpdateLog.info("session $sessionId abandoned: $reason")
            true
        } catch (e: Exception) {
            UpdateLog.warn("session $sessionId not abandoned ($reason): ${UpdateLog.describe(e)}", e)
            false
        }

    private fun statusSender(sessionId: Int): android.content.IntentSender {
        val intent = Intent(context, InstallStatusReceiver::class.java)
            .setAction(InstallSessions.STATUS_ACTION)
            .setPackage(context.packageName)
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        return PendingIntent.getBroadcast(context, sessionId, intent, flags).intentSender
    }

    private fun isNoSpace(error: Throwable): Boolean {
        var current: Throwable? = error
        while (current != null) {
            val text = current.message ?: ""
            if (current is IOException && (text.contains("ENOSPC") || text.contains("No space left"))) return true
            current = current.cause
        }
        return false
    }
}
