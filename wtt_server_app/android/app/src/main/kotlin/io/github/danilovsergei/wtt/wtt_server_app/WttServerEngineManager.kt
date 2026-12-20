package io.github.danilovsergei.wtt.wtt_server_app

import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.chaquo.python.Python
import com.chaquo.python.android.AndroidPlatform
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Shared FlutterEngine & MethodChannel coordinator so background bound-service
 * invocations and manual MainActivity launches share a single WttStreamingServer
 * instance without port conflicts.
 */
object WttServerEngineManager {
    private const val TAG = "WttServerEngineMgr"
    const val ENGINE_ID = "wtt_server_engine"

    private var serverChannel: MethodChannel? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    var shouldBeRunning: Boolean = false
        private set

    @Synchronized
    fun getOrCreateEngine(appContext: Context): FlutterEngine {
        val cached = FlutterEngineCache.getInstance().get(ENGINE_ID)
        if (cached != null) {
            return cached
        }

        if (!Python.isStarted()) {
            Log.i(TAG, "Starting Chaquopy Python platform...")
            Python.start(AndroidPlatform(appContext))
            Log.i(TAG, "Chaquopy Python platform started successfully.")
        }

        val engine = FlutterEngine(appContext)
        registerChannels(appContext, engine)
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
        return engine
    }

    private fun ensureForegroundServiceStarted(appContext: Context) {
        try {
            val serviceIntent = Intent(appContext, WttServerForegroundService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                appContext.startForegroundService(serviceIntent)
            } else {
                appContext.startService(serviceIntent)
            }
        } catch (e: Throwable) {
            Log.e(TAG, "Failed to start service: ${e.message}", e)
        }
    }

    private fun registerChannels(appContext: Context, engine: FlutterEngine) {
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "wtt/server")
        serverChannel = channel

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "startForegroundService" -> {
                    if (WttServerForegroundService.isManuallyStarted) {
                        ensureForegroundServiceStarted(appContext)
                    }
                    result.success(true)
                }
                "stopForegroundService" -> {
                    try {
                        WttServerForegroundService.isManuallyStarted = false
                        shouldBeRunning = false
                        val serviceIntent = Intent(appContext, WttServerForegroundService::class.java)
                        appContext.stopService(serviceIntent)
                        result.success(true)
                    } catch (e: Throwable) {
                        Log.e(TAG, "Failed to stop service: ${e.message}", e)
                        result.success(false)
                    }
                }
                "markManualStart" -> {
                    WttServerForegroundService.isManuallyStarted = true
                    shouldBeRunning = true
                    ensureForegroundServiceStarted(appContext)
                    result.success(true)
                }
                "shouldStartOnBoot" -> {
                    result.success(shouldBeRunning || WttServerForegroundService.isManuallyStarted)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(engine.dartExecutor.binaryMessenger, "wtt/ytdlp").setMethodCallHandler { call, result ->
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

    fun startDartServer(context: Context) {
        shouldBeRunning = true
        val appContext = context.applicationContext
        if (WttServerForegroundService.isManuallyStarted) {
            ensureForegroundServiceStarted(appContext)
        }
        mainHandler.post {
            getOrCreateEngine(appContext)
            if (shouldBeRunning) {
                try {
                    serverChannel?.invokeMethod("startServer", null)
                } catch (e: Throwable) {
                    Log.w(TAG, "invokeMethod startServer warning: ${e.message}")
                }
            }
        }
    }

    fun stopDartServer() {
        shouldBeRunning = false
        mainHandler.post {
            try {
                serverChannel?.invokeMethod("stopServer", null)
            } catch (e: Throwable) {
                Log.w(TAG, "invokeMethod stopServer warning: ${e.message}")
            }
        }
    }
}
