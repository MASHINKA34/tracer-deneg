package ru.milionchik.app

import java.time.LocalDate
import java.time.format.DateTimeParseException
import kotlin.math.abs

/** Координаты центра и наклон строки нужны для длинных кассовых чеков с двумя колонками. */
internal data class TextBox(
    val x: Float,
    val y: Float,
    val width: Float,
    val height: Float,
    val slope: Float,
)

internal data class ReceiptWord(val box: TextBox, val text: String, val confidence: Float)

internal data class ReceiptTotal(val amount: String? = null, val date: String? = null) {
    fun asMap() = mapOf("source" to "total", "amount" to amount, "date" to date)
}

internal object ReceiptTotals {
    private val label = Regex("""^(?:ИТОГО?|(?:СУММА|ВСЕГО)?КОПЛАТЕ)[:=]*$""")
    private val money = Regex("""^=?(\d{1,9})[.,](\d{2})(?:₽|Р(?:УБ)?\.?)?$""")
    private val dateTime = Regex(
        """(?:^|\D)(\d{2})[./-](\d{2})[./-](20\d{2}|\d{2})\s+([01]\d|2[0-3]):[0-5]\d(?:\D|$)""",
    )
    private val grouped = Regex("""^=?\d{1,3}(?: \d{3})+[.,]\d{2}(?:\s*(?:₽|Р(?:УБ)?\.?))?$""")

    private fun compact(text: String) = text.uppercase().filterNot(Char::isWhitespace)
        .replace('T', 'Т').replace('O', 'О').replace('K', 'К').replace('A', 'А').replace('E', 'Е')

    private fun inlineAmount(text: String): String? {
        val firstDigit = text.indexOfFirst { it in '0'..'9' }
        if (firstDigit <= 0 || !label.matches(compact(text.take(firstDigit)))) return null
        return text.substring(firstDigit)
    }

    private fun amount(text: String): String? {
        val normalized = text.trim().uppercase().replace('\u00a0', ' ')
        // Не склеиваем две соседние суммы или фрагменты таблицы.
        if (Regex("""\d\s+\d""").containsMatchIn(normalized) && !grouped.matches(normalized)) return null
        val match = money.matchEntire(compact(normalized)) ?: return null
        val rubles = match.groupValues[1].toInt()
        val cents = match.groupValues[2]
        return if (rubles == 0 && cents == "00") null else "$rubles.$cents"
    }

    private fun timestamp(word: ReceiptWord): String? {
        if (word.confidence < 0.94f) return null
        val fields = dateTime.find(word.text)?.groupValues ?: return null
        val year = if (fields[3].length == 2) "20" + fields[3] else fields[3]
        return try {
            LocalDate.parse(listOf(year, fields[2], fields[1]).joinToString("-")).toString()
        } catch (_: DateTimeParseException) {
            null
        }
    }

    private fun sameRow(start: TextBox, words: List<ReceiptWord>): List<ReceiptWord> {
        // У короткого слова ИТОГ наклон шумный, берём медиану соседних длинных строк.
        val slopes = words.map { it.box }.filter {
            abs(it.y - start.y) < 8 * start.height && it.width >= 3.5f * it.height
        }.map { it.slope }.sorted()
        val angle = when {
            slopes.isEmpty() -> start.slope
            else -> (slopes[slopes.size / 2] + slopes[(slopes.size - 1) / 2]) / 2
        }
        return words.filter {
            val b = it.box
            b.x > start.x + start.width / 2 &&
                abs(b.y - start.y - angle * (b.x - start.x)) < 0.8f * start.height
        }
    }

    private val cash = Regex("""^(\d{1,9}[.,]\d{2})(?:БЕЗНАЛ[А-Я]*:?0[.,]00)?$""")
    private val change = Regex("""^(\d{1,9}[.,]\d{2})СДАЧА:?(\d{1,9}[.,]\d{2})$""")

    // Только дополнительная сверка при оплате целиком наличными. Из сдачи сумму не подставляем.
    private fun cashConfirmation(words: List<ReceiptWord>, total: TextBox): String? {
        val below = words.filter {
            it.confidence >= .80f && it.box.y > total.y && it.box.y < total.y + 9 * total.height &&
                it.box.x <= total.x + total.width / 2 + total.height * 2
        }
        fun details(title: String): String? {
            val start = below.singleOrNull { compact(it.text).trimEnd(':') == title } ?: return null
            return sameRow(start.box, below).sortedBy { it.box.x }.joinToString("") { compact(it.text) }
        }
        val payment = cash.matchEntire(details("НАЛИЧНЫМИ") ?: return null) ?: return null
        val paid = amount(payment.groupValues[1]) ?: return null
        val parts = change.matchEntire(details("ПОЛУЧЕНО") ?: return null)?.groupValues ?: return null
        fun cents(value: String) = value.filter(Char::isDigit).toLong()
        return paid.takeIf { cents(parts[1]) - cents(parts[2]) == cents(it) }
    }

    /** Повторяем чтение с другим отступом. При расхождении нужны две независимые сверки. */
    fun extract(words: List<ReceiptWord>, verify: (TextBox) -> ReceiptWord): ReceiptTotal {
        if (words.any { "ВОЗВРАТ" in compact(it.text) }) return ReceiptTotal()
        val date = words.mapNotNull(::timestamp).distinct().singleOrNull()
        val matches = mutableListOf<Pair<ReceiptWord, String>>()
        for (word in words) {
            if (word.confidence < 0.60f) continue
            val key = compact(word.text)
            val attached = inlineAmount(word.text)
            if (attached != null) {
                matches.add(word to attached)
            } else if (label.matches(key)) {
                val row = sameRow(word.box, words).filter { it.text.length > 1 || it.confidence >= .60f }
                if (row.isEmpty()) continue
                val value = row.singleOrNull() ?: return ReceiptTotal()
                matches.add(value to value.text)
            }
        }
        if (matches.size > 1) return ReceiptTotal()
        val (word, text) = matches.singleOrNull() ?: return ReceiptTotal(date = date)
        val candidate = amount(text)
        if (candidate == null || word.confidence < 0.90f) return ReceiptTotal(date = date)
        val check = verify(word.box)
        val second = inlineAmount(check.text) ?: check.text
        val repeated = amount(second)
        if (check.confidence < 0.85f || repeated == null) return ReceiptTotal(date = date)
        val confirmed = cashConfirmation(words, word.box)
        val result = when {
            confirmed != null -> confirmed.takeIf { it == candidate || it == repeated }
            candidate == repeated -> candidate
            else -> null
        }
        return ReceiptTotal(result, date)
    }
}
