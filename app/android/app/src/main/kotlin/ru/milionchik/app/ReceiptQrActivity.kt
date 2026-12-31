package ru.milionchik.app

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.os.SystemClock
import android.view.View
import android.view.WindowInsets
import android.view.WindowManager
import android.widget.Button
import android.widget.TextView
import com.google.zxing.BarcodeFormat
import com.google.zxing.LuminanceSource
import com.google.zxing.Result
import com.google.zxing.qrcode.QRCodeReader
import com.journeyapps.barcodescanner.BarcodeView
import com.journeyapps.barcodescanner.CameraPreview
import com.journeyapps.barcodescanner.Decoder
import com.journeyapps.barcodescanner.DecoderFactory
import com.journeyapps.barcodescanner.ViewfinderView
import java.util.concurrent.atomic.AtomicBoolean

/** В результате только QR или черновик, без фотографии и пути к файлу. */
class ReceiptQrActivity : Activity() {
    companion object {
        const val JOB = "receiptJob"
        const val TEXT = "receiptQr"
        const val AMOUNT = "receiptAmount"
        const val DATE = "receiptDate"
        const val DENIED = Activity.RESULT_FIRST_USER
        const val INVALID = DENIED + 1
        const val UNAVAILABLE = DENIED + 2
        const val TOTAL = DENIED + 3
    }

    private lateinit var scanner: BarcodeView
    private lateinit var hint: TextView
    private lateinit var capture: Button
    private lateinit var torch: Button
    private lateinit var zoom: Button
    private val requestTotal = AtomicBoolean()
    private val busy = AtomicBoolean()
    private var illuminated = false
    private var enlarged = false
    private val help = Runnable {
        if (!busy.get()) hint.setText(R.string.receipt_qr_wait)
    }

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
        hint = requireViewById(R.id.receipt_qr_hint)
        capture = requireViewById(R.id.receipt_total)
        torch = requireViewById(R.id.receipt_qr_torch)
        zoom = requireViewById(R.id.receipt_qr_zoom)
        capture.isEnabled = false
        capture.setOnClickListener {
            if (!scanner.isPreviewActive || !busy.compareAndSet(false, true)) return@setOnClickListener
            capture.isEnabled = false
            capture.setText(R.string.receipt_total_busy)
            hint.setText(R.string.receipt_total_busy)
            requestTotal.set(true)
        }
        scanner = requireViewById(R.id.receipt_qr_camera)
        requireViewById<ViewfinderView>(R.id.receipt_qr_frame).setCameraPreview(scanner)
        scanner.cameraSettings.isContinuousFocusEnabled = true
        scanner.cameraSettings.isMeteringEnabled = true
        scanner.setMarginFraction(0.06)
        scanner.decoderFactory = DecoderFactory { FrameDecoder() }
        scanner.addStateListener(object : CameraPreview.StateListener {
            override fun previewSized() = Unit
            override fun previewStarted() {
                capture.isEnabled = !busy.get()
                hint.postDelayed(help, 5000)
                configureControls()
            }
            override fun previewStopped() = Unit
            override fun cameraClosed() = Unit
            override fun cameraError(error: Exception) {
                complete(if (error is SecurityException) DENIED else UNAVAILABLE)
            }
        })
        scanner.decodeContinuous { result ->
            val text = result.text
            if (ReceiptQrChannel.validText(text)) complete(RESULT_OK, Intent().putExtra(TEXT, text))
            else complete(INVALID)
        }
    }

    @Suppress("DEPRECATION")
    private fun configureControls() {
        scanner.changeCameraParameters { params ->
            val hasLight = params.supportedFlashModes?.contains("torch") == true
            val hasZoom = params.isZoomSupported && params.maxZoom > 0
            runOnUiThread {
                if (!isFinishing && !isDestroyed) {
                    torch.visibility = if (hasLight) View.VISIBLE else View.GONE
                    zoom.visibility = if (hasZoom) View.VISIBLE else View.GONE
                    enlarged = false
                    zoom.setText(R.string.receipt_qr_zoom)
                }
            }
            params
        }
        torch.setOnClickListener {
            illuminated = !illuminated
            scanner.setTorch(illuminated)
            torch.setText(if (illuminated) R.string.receipt_qr_light_off else R.string.receipt_qr_torch)
        }
        zoom.setOnClickListener {
            enlarged = !enlarged
            val closer = enlarged
            scanner.changeCameraParameters { params ->
                if (params.isZoomSupported) {
                    val ratios = params.zoomRatios
                    val target = ratios?.indexOfFirst { it >= 200 }?.takeIf { it > 0 } ?: params.maxZoom
                    params.zoom = if (closer) target.coerceAtMost(params.maxZoom) else 0
                }
                params
            }
            zoom.setText(if (closer) R.string.receipt_qr_zoom_off else R.string.receipt_qr_zoom)
        }
    }

    /** JourneyApps вызывает decode в рабочем потоке и передаёт ровно область рамки. */
    private inner class FrameDecoder : Decoder(QRCodeReader()) {
        private var lastHint = 0L
        private var retryAt = SystemClock.elapsedRealtime() + 1000

        override fun decode(source: LuminanceSource): Result? {
            val requested = requestTotal.getAndSet(false)
            if (!requested && busy.get()) return null
            // Усиление бледной печати раз в секунду, без задержки на каждом кадре.
            val now = SystemClock.elapsedRealtime()
            val enhance = requested || now >= retryAt
            if (enhance) retryAt = now + 1000
            val scan = ReceiptQrReader.read(source, photo = enhance)
            if (scan.kind == ReceiptQrReader.Kind.FISCAL) {
                return Result(scan.text, null, emptyArray(), BarcodeFormat.QR_CODE)
            }
            if (requested && scan.kind != ReceiptQrReader.Kind.MULTIPLE) {
                val job = intent.getLongExtra(JOB, 0)
                val draft = readReceiptTotal(applicationContext, source, "camera", job)
                runOnUiThread {
                    complete(TOTAL, Intent().putExtra(AMOUNT, draft.amount).putExtra(DATE, draft.date))
                }
            } else if (scan.kind != ReceiptQrReader.Kind.EMPTY &&
                (requested || SystemClock.elapsedRealtime() - lastHint > 1800)
            ) {
                lastHint = SystemClock.elapsedRealtime()
                val multiple = scan.kind == ReceiptQrReader.Kind.MULTIPLE
                runOnUiThread {
                    if (requested) {
                        busy.set(false)
                        capture.isEnabled = true
                        capture.setText(R.string.receipt_total)
                    }
                    if (!busy.get()) {
                        hint.setText(if (multiple) R.string.receipt_qr_several else R.string.receipt_qr_other)
                        hint.removeCallbacks(help)
                        hint.postDelayed(help, 3200)
                    }
                }
            }
            return null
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
        hint.removeCallbacks(help)
        scanner.pause()
        super.onPause()
    }

    private fun complete(code: Int, result: Intent? = null) {
        if (isFinishing || isDestroyed) return
        setResult(code, result)
        finish()
    }
}
