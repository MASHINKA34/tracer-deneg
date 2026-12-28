package ru.milionchik.app

import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import ru.milionchik.app.update.UpdateChannel

class MainActivity : FlutterActivity() {
    private var update: UpdateChannel? = null
    private var csv: CsvPickerChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // Edge-to-edge с первого кадра: окно рисуется под статус-баром и жестовой
        // панелью, отступы учитывает Flutter (MediaQuery.padding). minSdk 30,
        // поэтому хватает API платформы, androidx не нужен.
        window.setDecorFitsSystemWindows(false)
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        csv = CsvPickerChannel(this, flutterEngine.dartExecutor.binaryMessenger).also { it.attach() }
        if (BuildConfig.DIRECT_APK) {
            update = UpdateChannel(this, flutterEngine.dartExecutor.binaryMessenger).also { it.attach() }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        csv?.detach()
        csv = null
        update?.detach()
        update = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (csv?.onActivityResult(requestCode, resultCode, data) != true) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    override fun onResume() {
        super.onResume()
        update?.resumed = true
    }

    override fun onPause() {
        update?.resumed = false
        super.onPause()
    }
}
