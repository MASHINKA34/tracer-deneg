package ru.milionchik.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ReceiptTotalTest {
    private fun word(x: Int, y: Int, text: String, confidence: Float = .99f, slope: Float = 0f) =
        ReceiptWord(TextBox(x.toFloat(), y.toFloat(), 50f, 10f, slope), text, confidence)

    private fun read(vararg words: ReceiptWord, retry: String? = null) =
        ReceiptTotals.extract(words.toList()) { box ->
            val original = words.single { it.box == box }
            original.copy(text = retry ?: original.text)
        }

    @Test
    fun usesActualTotalOnASlantedReceipt() {
        val result = read(
            word(40, 60, "ИТОГ БЕЗ СКИДОК", slope = .05f), word(240, 70, "600.00", slope = .05f),
            word(40, 80, "СКИДКА", slope = .05f), word(240, 90, "25.50", slope = .05f),
            word(40, 100, "ИТОГ:", slope = .05f), word(240, 110, "=574,50", slope = .05f),
            word(40, 120, "ПОЛУЧЕНО", slope = .05f), word(240, 130, "1000.00", slope = .05f),
            word(40, 140, "СДАЧА", slope = .05f), word(240, 150, "425.50", slope = .05f),
            word(100, 200, "05.04.24 11:09"),
        )
        assertEquals(ReceiptTotal("574.50", "2024-04-05"), result)
    }

    @Test
    fun needsALabelAndAnUnambiguousRow() {
        for (text in listOf("ПОДИТОГ", "ИТОГО СКИДКА", "НДС", "СДАЧА", "ИТОГ БЕЗ СКИДОК", "ПОЛУЧЕНО")) {
            assertNull(read(word(40, 100, text), word(240, 100, "500.00")).amount)
        }
        assertNull(read(word(40, 100, "ИТОГ"), word(240, 115, "100.00")).amount)
        assertNull(read(word(40, 100, "ИТОГ"), word(120, 100, "БЕЗ СКИДОК"), word(240, 100, "65.00")).amount)
        assertNull(read(word(40, 100, "ИТОГ 65.00"), word(40, 200, "ИТОГО 90.00")).amount)
        assertNull(read(word(40, 100, "ИТОГ 65.00"), word(40, 200, "ВОЗВРАТ ПРИХОДА")).amount)
        assertNull(read(word(40, 100, "ИТОГ 65.00"), word(40, 200, "КАССОВЫЙ ЧЕК ВОЗВРАТ ПРИХОДА")).amount)
    }

    @Test
    fun acceptsInlineAndGroupedAmounts() {
        assertEquals("70.15", read(word(80, 50, "К ОПЛАТЕ: 70,15 ₽")).amount)
        assertNull(read(word(80, 50, "ИТОГ 12 30.00")).amount)
        assertNull(read(word(80, 50, "ИТОГ 1230.00"), retry = "ИТОГ 12 30.00").amount)
        assertEquals("1450.00", read(word(40, 100, "ИТОГО"), word(240, 100, "1 450.00")).amount)
        for (value in listOf("0.00", "-95.00", "1250", "12 30.00", "90.99 97.00", "6.0О")) {
            assertNull(read(word(40, 100, "ИТОГО"), word(240, 100, value)).amount)
        }
    }

    @Test
    fun uncertainOrContradictoryNumbersRequireManualInput() {
        assertNull(read(word(20, 20, "ИТОГ"), word(180, 20, "37.00", .70f)).amount)
        assertNull(read(word(20, 20, "ИТОГ"), word(180, 20, "37.00"), retry = "87.00").amount)
        assertNull(read(word(20, 20, "ИТОГ"), word(180, 20, "37.00"), retry = "Нет").amount)
    }

    @Test
    fun acceptsOnlyAReadTotalCorroboratedByCashPaymentAndChange() {
        fun check(second: String, change: String, card: String = "0.00") = read(
            word(40, 100, "ИТОГ"), word(300, 100, "315.00"),
            word(40, 120, "НАЛИЧНЫМИ:"), word(180, 120, "319.00 БЕЗНАЛИЧНЫМИ:"), word(300, 120, card),
            word(40, 140, "ПОЛУЧЕНО:"), word(180, 140, "500.00 СДАЧА:"), word(300, 140, change),
            word(550, 120, "ККТ"),
            retry = second,
        )
        assertEquals("319.00", check("319.00", "181.00").amount)
        assertNull(check("319.00", "171.00").amount)
        assertNull(check("317.00", "181.00").amount)
        assertNull(check("319.00", "181.00", "10.00").amount)
        assertNull(check("315.00", "181.00").amount)
    }

    @Test
    fun datesMustBeValidAndUniqueWithTime() {
        assertNull(read(word(50, 20, "30.02.2025 13:15")).date)
        assertNull(read(word(50, 20, "05.06.25")).date)
        assertNull(read(word(50, 20, "05.06.25 08:15"), word(50, 40, "06.06.25 08:16")).date)
        assertEquals("2024-02-29", read(word(50, 20, "29.02.2024 17:00")).date)
    }
}
