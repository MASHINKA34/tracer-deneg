package ru.milionchik.app

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import com.google.zxing.LuminanceSource
import java.nio.FloatBuffer
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.roundToInt

/** PP-OCRv5 mobile. Модели и кадр используются только на время явного запроса пользователя. */
internal class ReceiptOcr(private val asset: (String) -> ByteArray) {
    private val env = OrtEnvironment.getEnvironment()

    fun read(source: LuminanceSource): ReceiptTotal {
        var frame = GrayFrame(source.width, source.height, source.matrix)
        if (frame.width > frame.height && frame.width < frame.height * 2) frame = frame.turnLeft()
        val boxes = session("ch_PP-OCRv5_det_mobile.onnx").use { detector ->
            var found = detect(detector, frame)
            if (found.count { it.height > 1.5f * it.width } > found.size / 2) {
                frame = frame.turnLeft()
                found = detect(detector, frame)
            }
            found.filter { it.width > it.height && it.width < 42 * it.height }
        }
        // Не пытаемся угадать итог по части страницы при слишком большом количестве строк.
        if (boxes.isEmpty() || boxes.size > 200) return ReceiptTotal()
        return session("cyrillic_PP-OCRv5_rec_mobile.onnx").use { reader ->
            // Словарь из метаданных этой же модели. JNI искажает пары UTF-16 в её алфавите.
            val characters = asset("receipt/cyrillic.txt").decodeToString().trimEnd('\r', '\n')
            val alphabet = listOf("") + characters.lines() + " "
            val sample = boxes.filter { it.width > 2 * it.height }.sortedByDescending { it.height }.take(6)
            fun preview(reversed: Boolean) = sample.associateWith {
                recognize(reader, alphabet, frame, it, reversed)
            }
            val normal = preview(false)
            val reverse = preview(true)
            val inverted = reverse.values.sumOf { it.confidence.toDouble() } >
                normal.values.sumOf { it.confidence.toDouble() }
            val known = if (inverted) reverse else normal
            val words = boxes.map {
                val word = known[it] ?: recognize(reader, alphabet, frame, it, inverted)
                if (inverted) word.copy(box = frame.opposite(it)) else word
            }
            ReceiptTotals.extract(words) { box ->
                recognize(reader, alphabet, frame, if (inverted) frame.opposite(box) else box, inverted, 0.80f)
            }
        }
    }

    private fun session(file: String): OrtSession = OrtSession.SessionOptions().use { options ->
        // На малом кадре потоки исполнения модели не должны вытеснять камеру и UI.
        options.setIntraOpNumThreads(if (file.endsWith("_rec_mobile.onnx")) 1 else 2)
        options.setInterOpNumThreads(1)
        env.createSession(asset("receipt/$file"), options)
    }

    private fun run(model: OrtSession, pixels: FloatArray, w: Int, h: Int): FloatBuffer {
        if (Thread.currentThread().isInterrupted) throw InterruptedException()
        val shape = longArrayOf(1, 3, h.toLong(), w.toLong())
        OnnxTensor.createTensor(env, FloatBuffer.wrap(pixels), shape).use { tensor ->
            model.run(mapOf(model.inputNames.first() to tensor)).use { output ->
                return (output[0] as OnnxTensor).floatBuffer
            }
        }
    }

    private fun detect(model: OrtSession, frame: GrayFrame): List<TextBox> {
        val scale = 736f / max(frame.width, frame.height)
        val w = max(1, (frame.width * scale / 32).roundToInt()) * 32
        val h = max(1, (frame.height * scale / 32).roundToInt()) * 32
        val region = TextBox(frame.width / 2f, frame.height / 2f, frame.width.toFloat(), frame.height.toFloat(), 0f)
        val pixels = frame.sample(region, w, h, false, detection = true)
        val mask = FloatArray(w * h)
        run(model, pixels, w, h).get(mask)
        return TextRegions(mask, w, h).find(frame.width.toFloat() / w, frame.height.toFloat() / h)
    }

    private fun recognize(
        model: OrtSession,
        alphabet: List<String>,
        frame: GrayFrame,
        box: TextBox,
        reversed: Boolean,
        border: Float = 0.60f,
    ): ReceiptWord {
        val extra = 2 * border * box.width * box.height / (box.width + box.height)
        val region = box.copy(width = box.width + extra, height = box.height + extra)
        val width = ceil(48 * region.width / region.height).toInt().coerceIn(16, 640)
        val scores = run(model, frame.sample(region, width, 48, reversed), width, 48)
        require(scores.remaining() % alphabet.size == 0)
        // CTC: пропускаем пустой класс и непрерывные повторы одного символа.
        var last = -1
        var confidence = 0f
        var count = 0
        val text = StringBuilder()
        while (scores.hasRemaining()) {
            var best = 0
            var value = scores.get()
            for (i in 1 until alphabet.size) {
                val next = scores.get()
                if (next > value) {
                    best = i
                    value = next
                }
            }
            if (best != 0 && last != best) {
                text.append(alphabet[best])
                confidence += value
                count++
            }
            last = best
        }
        return ReceiptWord(box, text.toString().trim(), confidence / max(1, count))
    }
}

/** Яркость из камеры или PNG/JPEG. Билинейная выборка выравнивает наклон строки без копий фото. */
private class GrayFrame(val width: Int, val height: Int, private val bytes: ByteArray) {
    fun turnLeft(): GrayFrame {
        val rotated = ByteArray(width * height)
        for (y in 0 until height) for (x in 0 until width) {
            rotated[(width - 1 - x) * height + y] = bytes[y * width + x]
        }
        return GrayFrame(height, width, rotated)
    }

    fun opposite(box: TextBox) = box.copy(x = width - box.x, y = height - box.y)

    private fun pixel(index: Int) = bytes[index].toInt() and 255

    fun sample(region: TextBox, w: Int, h: Int, reversed: Boolean, detection: Boolean = false): FloatArray {
        val size = w * h
        val result = FloatArray(3 * size)
        val stepX = region.width / w
        val stepY = region.height / h
        for (v in 0 until h) {
            val row = region.y + (v + .5f) * stepY - region.height / 2 - .5f
            for (u in 0 until w) {
                val x = (region.x + (u + .5f) * stepX - region.width / 2 - .5f).coerceIn(0f, width - 1.01f)
                val y = (row + region.slope * (x - region.x)).coerceIn(0f, height - 1.01f)
                val i = y.toInt() * width + x.toInt()
                val a = x - x.toInt()
                val b = y - y.toInt()
                val value = ((pixel(i) * (1 - a) + pixel(i + 1) * a) * (1 - b) +
                    (pixel(i + width) * (1 - a) + pixel(i + width + 1) * a) * b) / 255
                val index = if (reversed) size - 1 - v * w - u else v * w + u
                if (detection) {
                    result[index] = (value - .485f) / .229f
                    result[size + index] = (value - .456f) / .224f
                    result[2 * size + index] = (value - .406f) / .225f
                } else {
                    val gray = value * 2 - 1
                    result[index] = gray
                    result[size + index] = gray
                    result[2 * size + index] = gray
                }
            }
        }
        return result
    }
}
