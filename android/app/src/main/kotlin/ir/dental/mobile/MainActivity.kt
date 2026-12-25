package ir.dental.mobile

import android.content.Intent
import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import ir.dental.mobile.media.PhoneMedia
import ir.dental.mobile.media.empty

class MainActivity : FlutterActivity() {
    private var media: PhoneMedia? = null
    private var files: PhoneFiles? = null
    private var keys: PhoneKeys? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // FR-29h: no screenshots and no app-switcher preview of the conversation. Set for the whole app so no
        // screen transition can leave a gap.
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        // What a killed app left behind, such as a camera picture (AC-39).
        empty(cacheDir)
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        media = PhoneMedia(this, flutterEngine.dartExecutor.binaryMessenger)
        files = PhoneFiles(this, flutterEngine.dartExecutor.binaryMessenger)
        keys = PhoneKeys(this, flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun onDestroy() {
        // The connection ends with the app: an unfinished file goes too.
        files?.closeAll()
        // What is being written is still finished.
        keys?.close()
        super.onDestroy()
    }

    override fun onStop() {
        media?.onStop()
        super.onStop()
    }

    @Deprecated("Flutter's activity knows no other way")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (media?.onActivityResult(requestCode, resultCode, data) == true) return
        if (files?.onActivityResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }
}
