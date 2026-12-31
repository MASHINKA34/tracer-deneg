package ru.milionchik.app

import kotlin.math.max
import kotlin.math.min

/** Связные области карты вероятностей текста. Массивы ограничены размером входа детектора. */
internal class TextRegions(
    private val mask: FloatArray,
    private val width: Int,
    private val height: Int,
) {
    private val queue = IntArray(mask.size)
    private var count = 0
    private var weight = 0f

    private fun enqueue(index: Int) {
        if (mask[index] <= .3f) return
        queue[count++] = index
        weight += mask[index]
        mask[index] = 0f
    }

    fun find(scaleX: Float, scaleY: Float): List<TextBox> = buildList {
        for (start in mask.indices) {
            if (mask[start] <= .3f) continue
            count = 0
            weight = 0f
            enqueue(start)
            var cursor = 0
            while (cursor < count) {
                val i = queue[cursor++]
                val x = i % width
                if (x != 0) enqueue(i - 1)
                if (x + 1 < width) enqueue(i + 1)
                if (i >= width) enqueue(i - width)
                if (i + width < mask.size) enqueue(i + width)
            }
            if (count < 15 || weight < count * .55f) continue
            region(scaleX, scaleY)?.let { add(it) }
        }
    }

    private fun region(scaleX: Float, scaleY: Float): TextBox? {
        var left = width
        var right = 0
        var sumX = 0.0
        var sumY = 0.0
        var sumXX = 0.0
        var sumXY = 0.0
        for (i in 0 until count) {
            val x = queue[i] % width
            val y = queue[i] / width
            left = min(left, x)
            right = max(right, x + 1)
            sumX += x
            sumY += y
            sumXX += x * x
            sumXY += x * y
        }
        if (right - left < 3) return null
        // Наклон прямой через пиксели маски, без влияния отступа по краям чека.
        val slope = ((sumXY - sumX * sumY / count) / max(count.toDouble(), sumXX - sumX * sumX / count))
            .toFloat().coerceIn(-.16f, .16f)
        val middle = (right + left) / 2f
        var top = height.toFloat()
        var bottom = 0f
        for (i in 0 until count) {
            val y = queue[i] / width - slope * (queue[i] % width - middle)
            top = min(top, y)
            bottom = max(bottom, y + 1)
        }
        if (bottom - top < 3) return null
        return TextBox(
            middle * scaleX, (bottom + top) / 2 * scaleY, (right - left) * scaleX,
            (bottom - top) * scaleY, slope * scaleY / scaleX,
        )
    }
}
