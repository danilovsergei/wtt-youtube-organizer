package io.github.danilovsergei.wtt.wtt_server_app

import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.util.Log
import com.chaquo.python.Python
import com.chaquo.python.android.AndroidPlatform
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class MainActivity : FlutterActivity() {
    private val TAG = "WttServerMainActivity"

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (!Python.isStarted()) {
            Log.i(TAG, "Starting Chaquopy Python platform...")
            Python.start(AndroidPlatform(this))
            Log.i(TAG, "Chaquopy Python platform started successfully.")
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "wtt/server").setMethodCallHandler { call, result ->
            when (call.method) {
                "startForegroundService" -> {
                    try {
                        val serviceIntent = Intent(this, WttServerForegroundService::class.java)
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(serviceIntent)
                        } else {
                            startService(serviceIntent)
                        }
                        result.success(true)
                    } catch (e: Throwable) {
                        Log.e(TAG, "Failed to start service: ${e.message}", e)
                        result.success(false)
                    }
                }
                "stopForegroundService" -> {
                    try {
                        val serviceIntent = Intent(this, WttServerForegroundService::class.java)
                        stopService(serviceIntent)
                        result.success(true)
                    } catch (e: Throwable) {
                        Log.e(TAG, "Failed to stop service: ${e.message}", e)
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "wtt/ytdlp").setMethodCallHandler { call, result ->
            when (call.method) {
                "getVideoStreamMetadata" -> {
                    val youtubeId = call.argument<String>("youtubeId")
                    if (youtubeId.isNullOrEmpty()) {
                        result.error("INVALID_ARGUMENT", "youtubeId is required", null)
                        return@setMethodCallHandler
                    }

                    CoroutineScope(Dispatchers.IO).launch {
                        try {
                            val py = Python.getInstance()
                            val pyModule = py.getModule("ytdlp_runner")
                            val jsonString = pyModule.callAttr("extract_stream_metadata", youtubeId).toString()
                            withContext(Dispatchers.Main) {
                                result.success(jsonString)
                            }
                        } catch (e: Exception) {
                            Log.e(TAG, "Chaquopy extraction failed for $youtubeId: ${e.message}", e)
                            withContext(Dispatchers.Main) {
                                result.error("EXTRACTION_FAILED", e.localizedMessage, null)
                            }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
}
