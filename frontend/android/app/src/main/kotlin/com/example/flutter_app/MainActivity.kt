package com.example.flutter_app

import io.flutter.embedding.android.FlutterActivityLaunchConfigs
import android.os.Build
import android.os.Bundle
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import android.util.Log
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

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
                "getServerVersionDetails" -> {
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
                    try {
                        applicationContext.packageManager.getPackageInfo("io.github.danilovsergei.wtt.server", 0)
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                "launchServerApp" -> {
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
                "installApk" -> {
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
    }
}
