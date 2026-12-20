package com.example.native_surface_view

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import io.flutter.plugin.common.StandardMessageCodec
import java.util.concurrent.atomic.AtomicBoolean

class NativeSurfacePlatformView(
    context: Context,
    id: Int,
    creationParams: Map<String?, Any?>?,
    messenger: BinaryMessenger
) : PlatformView, SurfaceHolder.Callback {
    private val TAG = "NativeSurfaceView"
    private val surfaceView = SurfaceView(context).apply {
        isFocusable = false
        isFocusableInTouchMode = false
        setZOrderMediaOverlay(true)
        holder.addCallback(this@NativeSurfacePlatformView)
    }
    private val channel = MethodChannel(messenger, "wtt_native_surface_" + id)
    private val mainHandler = Handler(Looper.getMainLooper())
    private var widRef: Long = 0
    private val pendingReleases = mutableSetOf<Runnable>()

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getWid" -> {
                    Log.i(TAG, "getWid queried from Dart! Returning: " + widRef)
                    result.success(widRef)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun getView(): View = surfaceView

    override fun surfaceCreated(holder: SurfaceHolder) {
        try {
            cleanupRef()
            val helperClass = Class.forName("com.alexmercerind.mediakitandroidhelper.MediaKitAndroidHelper")
            val newRefMethod = helperClass.getDeclaredMethod("newGlobalObjectRef", Any::class.java)
            newRefMethod.isAccessible = true
            widRef = newRefMethod.invoke(null, holder.surface) as Long
            Log.i(TAG, "Native Surface created! widRef=" + widRef)
            channel.invokeMethod("onSurfaceCreated", mapOf("wid" to widRef))
        } catch (e: Exception) {
            Log.e(TAG, "Failed to obtain native Surface wid", e)
        }
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        Log.i(TAG, "Surface changed: " + width + "x" + height)
        channel.invokeMethod("onSurfaceChanged", mapOf("width" to width, "height" to height))
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        val refToRelease = widRef
        widRef = 0L
        Log.i(TAG, "Surface destroyed! widRef=" + refToRelease)
        if (refToRelease == 0L) {
            try {
                channel.invokeMethod("onSurfaceDestroyed", null)
            } catch (_: Exception) {}
            return
        }

        val released = AtomicBoolean(false)
        lateinit var fallback: Runnable
        lateinit var releaseOnce: () -> Unit
        releaseOnce = {
            if (released.compareAndSet(false, true)) {
                pendingReleases.remove(fallback)
                mainHandler.removeCallbacks(fallback)
                deleteGlobalRef(refToRelease)
            }
        }

        fallback = Runnable { releaseOnce() }
        pendingReleases.add(fallback)
        mainHandler.postDelayed(fallback, 500)

        try {
            channel.invokeMethod("onSurfaceDestroyed", null, object : MethodChannel.Result {
                override fun success(result: Any?) = releaseOnce()
                override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) = releaseOnce()
                override fun notImplemented() = releaseOnce()
            })
        } catch (_: Exception) {
            releaseOnce()
        }
    }

    private fun deleteGlobalRef(ref: Long) {
        if (ref != 0L) {
            try {
                val helperClass = Class.forName("com.alexmercerind.mediakitandroidhelper.MediaKitAndroidHelper")
                val delRefMethod = helperClass.getDeclaredMethod("deleteGlobalObjectRef", Long::class.javaPrimitiveType)
                delRefMethod.isAccessible = true
                delRefMethod.invoke(null, ref)
            } catch (e: Exception) {
                Log.e(TAG, "Failed to release native Surface wid", e)
            }
        }
    }

    private fun cleanupRef() {
        val ref = widRef
        widRef = 0L
        deleteGlobalRef(ref)
    }

    override fun dispose() {
        channel.setMethodCallHandler(null)
        val toFlush = pendingReleases.toList()
        pendingReleases.clear()
        for (r in toFlush) {
            mainHandler.removeCallbacks(r)
            r.run()
        }
        cleanupRef()
        surfaceView.holder.removeCallback(this)
    }
}

class NativeSurfaceViewFactory(private val messenger: BinaryMessenger) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val creationParams = args as? Map<String?, Any?>
        return NativeSurfacePlatformView(context, viewId, creationParams, messenger)
    }
}
