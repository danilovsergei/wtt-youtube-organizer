package com.example.flutter_app

import io.flutter.embedding.android.FlutterActivityLaunchConfigs
import android.os.Bundle
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        init {
            val libs = listOf(
                "c++_shared",
                "avutil",
                "swscale",
                "swresample",
                "avcodec",
                "avformat",
                "avfilter",
                "avdevice",
                "mpv",
                "mediakitandroidhelper"
            )
            for (lib in libs) {
                try {
                    System.loadLibrary(lib)
                    Log.i("MainActivity", "Pre-loaded native library: lib$lib.so")
                } catch (e: Throwable) {
                    Log.w("MainActivity", "Pre-load lib$lib.so: ${e.message}")
                }
            }
        }
    }

    override fun getBackgroundMode(): FlutterActivityLaunchConfigs.BackgroundMode {
        return FlutterActivityLaunchConfigs.BackgroundMode.transparent
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "wtt/settings").setMethodCallHandler { call, result ->
            when (call.method) {
                "getFilesDir" -> result.success(applicationContext.filesDir.absolutePath)
                else -> result.notImplemented()
            }
        }
    }
}
