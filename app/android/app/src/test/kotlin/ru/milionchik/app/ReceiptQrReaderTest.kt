package ru.milionchik.app

import com.google.zxing.BarcodeFormat
import com.google.zxing.LuminanceSource
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.Result
import com.google.zxing.ResultMetadataType
import com.google.zxing.ResultPoint
import com.google.zxing.common.BitMatrix
import com.google.zxing.qrcode.QRCodeWriter
import org.junit.Assert.assertEquals
import org.junit.Test
import ru.milionchik.app.ReceiptQrReader.Kind
import ru.milionchik.app.ReceiptQrReader.Scan

class ReceiptQrReaderTest {
    private val purchase = "t=20240229T100000&s=12.34&fn=1111222233334444&i=123&fp=456&n=1"
    private val link = "https://example.org/?$purchase"

    @Test
    fun picksReceiptNextToUnrelatedQr() {
        val ad = qr(link)
        val receipt = qr(purchase).apply { rotate90() }
        checkBoth(frame(ad, receipt), Scan(Kind.FISCAL, purchase))
        checkBoth(frame(receipt, ad), Scan(Kind.FISCAL, purchase))
        checkBoth(frame(ad), Scan(Kind.OTHER))
        checkBoth(frame(BitMatrix(200)), Scan(Kind.EMPTY))
    }

    @Test
    fun keepsOperationAndFieldOrderForDart() {
        for (operation in 2..4) {
            val text = "n=$operation&" + purchase.substringBeforeLast('&')
            checkBoth(frame(qr(text)), Scan(Kind.FISCAL, text))
        }
    }

    @Test
    fun rejectsTwoReceiptsEvenIfIdenticalOrInverted() {
        val receipt = qr(purchase)
        val refund = qr(purchase.dropLast(1) + "2")
        checkBoth(frame(receipt, refund), Scan(Kind.MULTIPLE))
        checkBoth(frame(receipt, receipt), Scan(Kind.MULTIPLE))
        refund.flip()
        checkBoth(frame(receipt, refund), Scan(Kind.MULTIPLE))
    }

    @Test
    fun rejectsStructuredAppendBeforeAndAfterMerging() {
        val fragment = Result(purchase, null, arrayOf(ResultPoint(5f, 5f)), BarcodeFormat.QR_CODE)
        fragment.putMetadata(ResultMetadataType.STRUCTURED_APPEND_SEQUENCE, 0)
        val merged = Result(purchase, null, emptyArray(), BarcodeFormat.QR_CODE)
        for (code in listOf(fragment, merged)) {
            assertEquals(Scan(Kind.MULTIPLE), ReceiptQrReader.select(arrayOf(code)))
        }
    }

    @Test
    fun readsSmallRotatedAndInvertedCode() {
        val code = qr(purchase, 108)
        repeat(4) {
            code.rotate90()
            checkBoth(frame(code), Scan(Kind.FISCAL, purchase))
            checkBoth(frame(code).invert(), Scan(Kind.FISCAL, purchase))
        }
    }

    @Test
    fun readsFaintPrintUnderShadowOnPhoto() {
        val code = qr(purchase, 180)
        val source = frame(code) { x, _, dark ->
            val paper = 110 + x / 2
            if (dark) paper - 18 else paper
        }
        assertEquals(Scan(Kind.FISCAL, purchase), ReceiptQrReader.read(source, photo = true))
    }

    @Test
    fun rejectsSecondReceiptRevealedByContrast() {
        val code = qr(purchase, 180)
        val source = frame(code, code) { x, _, dark ->
            when {
                x < code.width -> if (dark) 0 else 255
                dark -> 150
                else -> 168
            }
        }
        assertEquals(Scan(Kind.MULTIPLE), ReceiptQrReader.read(source, photo = true))
    }

    private fun checkBoth(source: LuminanceSource, expected: Scan) {
        for (photo in listOf(false, true)) {
            assertEquals("photo=$photo", expected, ReceiptQrReader.read(source, photo))
        }
    }

    private fun qr(text: String, side: Int = 220): BitMatrix =
        QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, side, side)

    private fun frame(
        vararg codes: BitMatrix,
        gray: (Int, Int, Boolean) -> Int = { _, _, dark -> if (dark) 0 else 255 },
    ): LuminanceSource {
        val w = codes.sumOf { it.width }
        val h = codes.first().height
        val bytes = ByteArray(w * h)
        var left = 0
        for (code in codes) {
            for (y in 0 until h) for (x in 0 until code.width) {
                bytes[y * w + left + x] = gray(left + x, y, code[x, y]).toByte()
            }
            left += code.width
        }
        return PlanarYUVLuminanceSource(bytes, w, h, 0, 0, w, h, false)
    }
}
