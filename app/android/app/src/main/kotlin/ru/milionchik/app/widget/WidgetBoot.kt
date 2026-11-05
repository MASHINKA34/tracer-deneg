package ru.milionchik.app.widget

import android.content.Context
import android.provider.Settings

internal object WidgetBoot {
    private const val PREFS = "milionchik.widget.boot"
    private const val BOOT_COUNT = "bootCount"

    fun firstUpdateSinceBoot(context: Context): Boolean {
        val current =
            try {
                Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT)
            } catch (e: Exception) {
                WidgetLog.warn(
                    "widget boot count unreadable: ${WidgetLog.describe(e)} → this system update is logged " +
                        "as reason=system",
                    e,
                )
                return false
            }
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val seen = prefs.getInt(BOOT_COUNT, NONE)
        if (seen == current) return false
        prefs.edit().putInt(BOOT_COUNT, current).apply()
        if (seen == NONE) {
            WidgetLog.debug { "widget boot count $current remembered: no earlier system update seen" }
            return false
        }
        WidgetLog.debug { "widget boot count $seen → $current: the first system update since the phone started" }
        return true
    }

    private const val NONE = -1
}
