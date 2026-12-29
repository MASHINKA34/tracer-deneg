package ru.milionchik.app

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.view.View
import android.view.WindowInsets
import android.view.WindowManager
import com.google.zxing.BarcodeFormat
import com.journeyapps.barcodescanner.BarcodeView
import com.journeyapps.barcodescanner.CameraPreview
import com.journeyapps.barcodescanner.DefaultDecoderFactory
import com.journeyapps.barcodescanner.ViewfinderView

/** Встроенное превью. В результате только текст, без фотографии и пути к файлу. */
class ReceiptQrActivity : Activity() {
    companion object {
        const val TEXT = "receiptQr"
        const val DENIED = Activity.RESULT_FIRST_USER
        const val INVALID = DENIED + 1
        const val UNAVAILABLE = DENIED + 2
    }

    private lateinit var scanner: BarcodeView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.setDecorFitsSystemWindows(false)
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE or WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        setContentView(R.layout.receipt_qr)
        requireViewById<View>(R.id.receipt_qr_root).setOnApplyWindowInsetsListener { view, insets ->
            val bars = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
            view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
        requireViewById<View>(R.id.receipt_qr_cancel).setOnClickListener { finish() }
        scanner = requireViewById(R.id.receipt_qr_camera)
        requireViewById<ViewfinderView>(R.id.receipt_qr_frame).setCameraPreview(scanner)
        scanner.decoderFactory = DefaultDecoderFactory(listOf(BarcodeFormat.QR_CODE))
        scanner.addStateListener(object : CameraPreview.StateListener {
            override fun previewSized() = Unit
            override fun previewStarted() = Unit
            override fun previewStopped() = Unit
            override fun cameraClosed() = Unit
            override fun cameraError(error: Exception) {
                complete(if (error is SecurityException) DENIED else UNAVAILABLE)
            }
        })
        scanner.decodeSingle { result ->
            val text = result.text
            if (ReceiptQrChannel.validText(text)) complete(RESULT_OK, Intent().putExtra(TEXT, text))
            else complete(INVALID)
        }
    }

    override fun onResume() {
        super.onResume()
        if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            complete(DENIED)
            return
        }
        try {
            scanner.resume()
        } catch (e: SecurityException) {
            complete(DENIED)
        } catch (e: RuntimeException) {
            complete(UNAVAILABLE)
        }
    }

    override fun onPause() {
        scanner.pause()
        super.onPause()
    }

    private fun complete(code: Int, result: Intent? = null) {
        if (isFinishing || isDestroyed) return
        setResult(code, result)
        finish()
    }
}
