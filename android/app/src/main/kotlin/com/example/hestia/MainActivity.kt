package com.example.hestia

import android.app.KeyguardManager
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.os.Process
import android.os.SystemClock
import android.util.Log
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        record("onCreate", intent)
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        record("onNewIntent", intent)
        super.onNewIntent(intent)
    }

    // Native timeline of how the activity was reached, before Dart runs:
    // wall-clock time, ms since this process started, the intent action and
    // the notification actionId (only that, never other extras).
    private fun record(name: String, intent: Intent?) {
        val sinceProcessStart =
            SystemClock.elapsedRealtime() - Process.getStartElapsedRealtime()
        val line = "native $name at=${System.currentTimeMillis()} " +
            "processAgeMs=$sinceProcessStart " +
            "action=${intent?.action ?: "none"} " +
            "actionId=${intent?.getStringExtra("actionId") ?: "none"} " +
            "extraKeys=${intent?.extras?.keySet()?.joinToString(",") ?: "none"}"
        Log.i("HestiaLaunch", line)
        synchronized(nativeEvents) { nativeEvents.add(line) }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // How this activity was started and whether the phone is
                    // locked right now. Diagnostics only.
                    "launchInfo" -> {
                        val keyguard = getSystemService(KEYGUARD_SERVICE) as KeyguardManager
                        val power = getSystemService(POWER_SERVICE) as PowerManager
                        val flags = intent?.flags ?: 0
                        result.success(
                            mapOf(
                                "action" to (intent?.action ?: "none"),
                                "keyguardLocked" to keyguard.isKeyguardLocked,
                                "interactive" to power.isInteractive,
                                "fromHistory" to
                                    (flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0),
                                "actionId" to intent?.getStringExtra("actionId"),
                                "payload" to intent?.getStringExtra("payload"),
                                "nativeEvents" to
                                    synchronized(nativeEvents) { nativeEvents.toList() },
                            ),
                        )
                    }
                    // Lets the incoming call screen show over the lock screen and
                    // wake the display, and ONLY while it is on screen (the rest of
                    // the app must stay behind the lock).
                    "setShowOverLockscreen" -> {
                        val on = call.argument<Boolean>("on") ?: false
                        runOnUiThread {
                            if (Build.VERSION.SDK_INT >= 27) {
                                setShowWhenLocked(on)
                                setTurnScreenOn(on)
                            } else {
                                val flags = WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                                    WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
                                if (on) window.addFlags(flags) else window.clearFlags(flags)
                            }
                        }
                        result.success(null)
                    }
                    // The system "Share" menu.
                    "shareText" -> {
                        val send = Intent(Intent.ACTION_SEND)
                            .setType("text/plain")
                            .putExtra(Intent.EXTRA_TEXT, call.argument<String>("text") ?: "")
                        startActivity(Intent.createChooser(send, null))
                        result.success(null)
                    }
                    // Keeps the screen on while a video call is running.
                    "setKeepScreenOn" -> {
                        val on = call.argument<Boolean>("on") ?: false
                        runOnUiThread {
                            if (on) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    companion object {
        private const val CHANNEL = "hestia/system"
        private val nativeEvents = mutableListOf<String>()
    }
}
