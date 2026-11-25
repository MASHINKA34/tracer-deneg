package ru.milionchik.app.widget

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Parcel
import android.util.SizeF
import android.view.View
import android.widget.RemoteViews
import java.util.Locale
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import ru.milionchik.app.MainActivity
import ru.milionchik.app.R

internal const val MONTH_LINK = "milionchik://month"
internal const val ADD_LINK = "milionchik://add"

internal enum class WidgetLayout(val key: String) {
    NARROW("narrow"),
    NARROW_TALL("narrow-tall"),
    ROW("row"),
    TALL("tall"),
    ;

    companion object {
        const val NARROW_BELOW_WIDTH_DP = 160f
        const val NARROW_TALL_FROM_HEIGHT_DP = 110f
        const val ROW_FROM_HEIGHT_DP = 70f
        const val TALL_FROM_HEIGHT_DP = 110f
        const val TODAY_IN_ROW_FROM_WIDTH_DP = 220f

        fun of(size: SizeF): WidgetLayout =
            when {
                size.width < NARROW_BELOW_WIDTH_DP && size.height >= NARROW_TALL_FROM_HEIGHT_DP -> NARROW_TALL
                size.width < NARROW_BELOW_WIDTH_DP || size.height < ROW_FROM_HEIGHT_DP -> NARROW
                size.height < TALL_FROM_HEIGHT_DP -> ROW
                else -> TALL
            }
    }
}

internal enum class WidgetColors(val key: String) {
    FORCED("forced"),
    SET_COLOR_INT("setColorInt"),
    TWO_LAYERS("two layers"),
    ;

    companion object {
        fun of(theme: WidgetTheme, api: Int): WidgetColors =
            when {
                theme != WidgetTheme.SYSTEM -> FORCED
                api >= Build.VERSION_CODES.S -> SET_COLOR_INT
                else -> TWO_LAYERS
            }

        fun of(data: WidgetData): WidgetColors =
            of(
                when (data) {
                    is WidgetData.Month -> data.theme
                    is WidgetData.SignedOut -> data.theme
                    WidgetData.Missing -> WidgetTheme.SYSTEM
                },
                Build.VERSION.SDK_INT,
            )
    }
}

internal class SizeDrawing(
    val size: SizeF,
    val layout: WidgetLayout,
    val scale: Float,
    val hidden: List<String>,
)

internal class WidgetDrawing(
    val views: RemoteViews,
    val drawn: List<SizeDrawing>,
    val night: Boolean,
    val missingFonts: Set<String>,
) {
    val sizes: List<SizeF>
        get() = drawn.map { it.size }
}

internal object WidgetSizes {
    val fallback = SizeF(242f, 80f)

    fun of(manager: AppWidgetManager, id: Int): List<SizeF> {
        val options = manager.getAppWidgetOptions(id) ?: return emptyList()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val exact = exactSizes(options)
            if (!exact.isNullOrEmpty()) return exact.distinct()
        }
        val minWidth = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0)
        val maxWidth = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, 0)
        val minHeight = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 0)
        val maxHeight = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 0)
        if (minWidth <= 0 || maxWidth <= 0 || minHeight <= 0 || maxHeight <= 0) return emptyList()
        val portrait = SizeF(minWidth.toFloat(), maxHeight.toFloat())
        val landscape = SizeF(maxWidth.toFloat(), minHeight.toFloat())
        return if (portrait == landscape) listOf(portrait) else listOf(portrait, landscape)
    }

    fun describe(sizes: List<SizeF>): String =
        sizes.joinToString(",") { "${it.width.toInt()}x${it.height.toInt()}dp" }

    fun describeOptions(options: Bundle?): String {
        if (options == null) return "none"
        val parts =
            mutableListOf(
                "minWidth=${options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0)}dp",
                "maxWidth=${options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, 0)}dp",
                "minHeight=${options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 0)}dp",
                "maxHeight=${options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 0)}dp",
            )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val exact = exactSizes(options)
            parts.add("sizes=${if (exact.isNullOrEmpty()) "none" else describe(exact)}")
        }
        return parts.joinToString(" ")
    }

    private fun exactSizes(options: Bundle): List<SizeF>? {
        @Suppress("DEPRECATION")
        return options.getParcelableArrayList<SizeF>(AppWidgetManager.OPTION_APPWIDGET_SIZES)
    }
}

