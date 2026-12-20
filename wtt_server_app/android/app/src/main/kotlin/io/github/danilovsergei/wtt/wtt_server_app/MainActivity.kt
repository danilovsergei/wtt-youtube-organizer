package io.github.danilovsergei.wtt.wtt_server_app

import android.content.Context
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        // Initialize the shared engine before super.onCreate attaches to FlutterEngineCache.
        WttServerForegroundService.isManuallyStarted = true
        WttServerEngineManager.getOrCreateEngine(applicationContext)
        super.onCreate(savedInstanceState)
        WttServerEngineManager.startDartServer(applicationContext)
    }

    override fun provideFlutterEngine(context: Context): FlutterEngine {
        return WttServerEngineManager.getOrCreateEngine(context.applicationContext)
    }

    override fun shouldDestroyEngineWithHost(): Boolean = false
}
