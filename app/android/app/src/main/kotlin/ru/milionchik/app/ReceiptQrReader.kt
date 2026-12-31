package ru.milionchik.app

import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.LuminanceSource
import com.google.zxing.NotFoundException
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.Result
import com.google.zxing.ResultMetadataType
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.multi.qrcode.QRCodeMultiReader

internal object ReceiptQrReader {
    enum class Kind { FISCAL, OTHER, MULTIPLE, EMPTY }

    data class Scan(val kind: Kind, val text: String? = null)

    private val fields = setOf("t", "s", "fn", "i", "fp", "n")
    private val hints = mapOf(DecodeHintType.TRY_HARDER to true)

    fun read(source: LuminanceSource, photo: Boolean): Scan {
        val first = scan(source)
        if (!photo || first.kind == Kind.MULTIPLE) return first

        // Повтор дорог для видеопотока. Для снимка меняем направление поиска и
        // усиливаем слабую печать на фоне неравномерно освещённой бумаги.
        val retry = scan(enhanced(source))
        return when {
            retry.kind == Kind.MULTIPLE -> retry
            first.kind == Kind.FISCAL && retry.kind == Kind.FISCAL && first.text != retry.text -> Scan(Kind.MULTIPLE)
            first.kind == Kind.FISCAL || retry.kind == Kind.EMPTY -> first
            else -> retry
        }
    }

    private fun scan(source: LuminanceSource): Scan {
        val reader = QRCodeMultiReader()
        fun codes(input: LuminanceSource): Array<Result> = try {
            reader.decodeMultiple(BinaryBitmap(HybridBinarizer(input)), hints)
        } catch (_: NotFoundException) {
            emptyArray()
        }
        return select(codes(source) + codes(source.invert()))
    }

    internal fun select(codes: Array<Result>): Scan {
        if (codes.isEmpty()) return Scan(Kind.EMPTY)
        var fiscal: String? = null
        for (code in codes) {
            // ZXing склеивает части Structured Append в строку без точек.
            if (code.resultPoints.isNullOrEmpty() ||
                code.resultMetadata?.containsKey(ResultMetadataType.STRUCTURED_APPEND_SEQUENCE) == true
            ) return Scan(Kind.MULTIPLE)

            val text = code.text
            if (text.isNullOrBlank() || text.length > 512) continue
            // Здесь только выбор QR. Сумму, дату и вид операции проверяет Dart.
            val pairs = text.trim().split('&')
            if (pairs.size != fields.size || pairs.map { it.substringBefore('=', "") }.toSet() != fields) continue
            if (fiscal != null) return Scan(Kind.MULTIPLE)
            fiscal = text
        }
        return if (fiscal == null) Scan(Kind.OTHER) else Scan(Kind.FISCAL, fiscal)
    }

    private fun enhanced(source: LuminanceSource): LuminanceSource {
        val w = source.width
        val h = source.height
        val input = source.matrix
        val output = ByteArray(w * h)
        // Скользящее среднее по окну 25x25. Храним только суммы по столбцам.
        val radius = 12
        val columns = IntArray(w)
        fun addRow(y: Int, sign: Int) {
            for (x in 0 until w) columns[x] += sign * (input[y * w + x].toInt() and 255)
        }
        for (row in 0 until minOf(h, radius)) addRow(row, 1)
        for (y in 0 until h) {
            if (y + radius < h) addRow(y + radius, 1)
            if (y > radius) addRow(y - radius - 1, -1)
            val rows = minOf(h, y + radius + 1) - maxOf(0, y - radius)
            var sum = 0
            for (x in 0 until minOf(w, radius)) sum += columns[x]
            for (x in 0 until w) {
                if (x + radius < w) sum += columns[x + radius]
                if (x > radius) sum -= columns[x - radius - 1]
                val count = rows * (minOf(w, x + radius + 1) - maxOf(0, x - radius))
                val value = input[y * w + x].toInt() and 255
                output[(w - 1 - x) * h + y] = if ((value + 3) * count < sum) 0 else -1
            }
        }
        return PlanarYUVLuminanceSource(output, h, w, 0, 0, h, w, false)
    }
}