internal class MonthWidgetViews(private val context: Context) {
    private val resources = context.resources
    private val text = WidgetText(context)
    private val night =
        (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES

    private class Frame(
        val layoutRes: Int,
        val start: Int,
        val top: Int,
        val end: Int,
        val bottom: Int,
        val add: Int,
        val addGap: Int,
    )

    private class Fit(val scale: Float, val hidden: List<String>)

    private class Built(val views: RemoteViews, val drawing: SizeDrawing)

    private class LayerTint(val id: Int, val light: Int, val dark: Int)

    private val layerTints = mutableListOf<LayerTint>()

    fun draw(data: WidgetData, sizes: List<SizeF>): WidgetDrawing {
        val drawn = sizes.ifEmpty { listOf(WidgetSizes.fallback) }
        val colors = WidgetColors.of(data)
        val bySize =
            drawn.map { size -> if (colors == WidgetColors.TWO_LAYERS) layered(data, size) else build(data, size) }
        val views =
            when {
                bySize.size == 1 -> bySize[0].views
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.S ->
                    RemoteViews(bySize.associate { it.drawing.size to it.views })
                else -> RemoteViews(bySize[1].views, bySize[0].views)
            }
        WidgetLog.debug {
            "widget colors mode=${colors.key} api=${Build.VERSION.SDK_INT} " +
                "sizes=${WidgetSizes.describe(drawn)} parcel=${parcelBytes(views)}B"
        }
        return WidgetDrawing(views, bySize.map { it.drawing }, night, text.missing)
    }

    private fun build(data: WidgetData, size: SizeF): Built {
        val layout = WidgetLayout.of(size)
        return when (data) {
            is WidgetData.Month ->
                month(data, size, layout)
                    ?: run {
                        WidgetLog.debug {
                            "widget layout row at ${WidgetSizes.describe(listOf(size))}: month above the total " +
                                "does not fit the height → narrow"
                        }
                        month(data, size, WidgetLayout.NARROW)!!
                    }
            is WidgetData.SignedOut ->
                signedOut(size, layout) { views, id, surface ->
                    tint(views, id, data.theme, data.light, data.dark) {
                        if (surface) it.background else it.textPrimary
                    }
                }
            WidgetData.Missing ->
                signedOut(size, layout) { views, id, surface ->
                    fallbackTint(
                        views,
                        id,
                        if (surface) R.color.widget_fallback_surface else R.color.widget_fallback_text,
                    )
                }
        }
    }

    private fun layered(data: WidgetData, size: SizeF): Built {
        layerTints.clear()
        val light = build(data, size)
        val dark = RemoteViews(light.views)
        for (tint in layerTints) {
            light.views.setInt(tint.id, COLOR_FILTER, tint.light)
            dark.setInt(tint.id, COLOR_FILTER, tint.dark)
        }
        val layers = RemoteViews(context.packageName, R.layout.widget_month_layers)
        layers.addView(R.id.widget_light_layer, light.views)
        layers.addView(R.id.widget_dark_layer, dark)
        val views = RemoteViews(context.packageName, R.layout.widget_month_themed)
        views.removeAllViews(R.id.widget_themed)
        views.addView(R.id.widget_themed, layers)
        return Built(views, light.drawing)
    }

    private fun parcelBytes(views: RemoteViews): Int {
        val parcel = Parcel.obtain()
        return try {
            views.writeToParcel(parcel, 0)
            parcel.dataSize()
        } finally {
            parcel.recycle()
        }
    }

    private fun frame(layout: WidgetLayout): Frame =
        when (layout) {
            WidgetLayout.NARROW ->
                Frame(
                    R.layout.widget_month_narrow,
                    R.dimen.widget_narrow_padding_start,
                    R.dimen.widget_narrow_padding_vertical,
                    R.dimen.widget_narrow_padding_end,
                    R.dimen.widget_narrow_padding_vertical,
                    R.dimen.widget_compact_add_size,
                    R.dimen.widget_narrow_add_gap,
                )
            WidgetLayout.NARROW_TALL ->
                Frame(
                    R.layout.widget_month_narrow_tall,
                    R.dimen.widget_narrow_tall_padding_start,
                    R.dimen.widget_narrow_tall_padding_top,
                    R.dimen.widget_narrow_tall_padding_end,
                    R.dimen.widget_narrow_tall_padding_bottom,
                    R.dimen.widget_add_size,
                    R.dimen.widget_narrow_add_gap,
                )
            WidgetLayout.ROW ->
                Frame(
                    R.layout.widget_month_row,
                    R.dimen.widget_row_padding_start,
                    R.dimen.widget_row_padding_vertical,
                    R.dimen.widget_row_padding_end,
                    R.dimen.widget_row_padding_vertical,
                    R.dimen.widget_compact_add_size,
                    R.dimen.widget_add_gap,
                )
            WidgetLayout.TALL ->
                Frame(
                    R.layout.widget_month,
                    R.dimen.widget_padding_start,
                    R.dimen.widget_padding_top,
                    R.dimen.widget_padding_end,
                    R.dimen.widget_padding_bottom,
                    R.dimen.widget_add_size,
                    R.dimen.widget_add_gap,
                )
        }

    private fun month(data: WidgetData.Month, size: SizeF, layout: WidgetLayout): Built? {
        val frame = frame(layout)
        val views = RemoteViews(context.packageName, frame.layoutRes)
        val density = resources.displayMetrics.density
        val widthPx = size.width * density
        val heightPx = size.height * density
        var top = px(frame.top)
        var bottom = px(frame.bottom)
        val add = px(frame.add)
        if (heightPx - top - bottom < add) {
            val vertical = max(0f, (heightPx - add) / 2f)
            top = min(top, vertical)
            bottom = min(bottom, vertical)
        }
        views.setViewPadding(
            R.id.widget_month_content,
            px(frame.start).roundToInt(),
            top.roundToInt(),
            px(frame.end).roundToInt(),
            bottom.roundToInt(),
        )
        val inner = (widthPx - px(frame.start) - px(frame.end)).coerceAtLeast(1f)
        val width = (widthPx - px(frame.start) - px(frame.end) - px(frame.addGap) - add).coerceAtLeast(1f)
        val height = (heightPx - top - bottom).coerceAtLeast(1f)

        val fit =
            when (layout) {
                WidgetLayout.NARROW -> narrow(views, data, width, height, size)
                WidgetLayout.NARROW_TALL -> narrowTall(views, data, inner, height, size)
                WidgetLayout.ROW -> row(views, data, width, height, size.width) ?: return null
                WidgetLayout.TALL -> tall(views, data, width, height)
            }

        views.setOnClickPendingIntent(R.id.widget_root, link(MONTH_LINK, 0))
        views.setViewVisibility(R.id.widget_month_content, View.VISIBLE)
        views.setViewVisibility(R.id.widget_sign_in_content, View.GONE)
        views.setContentDescription(R.id.widget_root, data.label)
        views.setContentDescription(R.id.widget_add, data.addLabel)
        views.setOnClickPendingIntent(R.id.widget_add, link(ADD_LINK, 1))

        tint(views, R.id.widget_card, data.theme, data.light, data.dark) { it.background }
        if (layout != WidgetLayout.NARROW) {
            tint(views, R.id.widget_month, data.theme, data.light, data.dark) { it.onSoft }
            tint(views, R.id.widget_today, data.theme, data.light, data.dark) { it.textSecondary }
        }
        if (layout == WidgetLayout.NARROW_TALL) {
            tint(views, R.id.widget_today_label, data.theme, data.light, data.dark) { it.textSecondary }
            tint(views, R.id.widget_today_amount, data.theme, data.light, data.dark) { it.textSecondary }
        }
        tint(views, R.id.widget_total, data.theme, data.light, data.dark) { it.textPrimary }
        tint(views, R.id.widget_add_circle, data.theme, data.light, data.dark) { it.accent }
        tint(views, R.id.widget_add_icon, data.theme, data.light, data.dark) { it.onAccent }
        return Built(views, SizeDrawing(size, layout, fit.scale, fit.hidden))
    }

    private fun narrow(
        views: RemoteViews,
        data: WidgetData.Month,
        width: Float,
        height: Float,
        size: SizeF,
    ): Fit {
        val gap = px(R.dimen.widget_month_gap)
        val emojiEm = text.emWidth(WidgetStyles.emoji, 1f)
        val totalWidth = text.width(data.total, WidgetStyles.displayM, 1f)
        val heightScale = height / text.lineHeightPx(WidgetStyles.displayM, 1f)
        val emojiOwn = min(1f, height / text.lineHeightPx(WidgetStyles.emoji, 1f)).coerceAtLeast(MIN_SCALE)
        val own = minOf(1f, widthScale(data.total, WidgetStyles.displayM, width - emojiEm * emojiOwn - gap), heightScale)
        val totalMin = min(MIN_SCALE, heightScale)
        val emojiLeft = min(emojiOwn, max(0f, width - gap - 1f - totalWidth * totalMin) / emojiEm)
        val together = minOf(1f, max(0f, width - gap - 1f) / (emojiEm + totalWidth), heightScale)
        val scale =
            when {
                own >= MIN_SCALE -> own
                emojiLeft >= MIN_SCALE -> totalMin
                else -> together
            }
        val emojiScale =
            when {
                own >= MIN_SCALE -> emojiOwn
                emojiLeft >= MIN_SCALE -> emojiLeft
                else -> together
            }
        WidgetLog.debug {
            val density = resources.displayMetrics.density
            "widget layout narrow at ${WidgetSizes.describe(listOf(size))}: room ${dp(width, density)}dp for " +
                "emoji ${dp(emojiEm, density)}dp + gap ${dp(gap, density)}dp + total ${dp(totalWidth, density)}dp " +
                "at scale 1, height allows ${ratio(heightScale)}; month and «Сегодня» are not part of this layout → " +
                when {
                    own >= MIN_SCALE -> "total ${ratio(own)} next to the emoji at ${ratio(emojiOwn)}"
                    emojiLeft >= MIN_SCALE ->
                        "total would be ${ratio(own)} < MIN_SCALE ${ratio(MIN_SCALE)} next to the emoji at " +
                            "${ratio(emojiOwn)} → total shrinks first to ${ratio(scale)}, the emoji takes the rest " +
                            "at ${ratio(emojiScale)} (${dp(emojiEm * emojiScale, density)}dp)"
                    else ->
                        "total at ${ratio(totalMin)} leaves the emoji only ${ratio(emojiLeft)} < MIN_SCALE " +
                            "${ratio(MIN_SCALE)}, together they fit only at ${ratio(together)} → emoji and total " +
                            "drawn below MIN_SCALE so nothing is clipped"
                }
        }
        views.setImageViewBitmap(R.id.widget_emoji, text.emoji(data.emoji, WidgetStyles.emoji, emojiScale).bitmap)
        views.setImageViewBitmap(R.id.widget_total, text.line(data.total, WidgetStyles.displayM, scale).bitmap)
        return Fit(scale, listOf("month", "today"))
    }

    private fun narrowTall(
        views: RemoteViews,
        data: WidgetData.Month,
        width: Float,
        height: Float,
        size: SizeF,
    ): Fit {
        val addLarge = px(R.dimen.widget_add_size)
        val addCompact = px(R.dimen.widget_compact_add_size)
        val addGap = px(R.dimen.widget_narrow_add_gap)
        val monthGap = px(R.dimen.widget_month_gap)
        val gap = px(R.dimen.widget_column_gap)
        val todayLines = listOfNotNull(data.todayLabel, data.todayAmount).takeIf { it.size == 2 } ?: listOf(data.today)
        val twoLines = todayLines.size == 2
        val headingLine = text.lineHeightPx(WidgetStyles.labelM, 1f)
        val totalLine = text.lineHeightPx(WidgetStyles.displayM, 1f)
        val todayLine = text.lineHeightPx(WidgetStyles.caption, 1f) * todayLines.size
        val headingWidth = text.emWidth(WidgetStyles.emoji, 1f) + text.width(data.month, WidgetStyles.labelM, 1f)
        val totalWidth = text.width(data.total, WidgetStyles.displayM, 1f)
        val todayWidths = todayLines.map { text.width(it, WidgetStyles.caption, 1f) }
        val fontGrowth =
            text.sizePx(WidgetStyles.caption) / (WidgetStyles.caption.sizeSp * resources.displayMetrics.density)
        val labelWidth = todayWidths.first() / max(1f, fontGrowth)

        fun todayRoom(add: Float) = max(0f, width - add - addGap - 1f)

        fun todayOwn(add: Float) = min(1f, todayRoom(add) / todayWidths.max().coerceAtLeast(1f))

        val headingOwn = min(1f, max(0f, width - monthGap - 1f) / headingWidth)
        val totalWidthScale = widthScale(data.total, WidgetStyles.displayM, width)
        val totalOwn = min(1f, totalWidthScale)
        var heading = headingOwn >= MIN_SCALE
        var today = todayOwn(addCompact) >= MIN_SCALE

        fun shrunk(own: Float, squeeze: Float) = max(own * squeeze, min(own, MIN_SCALE))

        fun bottomRow(add: Float, squeeze: Float) =
            if (today) max(add, todayLine * shrunk(todayOwn(add), squeeze)) else add

        fun need(add: Float, squeeze: Float) =
            (if (heading) headingLine * shrunk(headingOwn, squeeze) + gap else 0f) +
                totalLine * shrunk(totalOwn, squeeze) + gap + bottomRow(add, squeeze)

        fun narrowForLarge() = today && (labelWidth > todayRoom(addLarge) || todayOwn(addLarge) < MIN_SCALE)

        fun addSize() = if (narrowForLarge() || need(addLarge, 1f) > height) addCompact else addLarge

        fun squeezed(add: Float): Float {
            var squeeze = 1f
            while (squeeze > MIN_SCALE && need(add, squeeze) > height) squeeze = max(MIN_SCALE, squeeze - SCALE_STEP)
            return squeeze
        }

        var add = addSize()
        var squeeze = squeezed(add)
        while (need(add, squeeze) > height && (today || heading)) {
            if (today) today = false else heading = false
            add = addSize()
            squeeze = squeezed(add)
        }
        val hidden = listOfNotNull("today".takeUnless { today }, "month".takeUnless { heading })

        val headingScale = shrunk(headingOwn, squeeze)
        val todayScale = shrunk(todayOwn(add), squeeze)
        val fixed = (if (heading) headingLine * headingScale + gap else 0f) + gap + bottomRow(add, squeeze)
        val scale =
            minOf(MAX_GROWTH, totalWidthScale, (height - fixed) / totalLine).coerceAtLeast(min(totalOwn, MIN_SCALE))
        val left = max(0f, height - fixed - totalLine * scale)
        val headingGap = if (heading) min(px(R.dimen.widget_gap_max), gap + left) else 0f
        val todayLift = max(0f, (add - todayLine * todayScale) / 2f)

        WidgetLog.debug {
            val density = resources.displayMetrics.density
            val lines = if (twoLines) "two lines" else "one line, no todayLabel and todayAmount in the saved data"
            val compactBecause =
                when {
                    add == addLarge -> ""
                    narrowForLarge() ->
                        " (next to ${dp(addLarge, density)}dp only ${dp(todayRoom(addLarge), density)}dp is left for " +
                            "${dp(labelWidth, density)}dp of «Сегодня»)"
                    else ->
                        " (with ${dp(addLarge, density)}dp the height is ${dp(need(addLarge, 1f), density)}dp at scale 1)"
                }
            "widget layout narrow-tall at ${WidgetSizes.describe(listOf(size))}: room ${dp(width, density)}x" +
                "${dp(height, density)}dp for emoji and month ${dp(headingWidth, density)}dp + gap " +
                "${dp(monthGap, density)}dp, total ${dp(totalWidth, density)}dp, «Сегодня» " +
                "${todayWidths.joinToString("/") { dp(it, density) }}dp at scale 1 ($lines); add ${dp(add, density)}dp" +
                "$compactBecause, squeeze ${ratio(squeeze)} to fit the height → month " +
                "${if (heading) ratio(headingScale) else "hidden"}, total ${ratio(scale)}, «Сегодня» " +
                "${if (today) ratio(todayScale) else "hidden"}, MIN_SCALE ${ratio(MIN_SCALE)}, hidden " +
                hidden.ifEmpty { listOf("none") }.joinToString(",")
        }

        if (heading) setHeading(views, data, headingScale)
        views.setViewVisibility(R.id.widget_heading, if (heading) View.VISIBLE else View.GONE)
        views.setImageViewBitmap(R.id.widget_total, text.line(data.total, WidgetStyles.displayM, scale).bitmap)
        views.setViewPadding(R.id.widget_total, 0, headingGap.roundToInt(), 0, 0)
        if (today) {
            val ids = if (twoLines) listOf(R.id.widget_today_label, R.id.widget_today_amount) else listOf(R.id.widget_today)
            ids.zip(todayLines).forEach { (id, line) ->
                views.setImageViewBitmap(id, text.line(line, WidgetStyles.caption, todayScale).bitmap)
            }
            views.setViewPadding(ids.last(), 0, 0, 0, todayLift.roundToInt())
        }
        views.setViewVisibility(R.id.widget_today, if (today && !twoLines) View.VISIBLE else View.GONE)
        views.setViewVisibility(R.id.widget_today_label, if (today && twoLines) View.VISIBLE else View.GONE)
        views.setViewVisibility(R.id.widget_today_amount, if (today && twoLines) View.VISIBLE else View.GONE)
        val addInset = (addLarge - add).roundToInt()
        val iconInset =
            if (add == addLarge) {
                0
            } else {
                ((px(R.dimen.widget_add_icon_size) - px(R.dimen.widget_compact_add_icon_size)) / 2f).roundToInt()
            }
        views.setViewPadding(R.id.widget_add, addInset, addInset, 0, 0)
        views.setViewPadding(R.id.widget_add_icon, iconInset, iconInset, iconInset, iconInset)
        return Fit(scale, hidden)
    }

    private fun dp(px: Float, density: Float): String = "%.1f".format(Locale.ROOT, px / density)

    private fun ratio(value: Float): String = "%.2f".format(Locale.ROOT, value)

    private fun row(
        views: RemoteViews,
        data: WidgetData.Month,
        width: Float,
        height: Float,
        widthDp: Float,
    ): Fit? {
        val headingScale = headingScale(data, width)
        val scale = min(1f, widthScale(data.total, WidgetStyles.displayM, width)).coerceAtLeast(MIN_SCALE)
        val gap = px(R.dimen.widget_column_gap)
        val need =
            text.lineHeightPx(WidgetStyles.labelM, headingScale) + gap +
                text.lineHeightPx(WidgetStyles.displayM, scale)
        if (need > height) return null

        val todayGap = px(R.dimen.widget_today_gap)
        val today =
            widthDp >= WidgetLayout.TODAY_IN_ROW_FROM_WIDTH_DP &&
                text.width(data.total, WidgetStyles.displayM, scale) + todayGap +
                text.width(data.today, WidgetStyles.caption, 1f) <= width

        setHeading(views, data, headingScale)
        views.setViewVisibility(R.id.widget_heading, View.VISIBLE)
        views.setImageViewBitmap(R.id.widget_total, text.line(data.total, WidgetStyles.displayM, scale).bitmap)
        views.setViewPadding(R.id.widget_total, 0, gap.roundToInt(), 0, 0)
        if (today) {
            val lift = text.belowBaselinePx(WidgetStyles.displayM, scale) - text.belowBaselinePx(WidgetStyles.caption, 1f)
            views.setImageViewBitmap(R.id.widget_today, text.line(data.today, WidgetStyles.caption, 1f).bitmap)
            views.setViewPadding(R.id.widget_today, 0, 0, 0, max(0f, lift).roundToInt())
        }
        views.setViewVisibility(R.id.widget_today, if (today) View.VISIBLE else View.GONE)
        return Fit(scale, if (today) emptyList() else listOf("today"))
    }

    private fun tall(views: RemoteViews, data: WidgetData.Month, width: Float, height: Float): Fit {
        val hidden = mutableListOf<String>()
        val headingScale = headingScale(data, width)
        val todayScale = min(1f, widthScale(data.today, WidgetStyles.caption, width)).coerceAtLeast(MIN_SCALE)
        val totalWidthScale = widthScale(data.total, WidgetStyles.displayM, width)
        val totalLine = text.lineHeightPx(WidgetStyles.displayM, 1f)
        val headingHeight = text.lineHeightPx(WidgetStyles.labelM, headingScale)
        val todayHeight = text.lineHeightPx(WidgetStyles.caption, todayScale)
        var headingGap = px(R.dimen.widget_column_gap)
        var todayGap = px(R.dimen.widget_total_gap)
        var heading = true
        var today = true
        fun fixed() =
            (if (heading) headingHeight + headingGap else 0f) + (if (today) todayGap + todayHeight else 0f)

        val natural = min(1f, totalWidthScale)
        if (fixed() + totalLine * natural > height) {
            today = false
            hidden.add("today")
        }
        if (fixed() + totalLine * natural > height) {
            heading = false
            hidden.add("month")
        }
        val scale = minOf(MAX_GROWTH, totalWidthScale, (height - fixed()) / totalLine).coerceAtLeast(MIN_SCALE)

        var left = height - fixed() - totalLine * scale
        val maxGap = px(R.dimen.widget_gap_max)
        val gaps = (if (heading) 1 else 0) + (if (today) 1 else 0)
        if (left > 0f && heading) {
            val grown = min(maxGap, headingGap + left / gaps)
            left -= grown - headingGap
            headingGap = grown
        }
        if (left > 0f && today) {
            val grown = min(maxGap, todayGap + left)
            left -= grown - todayGap
            todayGap = grown
        }

        if (heading) setHeading(views, data, headingScale)
        views.setViewVisibility(R.id.widget_heading, if (heading) View.VISIBLE else View.GONE)
        views.setImageViewBitmap(R.id.widget_total, text.line(data.total, WidgetStyles.displayM, scale).bitmap)
        views.setViewPadding(R.id.widget_total, 0, if (heading) headingGap.roundToInt() else 0, 0, 0)
        if (today) {
            views.setImageViewBitmap(R.id.widget_today, text.line(data.today, WidgetStyles.caption, todayScale).bitmap)
            views.setViewPadding(R.id.widget_today, 0, todayGap.roundToInt(), 0, 0)
        }
        views.setViewVisibility(R.id.widget_today, if (today) View.VISIBLE else View.GONE)
        return Fit(scale, hidden)
    }

    private fun setHeading(views: RemoteViews, data: WidgetData.Month, scale: Float) {
        views.setImageViewBitmap(R.id.widget_emoji, text.emoji(data.emoji, WidgetStyles.emoji, scale).bitmap)
        views.setImageViewBitmap(R.id.widget_month, text.line(data.month, WidgetStyles.labelM, scale).bitmap)
    }

    private fun headingScale(data: WidgetData.Month, width: Float): Float {
        val monthGap = px(R.dimen.widget_month_gap)
        val rowWidth =
            text.emWidth(WidgetStyles.emoji, 1f) + monthGap + text.width(data.month, WidgetStyles.labelM, 1f)
        if (rowWidth <= width) return 1f
        return ((width - monthGap - 1f) / (rowWidth - monthGap)).coerceAtLeast(MIN_SCALE)
    }

    private fun signedOut(
        size: SizeF,
        layout: WidgetLayout,
        colors: (RemoteViews, Int, Boolean) -> Unit,
    ): Built {
        val frame = frame(layout)
        val views = RemoteViews(context.packageName, frame.layoutRes)
        views.setOnClickPendingIntent(R.id.widget_root, link(MONTH_LINK, 0))
        views.setViewVisibility(R.id.widget_month_content, View.GONE)
        views.setViewVisibility(R.id.widget_sign_in_content, View.VISIBLE)
        val label = resources.getString(R.string.widget_sign_in)
        views.setContentDescription(R.id.widget_root, label)

        val density = resources.displayMetrics.density
        val width = (size.width * density - px(frame.start) - px(frame.end)).coerceAtLeast(1f)
        val height = (size.height * density - px(frame.top) - px(frame.bottom)).coerceAtLeast(1f)
        var scale = 1f
        var lines = text.lines(label, WidgetStyles.titleM, scale, width.toInt())
        while (scale > MIN_SCALE &&
            (text.widestWord(label, WidgetStyles.titleM, scale) > width ||
                lines.size * text.lineHeightPx(WidgetStyles.titleM, scale) > height)
        ) {
            scale -= SCALE_STEP
            lines = text.lines(label, WidgetStyles.titleM, scale, width.toInt())
        }
        views.setImageViewBitmap(R.id.widget_sign_in, text.paragraph(lines, WidgetStyles.titleM, scale).bitmap)
        colors(views, R.id.widget_card, true)
        colors(views, R.id.widget_sign_in, false)
        return Built(views, SizeDrawing(size, layout, scale, emptyList()))
    }

    private fun widthScale(value: String, style: TextStyleSpec, width: Float): Float =
        max(0f, width - 1f) / text.width(value, style, 1f).coerceAtLeast(1f)

    private fun tint(
        views: RemoteViews,
        id: Int,
        theme: WidgetTheme,
        light: WidgetPalette,
        dark: WidgetPalette,
        pick: (WidgetPalette) -> Int,
    ) {
        when {
            theme == WidgetTheme.LIGHT -> views.setInt(id, COLOR_FILTER, pick(light))
            theme == WidgetTheme.DARK -> views.setInt(id, COLOR_FILTER, pick(dark))
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.S ->
                views.setColorInt(id, COLOR_FILTER, pick(light), pick(dark))
            else -> layerTints.add(LayerTint(id, pick(light), pick(dark)))
        }
    }

    private fun fallbackTint(views: RemoteViews, id: Int, color: Int) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            views.setColor(id, COLOR_FILTER, color)
        } else {
            layerTints.add(
                LayerTint(
                    id,
                    fallbackColor(color, Configuration.UI_MODE_NIGHT_NO),
                    fallbackColor(color, Configuration.UI_MODE_NIGHT_YES),
                ),
            )
        }
    }

    private fun fallbackColor(color: Int, nightMode: Int): Int {
        val configuration = Configuration(resources.configuration)
        configuration.uiMode =
            (configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or nightMode
        return context.createConfigurationContext(configuration).getColor(color)
    }

    private fun link(uri: String, requestCode: Int): PendingIntent {
        val intent =
            Intent(Intent.ACTION_VIEW, Uri.parse(uri), context, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return PendingIntent.getActivity(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun px(id: Int): Float = resources.getDimension(id)

    private companion object {
        const val COLOR_FILTER = "setColorFilter"
        const val MIN_SCALE = 0.3f
        const val MAX_GROWTH = 1.6f
        const val SCALE_STEP = 0.05f
    }
}
