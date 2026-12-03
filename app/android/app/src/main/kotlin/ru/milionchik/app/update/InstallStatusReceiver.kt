package ru.milionchik.app.update

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build

class InstallStatusReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val sessionId = intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1)
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, Int.MIN_VALUE)
        val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
        val name = InstallSessions.statusName(status)
        try {
            val installer = context.packageManager.packageInstaller
            if (intent.action != InstallSessions.STATUS_ACTION || sessionId < 0) {
                UpdateLog.warn("install status ignored: action=${intent.action} session=$sessionId status=$name")
                return
            }
            UpdateLog.info("install status session=$sessionId status=$name code=$status message=${message ?: "-"}")
            if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
                if (!InstallSessions.isOwn(sessionId, installer)) {
                    UpdateLog.warn("confirmation for a session not created by this app session=$sessionId → ignored")
                    return
                }
                val confirm = confirmationOf(intent)
                if (confirm == null) {
                    UpdateLog.warn("STATUS_PENDING_USER_ACTION without a confirmation intent session=$sessionId → nothing to show")
                } else {
                    InstallSessions.keepConfirmation(sessionId, confirm)
                    UpdateLog.debug { "confirmation kept session=$sessionId → shown by the activity when it is on screen" }
                }
            } else {
                InstallSessions.forget(sessionId)
            }
            val channel = UpdateChannel.current
            if (channel == null) {
                UpdateLog.warn("install status session=$sessionId status=$name arrived while the app screen is closed → not delivered to Dart, stale sessions are abandoned on the next start")
                return
            }
            channel.sendStatus(sessionId, status, name, message)
        } catch (e: Exception) {
            UpdateLog.error("install status handling failed session=$sessionId status=$name: ${UpdateLog.describe(e)}", e)
        }
    }

    private fun confirmationOf(intent: Intent): Intent? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(Intent.EXTRA_INTENT)
        }
}
