package ru.milionchik.app.update

import android.content.Intent
import android.content.pm.PackageInstaller
import java.util.concurrent.ConcurrentHashMap

internal object InstallSessions {
    const val STATUS_ACTION = "ru.milionchik.app.update.INSTALL_STATUS"

    private val created: MutableSet<Int> = ConcurrentHashMap.newKeySet()
    private val confirmations = ConcurrentHashMap<Int, Intent>()

    fun created(sessionId: Int) {
        created.add(sessionId)
    }

    fun isOwn(sessionId: Int, installer: PackageInstaller): Boolean =
        created.contains(sessionId) || installer.mySessions.any { it.sessionId == sessionId }

    fun keepConfirmation(sessionId: Int, intent: Intent) {
        confirmations[sessionId] = intent
    }

    fun takeConfirmation(sessionId: Int): Intent? = confirmations.remove(sessionId)

    fun putBack(sessionId: Int, intent: Intent) {
        confirmations.putIfAbsent(sessionId, intent)
    }

    fun forget(sessionId: Int) {
        confirmations.remove(sessionId)
        created.remove(sessionId)
    }

    fun statusName(status: Int): String = when (status) {
        PackageInstaller.STATUS_PENDING_USER_ACTION -> "STATUS_PENDING_USER_ACTION"
        PackageInstaller.STATUS_SUCCESS -> "STATUS_SUCCESS"
        PackageInstaller.STATUS_FAILURE -> "STATUS_FAILURE"
        PackageInstaller.STATUS_FAILURE_BLOCKED -> "STATUS_FAILURE_BLOCKED"
        PackageInstaller.STATUS_FAILURE_ABORTED -> "STATUS_FAILURE_ABORTED"
        PackageInstaller.STATUS_FAILURE_INVALID -> "STATUS_FAILURE_INVALID"
        PackageInstaller.STATUS_FAILURE_CONFLICT -> "STATUS_FAILURE_CONFLICT"
        PackageInstaller.STATUS_FAILURE_STORAGE -> "STATUS_FAILURE_STORAGE"
        PackageInstaller.STATUS_FAILURE_INCOMPATIBLE -> "STATUS_FAILURE_INCOMPATIBLE"
        PackageInstaller.STATUS_FAILURE_TIMEOUT -> "STATUS_FAILURE_TIMEOUT"
        else -> "STATUS_$status"
    }
}
