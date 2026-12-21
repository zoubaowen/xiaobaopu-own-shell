package com.xiaobaokeji.xbp_shell

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var bgChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "xbp_shell/tts_bg")
        bgChannel = channel
        OwnTtsBackgroundService.actionSink = { action ->
            runOnUiThread { channel.invokeMethod("action", action) }
        }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "update" -> {
                    if (Build.VERSION.SDK_INT >= 33 &&
                        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                        PackageManager.PERMISSION_GRANTED
                    ) {
                        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1001)
                    }
                    val intent = Intent(this, OwnTtsBackgroundService::class.java).apply {
                        action = OwnTtsBackgroundService.ACTION_UPDATE
                        putExtra("title", call.argument<String>("title") ?: "")
                        putExtra("episode", call.argument<String>("episode") ?: "")
                        putExtra("playing", call.argument<Boolean>("playing") ?: false)
                        putExtra("hasPrev", call.argument<Boolean>("hasPrev") ?: false)
                        putExtra("hasNext", call.argument<Boolean>("hasNext") ?: false)
                    }
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(intent)
                        } else {
                            startService(intent)
                        }
                    } catch (_: Exception) {
                        // 后台启动限制等情况：通知不可用不影响前台朗读。
                    }
                    result.success(null)
                }
                "stop" -> {
                    stopService(Intent(this, OwnTtsBackgroundService::class.java))
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        OwnTtsBackgroundService.actionSink = null
        bgChannel?.setMethodCallHandler(null)
        bgChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
