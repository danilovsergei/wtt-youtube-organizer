package com.example.flutter_app

import io.flutter.embedding.android.FlutterActivityLaunchConfigs
import io.flutter.embedding.engine.FlutterShellArgs
import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.Settings
import android.util.Log
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.PrintWriter
import java.io.StringWriter
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {
    companion object {
        init {
            if (BuildConfig.ALLOW_SIDELOAD) {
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

        private val uncaughtHandlerInstalled = AtomicBoolean(false)
        private const val MAX_CRASH_LOG_CHARS = 32 * 1024
        private const val MAX_EXIT_TRACE_BYTES = 8192

        fun installUncaughtExceptionHandler(appContext: Context) {
            if (!uncaughtHandlerInstalled.compareAndSet(false, true)) return
            val previousHandler = Thread.getDefaultUncaughtExceptionHandler()
            Thread.setDefaultUncaughtExceptionHandler { thread, throwable ->
                try {
                    val sw = StringWriter()
                    PrintWriter(sw).use { pw ->
                        throwable.printStackTrace(pw)
                    }
                    val fmt = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply {
                        timeZone = TimeZone.getTimeZone("UTC")
                    }
                    val report = buildString {
                        appendLine("Timestamp: ${fmt.format(Date())}")
                        appendLine("Source: AndroidJVM")
                        appendLine("Thread: ${thread.name}")
                        appendLine("Exception: ${throwable.javaClass.name}: ${throwable.message ?: ""}")
                        appendLine("StackTrace:")
                        append(sw.toString())
                    }
                    val capped = if (report.length > MAX_CRASH_LOG_CHARS) {
                        report.substring(0, MAX_CRASH_LOG_CHARS) + "\n... [truncated]"
                    } else {
                        report
                    }
                    val crashFile = File(appContext.filesDir, "last_crash.log")
                    crashFile.parentFile?.mkdirs()
                    crashFile.writeText(capped, Charsets.UTF_8)
                } catch (_: Throwable) {
                    // Best-effort crash persistence must never mask the default handler
                } finally {
                    previousHandler?.uncaughtException(thread, throwable)
                }
            }
        }

        private fun exitReasonName(reason: Int): String {
            return when (reason) {
                ApplicationExitInfo.REASON_EXIT_SELF -> "EXIT_SELF"
                ApplicationExitInfo.REASON_SIGNALED -> "SIGNALED"
                ApplicationExitInfo.REASON_LOW_MEMORY -> "LOW_MEMORY"
                ApplicationExitInfo.REASON_CRASH -> "CRASH"
                ApplicationExitInfo.REASON_CRASH_NATIVE -> "CRASH_NATIVE"
                ApplicationExitInfo.REASON_ANR -> "ANR"
                ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> "INITIALIZATION_FAILURE"
                ApplicationExitInfo.REASON_PERMISSION_CHANGE -> "PERMISSION_CHANGE"
                ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "EXCESSIVE_RESOURCE_USAGE"
                ApplicationExitInfo.REASON_USER_REQUESTED -> "USER_REQUESTED"
                ApplicationExitInfo.REASON_USER_STOPPED -> "USER_STOPPED"
                ApplicationExitInfo.REASON_DEPENDENCY_DIED -> "DEPENDENCY_DIED"
                ApplicationExitInfo.REASON_OTHER -> "OTHER"
                ApplicationExitInfo.REASON_UNKNOWN -> "UNKNOWN"
                14 -> "FREEZER"
                15 -> "PACKAGE_STATE_CHANGE"
                16 -> "PACKAGE_UPDATED"
                else -> "REASON_$reason"
            }
        }

        fun shouldDisableImpeller(isTv: Boolean, eglHardware: String, vulkanHardware: String): Boolean {
            return eglHardware.contains("powervr", ignoreCase = true) || (isTv && vulkanHardware.isBlank())
        }

        private fun readSystemProperty(key: String): String {
            return try {
                val cls = Class.forName("android.os.SystemProperties")
                val getMethod = cls.getMethod("get", String::class.java, String::class.java)
                getMethod.invoke(null, key, "") as? String ?: ""
            } catch (_: Throwable) {
                ""
            }
        }
    }

    private var settingsChannel: MethodChannel? = null
    private var networkEventSink: EventChannel.EventSink? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var lastReportedNetworkType: String? = null
    private var serverServiceBound = false
    private val mainLooperHandler = Handler(Looper.getMainLooper())
    private val serverServiceConnection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
            Log.i("MainActivity", "Bound to WttServerForegroundService")
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            Log.i("MainActivity", "WttServerForegroundService disconnected")
            unbindServerServiceSafely()
            notifyBoundServerDisconnected()
        }

        override fun onBindingDied(name: ComponentName?) {
            Log.w("MainActivity", "WttServerForegroundService binding died")
            unbindServerServiceSafely()
            notifyBoundServerDisconnected()
        }

        override fun onNullBinding(name: ComponentName?) {
            Log.w("MainActivity", "WttServerForegroundService returned null IBinder")
            unbindServerServiceSafely()
            notifyBoundServerDisconnected()
        }
    }

    private fun notifyBoundServerDisconnected() {
        mainLooperHandler.post {
            try {
                settingsChannel?.invokeMethod("onBoundServerDisconnected", null)
            } catch (_: Throwable) {}
        }
    }

    private fun currentNetworkType(): String {
        return try {
            val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                ?: return "none"
            val activeNetwork = cm.activeNetwork ?: return "none"
            val caps = cm.getNetworkCapabilities(activeNetwork) ?: return "none"
            when {
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "vpn"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
                else -> "none"
            }
        } catch (_: Throwable) {
            "none"
        }
    }

    private fun unbindServerServiceSafely() {
        if (serverServiceBound) {
            serverServiceBound = false
            try {
                applicationContext.unbindService(serverServiceConnection)
            } catch (e: Throwable) {
                Log.w("MainActivity", "unbindServerService warning: ${e.message}")
            }
        }
    }

    private fun unregisterNetworkCallbackSafely() {
        val cb = networkCallback ?: return
        networkCallback = null
        try {
            val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            cm?.unregisterNetworkCallback(cb)
        } catch (e: Throwable) {
            Log.w("MainActivity", "unregisterNetworkCallback warning: ${e.message}")
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        installUncaughtExceptionHandler(applicationContext)
    }

    override fun onDestroy() {
        unbindServerServiceSafely()
        unregisterNetworkCallbackSafely()
        super.onDestroy()
    }

    override fun getFlutterShellArgs(): FlutterShellArgs {
        val args = super.getFlutterShellArgs()
        val isTv = packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
        val egl = readSystemProperty("ro.hardware.egl")
        val vulkan = readSystemProperty("ro.hardware.vulkan")
        if (shouldDisableImpeller(isTv, egl, vulkan)) {
            Log.i("MainActivity", "Disabling Impeller on PowerVR/non-Vulkan TV GPU (egl=$egl, vulkan=$vulkan, isTv=$isTv)")
            args.remove(FlutterShellArgs.ARG_ENABLE_IMPELLER)
            args.add(FlutterShellArgs.ARG_DISABLE_IMPELLER)
        }
        return args
    }

    override fun getBackgroundMode(): FlutterActivityLaunchConfigs.BackgroundMode {
        return FlutterActivityLaunchConfigs.BackgroundMode.transparent
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "wtt/settings")
        settingsChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getFilesDir" -> result.success(applicationContext.filesDir.absolutePath)
                "getHistoricalExitReasons" -> {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
                        result.success(emptyList<Map<String, Any?>>())
                        return@setMethodCallHandler
                    }
                    val maxCount = (call.argument<Int>("maxCount") ?: 5).coerceIn(1, 10)
                    val mainHandler = Handler(Looper.getMainLooper())
                    Thread {
                        val entries = mutableListOf<Map<String, Any?>>()
                        try {
                            val am = applicationContext.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
                            val reasons = am?.getHistoricalProcessExitReasons(
                                applicationContext.packageName,
                                0,
                                maxCount
                            ) ?: emptyList()
                            for (info in reasons) {
                                var traceSnippet = ""
                                try {
                                    info.traceInputStream?.use { stream ->
                                        val buf = ByteArray(MAX_EXIT_TRACE_BYTES)
                                        var total = 0
                                        while (total < buf.size) {
                                            val n = stream.read(buf, total, buf.size - total)
                                            if (n <= 0) break
                                            total += n
                                        }
                                        if (total > 0) {
                                            traceSnippet = String(buf, 0, total, Charsets.UTF_8).trim()
                                        }
                                    }
                                } catch (_: Throwable) {}
                                entries.add(
                                    mapOf(
                                        "timestampMs" to info.timestamp,
                                        "pid" to info.pid,
                                        "reasonCode" to info.reason,
                                        "reason" to exitReasonName(info.reason),
                                        "status" to info.status,
                                        "importance" to info.importance,
                                        "pssKb" to info.pss,
                                        "rssKb" to info.rss,
                                        "description" to (info.description ?: ""),
                                        "traceSnippet" to traceSnippet
                                    )
                                )
                            }
                        } catch (e: Throwable) {
                            Log.w("MainActivity", "Failed to query historical exit reasons: ${e.message}")
                        }
                        mainHandler.post { result.success(entries) }
                    }.start()
                }
                "getDeviceUpdateTarget" -> {
                    val isTv = packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
                    val primaryAbi = Build.SUPPORTED_ABIS.firstOrNull() ?: ""
                    result.success(mapOf(
                        "isTv" to isTv,
                        "abi" to primaryAbi
                    ))
                }
                "getServerVersionDetails" -> {
                    if (!BuildConfig.ALLOW_SIDELOAD) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    try {
                        val pkgInfo = applicationContext.packageManager.getPackageInfo("io.github.danilovsergei.wtt.server", 0)
                        val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                            pkgInfo.longVersionCode.toString()
                        } else {
                            pkgInfo.versionCode.toString()
                        }
                        val versionName = pkgInfo.versionName ?: "1.0.0"
                        val installEpochSeconds = (pkgInfo.lastUpdateTime / 1000L).toString()
                        result.success(mapOf(
                            "versionName" to versionName,
                            "buildNumber" to versionCode,
                            "installTimestamp" to installEpochSeconds
                        ))
                    } catch (e: Exception) {
                        result.success(null)
                    }
                }
                "isServerInstalled" -> {
                    if (!BuildConfig.ALLOW_SIDELOAD) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    try {
                        applicationContext.packageManager.getPackageInfo("io.github.danilovsergei.wtt.server", 0)
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                "launchServerApp" -> {
                    if (!BuildConfig.ALLOW_SIDELOAD) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    try {
                        val intent = applicationContext.packageManager.getLaunchIntentForPackage("io.github.danilovsergei.wtt.server")
                        if (intent != null) {
                            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(intent)
                            result.success(true)
                        } else {
                            result.success(false)
                        }
                    } catch (e: Exception) {
                        result.error("LAUNCH_FAILED", e.message, null)
                    }
                }
                "getNetworkType" -> result.success(currentNetworkType())
                "startBoundLocalServer" -> {
                    if (!BuildConfig.ALLOW_SIDELOAD) {
                        result.success("DISABLED")
                        return@setMethodCallHandler
                    }
                    if (serverServiceBound) {
                        result.success("BOUND")
                        return@setMethodCallHandler
                    }
                    try {
                        val intent = Intent("io.github.danilovsergei.wtt.server.ACTION_BIND_LOCAL").apply {
                            component = ComponentName(
                                "io.github.danilovsergei.wtt.server",
                                "io.github.danilovsergei.wtt.wtt_server_app.WttServerForegroundService"
                            )
                        }
                        val bound = applicationContext.bindService(
                            intent,
                            serverServiceConnection,
                            Context.BIND_AUTO_CREATE
                        )
                        serverServiceBound = bound
                        result.success(if (bound) "BOUND" else "FAILED")
                    } catch (e: SecurityException) {
                        Log.w("MainActivity", "Bind SecurityException (legacy server APK?): ${e.message}")
                        serverServiceBound = false
                        result.success("SECURITY_ERROR")
                    } catch (e: Throwable) {
                        Log.w("MainActivity", "Bind local server failed: ${e.message}")
                        serverServiceBound = false
                        result.success("FAILED")
                    }
                }
                "stopBoundLocalServer" -> {
                    if (!BuildConfig.ALLOW_SIDELOAD) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    unbindServerServiceSafely()
                    result.success(true)
                }
                "installApk" -> {
                    if (!BuildConfig.ALLOW_SIDELOAD) {
                        result.error("UNSUPPORTED", "APK installation is disabled in Play Store builds", null)
                        return@setMethodCallHandler
                    }
                    val filePath = call.argument<String>("filePath")
                    if (filePath == null) {
                        result.error("INVALID_PATH", "filePath is required", null)
                        return@setMethodCallHandler
                    }
                    val file = File(filePath)
                    if (!file.exists()) {
                        result.error("FILE_NOT_FOUND", "File does not exist: $filePath", null)
                        return@setMethodCallHandler
                    }

                    // Check if permission to install unknown apps is granted
                    val canInstall = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        packageManager.canRequestPackageInstalls()
                    } else {
                        true
                    }

                    if (!canInstall) {
                        Log.i("MainActivity", "Install permission not yet granted, opening Settings")
                        val settingsIntent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES).apply {
                            data = Uri.parse("package:${applicationContext.packageName}")
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(settingsIntent)
                        result.success("NEEDS_PERMISSION")
                        return@setMethodCallHandler
                    }

                    try {
                        val contentUri = FileProvider.getUriForFile(
                            this,
                            "${applicationContext.packageName}.fileprovider",
                            file
                        )

                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(contentUri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            putExtra(Intent.EXTRA_NOT_UNKNOWN_SOURCE, true)
                        }

                        // Explicitly grant read URI permission to all activities that can handle the intent
                        val resolvedActivities = packageManager.queryIntentActivities(intent, PackageManager.MATCH_DEFAULT_ONLY)
                        for (resolveInfo in resolvedActivities) {
                            val targetPackage = resolveInfo.activityInfo.packageName
                            grantUriPermission(targetPackage, contentUri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }

                        startActivity(intent)
                        result.success("INSTALLING")
                    } catch (e: Exception) {
                        Log.e("MainActivity", "Failed to launch package installer: ${e.message}", e)
                        result.error("INSTALL_FAILED", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        val mainHandler = Handler(Looper.getMainLooper())
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "wtt/network_events").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    networkEventSink = events
                    unregisterNetworkCallbackSafely()
                    lastReportedNetworkType = currentNetworkType()
                    val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                        ?: return
                    val cb = object : ConnectivityManager.NetworkCallback() {
                        private fun dispatchCurrentType() {
                            val type = currentNetworkType()
                            if (type != lastReportedNetworkType) {
                                lastReportedNetworkType = type
                                mainHandler.post { networkEventSink?.success(type) }
                            }
                        }

                        override fun onAvailable(network: Network) = dispatchCurrentType()
                        override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) = dispatchCurrentType()
                        override fun onLost(network: Network) = dispatchCurrentType()
                    }
                    networkCallback = cb
                    try {
                        cm.registerDefaultNetworkCallback(cb)
                    } catch (e: Throwable) {
                        Log.w("MainActivity", "Failed to register network callback: ${e.message}")
                    }
                }

                override fun onCancel(arguments: Any?) {
                    networkEventSink = null
                    unregisterNetworkCallbackSafely()
                }
            }
        )
    }
}
