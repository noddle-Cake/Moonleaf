package com.noddlecake.novel_to_epub

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.view.KeyEvent
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        /** A link shared to Moonleaf that the app hasn't taken yet. */
        private var pendingShare: String? = null
        private var current: MainActivity? = null

        fun share(text: String) {
            pendingShare = text
            current?.deliverShare()
        }
    }

    private var background: MethodChannel? = null
    private var shares: MethodChannel? = null
    private var updates: AppUpdateBridge? = null
    private var reader: MethodChannel? = null

    /** The reader is the top screen and the volume buttons turn its pages. */
    private var volumePages = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        updates = AppUpdateBridge(this, messenger)
        MethodChannel(messenger, "moonleaf/device")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // Used to recognize e-ink devices (Hisense, Boox, Kobo...).
                    "info" -> result.success(
                        mapOf(
                            "manufacturer" to Build.MANUFACTURER,
                            "brand" to Build.BRAND,
                            "model" to Build.MODEL,
                        )
                    )
                    else -> result.notImplemented()
                }
            }
        val shareChannel = MethodChannel(messenger, "moonleaf/share")
        shares = shareChannel
        shareChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                // The app asks for a link shared before it was ready.
                "take" -> {
                    result.success(pendingShare)
                    pendingShare = null
                }
                else -> result.notImplemented()
            }
        }
        current = this
        val readerChannel = MethodChannel(messenger, "moonleaf/reader")
        reader = readerChannel
        readerChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "volumePages" -> {
                    volumePages = call.arguments as? Boolean ?: false
                    result.success(null)
                }
                // Android ignores the flag while the app isn't on screen.
                "keepScreenOn" -> {
                    if (call.arguments as? Boolean == true) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        val readAloud = MethodChannel(messenger, "moonleaf/readaloud")
        ReadAloudService.onButton = { button ->
            runOnUiThread { readAloud.invokeMethod(button, null) }
        }
        readAloud.setMethodCallHandler { call, result ->
            when (call.method) {
                // Shows or updates the Read Aloud notification.
                "update" -> {
                    askForNotifications()
                    try {
                        ReadAloudService.update(
                            this,
                            call.argument<String>("title") ?: "Reading aloud",
                            call.argument<String>("text") ?: "",
                            call.argument<Boolean>("playing") ?: true,
                        )
                        result.success(true)
                    } catch (e: Exception) {
                        // Android can refuse while the app is in the background.
                        result.success(false)
                    }
                }
                "stop" -> {
                    ReadAloudService.stop(this)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        val channel = MethodChannel(messenger, "moonleaf/background")
        background = channel
        DownloadService.onCancel = { runOnUiThread { channel.invokeMethod("cancel", null) } }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                // Shows or updates the download notification.
                "update" -> {
                    askForNotifications()
                    try {
                        DownloadService.update(
                            this,
                            call.argument<String>("title") ?: "Downloading",
                            call.argument<String>("text") ?: "",
                            call.argument<Int>("done") ?: 0,
                            call.argument<Int>("total") ?: 0,
                        )
                        result.success(true)
                    } catch (e: Exception) {
                        // Android can refuse while the app is in the background.
                        result.success(false)
                    }
                }
                "stop" -> {
                    DownloadService.stop(this)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /**
     * Volume buttons are taken here, before any view sees them. Through
     * Flutter's view they arrive only while that view has Android's focus,
     * which it doesn't always get back when the app returns from the
     * background; the buttons then changed the volume instead.
     */
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val code = event.keyCode
        if (volumePages &&
            (code == KeyEvent.KEYCODE_VOLUME_UP || code == KeyEvent.KEYCODE_VOLUME_DOWN)
        ) {
            // Holding a button keeps turning pages, as with other keys.
            if (event.action == KeyEvent.ACTION_DOWN) {
                reader?.invokeMethod("volume", code == KeyEvent.KEYCODE_VOLUME_UP)
            }
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    override fun onResume() {
        super.onResume()
        deliverShare()
    }

    /** Sends a shared link to the running app. */
    fun deliverShare() {
        val text = pendingShare ?: return
        val channel = shares ?: return
        pendingShare = null
        runOnUiThread { channel.invokeMethod("shared", text) }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        updates?.close()
        updates = null
        if (current == this) current = null
        reader = null
        volumePages = false
        shares = null
        DownloadService.onCancel = null
        ReadAloudService.onButton = null
        ReadAloudService.stop(this)
        background = null
        // The download can't continue without the app; it resumes on launch.
        DownloadService.stop(this)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private var asked = false

    /** Android 13 and later ask before showing the progress notification. */
    private fun askForNotifications() {
        if (asked || Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        asked = true
        if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 7)
        }
    }
}
