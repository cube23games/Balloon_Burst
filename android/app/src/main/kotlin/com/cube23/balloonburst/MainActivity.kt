package com.cube23.balloonburst

import android.app.Activity
import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.ComponentName
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterSurfaceView
import io.flutter.embedding.android.FlutterTextureView
import io.flutter.embedding.android.RenderMode
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executor

class MainActivity : FlutterActivity() {
    private val lifecycleChannelName = "com.cube23.balloonburst/lifecycle"
    private val qaWindowChannelName = "com.cube23.balloonburst/qa_window_frames"
    private var qaWindowChannel: MethodChannel? = null
    private var qaWindowProbe: QaWindowFrameMetrics? = null
    private var qaCadenceWindowProbe: QaCadenceWindowProbe? = null
    private var lifecycleChannel: MethodChannel? = null
    private var sentPaused = false
    private var qaLabOwnsKeepScreenOn = false
    private var nativeGraphicsResult: MethodChannel.Result? = null
    private val nativeGraphicsRequest = 4512
    // TJ-45N: QA trace markers only; no per-frame listeners or new scheduling.
    private var qaSlowFrameMarkers = 0
    private val qaMaxSlowFrameMarkers = 32

    private val mainHandler = Handler(Looper.getMainLooper())
    private val screenCaptureExecutor = Executor { command ->
        mainHandler.post(command)
    }

    private var focusPauseRunnable: Runnable? = null
    private var screenCaptureCallback: Activity.ScreenCaptureCallback? = null
    private var screenshotObserver: ContentObserver? = null

    private var suppressFocusPauseUntilMs = 0L

    private val focusPauseDelayMs = 250L
    private val screenshotSuppressMs = 2600L

    // Immutable packaged QA configuration; ordinary builds defer to Flutter.
    private fun qaTextureRequested(): Boolean {
        @Suppress("DEPRECATION")
        val info = packageManager.getApplicationInfo(packageName, PackageManager.GET_META_DATA)
        return info.metaData?.getBoolean("com.cube23.balloonburst.QaTextureView", false) == true
    }

    // Select once per Activity, before Flutter creates its rendering view.
    // No persisted preference, Intent extra or per-frame decision.
    private val surfacePolicy by lazy {
        @Suppress("DEPRECATION")
        val info = packageManager.getApplicationInfo(packageName, PackageManager.GET_META_DATA)
        ReleaseRenderSurfacePolicy.select(
            qaTextureRequested(),
            info.metaData?.getBoolean("com.cube23.balloonburst.ReleaseTexturePolicy", false) == true,
            Build.MANUFACTURER, Build.MODEL, Build.VERSION.SDK_INT
        )
    }

    override fun getRenderMode(): RenderMode =
        if (surfacePolicy.useTexture()) RenderMode.texture else super.getRenderMode()

    // Inspect the installed view hierarchy, not the requested render mode.
    // Called outside the measured interval; no frame listener is installed.
    private fun qaRenderSurfaceSnapshot(): Map<String, Any> {
        val matches = mutableListOf<View>()
        fun visit(view: View) {
            if (view is FlutterSurfaceView || view is FlutterTextureView) matches.add(view)
            if (view is ViewGroup) {
                for (i in 0 until view.childCount) visit(view.getChildAt(i))
            }
        }
        visit(window.decorView)
        val view = matches.singleOrNull()
        val actual = when {
            view is FlutterSurfaceView && view.isAttachedToWindow &&
                view.holder.surface.isValid -> "surfaceView"
            view is FlutterTextureView && view.isAttachedToWindow &&
                view.isAvailable -> "textureView"
            else -> "unverified"
        }
        return mapOf(
            "observedSurface" to actual,
            "matchingViewCount" to matches.size,
            "scope" to "attachedViewAfterDrain",
            "manifestTextureRequested" to qaTextureRequested(),
            "surfacePolicy" to surfacePolicy.name
        )
    }

    // QA TextureView lab only; never change the system timeout preference.
    // If another owner already set this window flag, leave it untouched.
    private fun releaseQaLabScreenAwake() {
        if (qaLabOwnsKeepScreenOn) {
            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            qaLabOwnsKeepScreenOn = false
        }
    }

    private fun setQaLabScreenAwake(enabled: Boolean): Boolean {
        if (!enabled) {
            releaseQaLabScreenAwake()
            return true
        }
        if (!qaTextureRequested() || !hasWindowFocus() || isFinishing || isDestroyed) return false
        val flag = WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
        if ((window.attributes.flags and flag) == 0) {
            window.addFlags(flag)
            qaLabOwnsKeepScreenOn = true
        }
        return (window.attributes.flags and flag) != 0
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        lifecycleChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            lifecycleChannelName
        )

        lifecycleChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "getDeviceDiagnostics" -> result.success(buildDeviceDiagnostics())
                "getQaRenderSurface" -> result.success(qaRenderSurfaceSnapshot())
                // B20h: bounded, QA-only trace receipt. No frame scheduling.
                "traceQaParityBoundary" -> {
                    val args = call.arguments as? Map<*, *>
                    val token = args?.get("token") as? String
                    val boundary = args?.get("boundary") as? String
                    if (!qaTextureRequested() || token == null ||
                        !token.matches(Regex("[0-9]{1,20}")) ||
                        (boundary != "start" && boundary != "stop")) {
                        result.success(mapOf("status" to "rejected"))
                    } else {
                        result.success(QaParityTraceBoundary.capture("flutter", token, boundary ?: error("missing boundary")))
                    }
                }
                "setQaLabKeepScreenOn" -> result.success(setQaLabScreenAwake(call.arguments == true))
                // Packaged TextureView QA only. A session token prevents a
                // delayed shutdown from touching a subsequent lab.
                "startQaCadenceWindow" -> {
                    val session = (call.arguments as? Number)?.toLong() ?: -1L
                    if (!qaTextureRequested() || session <= 0L ||
                        !hasWindowFocus() || isFinishing || isDestroyed) {
                        result.success("qaUnavailable")
                    } else {
                        qaCadenceWindowProbe?.stop("replaced")
                        val probe = QaCadenceWindowProbe(session, window, this)
                        qaCadenceWindowProbe = probe
                        result.success(probe.start())
                    }
                }
                "markQaCadenceWindow" -> {
                    val args = call.arguments as? Map<*, *>
                    val session = (args?.get("session") as? Number)?.toLong()
                    val phase = (args?.get("phase") as? Number)?.toInt()
                    val open = args?.get("open") as? Boolean
                    val probe = qaCadenceWindowProbe
                    result.success(probe != null && probe.session == session &&
                        phase != null && open != null && probe.mark(phase, open))
                }
                "finishQaCadenceWindow" -> {
                    val session = (call.arguments as? Number)?.toLong()
                    val probe = qaCadenceWindowProbe
                    if (probe != null && probe.session == session) {
                        qaCadenceWindowProbe = null
                        result.success(probe.finish())
                    } else {
                        result.success(mapOf("status" to "noMatchingSession"))
                    }
                }
                "cancelQaCadenceWindow" -> {
                    val session = (call.arguments as? Number)?.toLong()
                    val probe = qaCadenceWindowProbe
                    if (probe != null && probe.session == session) {
                        probe.stop("cancelled")
                        qaCadenceWindowProbe = null
                    }
                    result.success(null)
                }
                "launchQaNativeGraphics" -> {
                    // The component is absent from every non-benchmark APK.
                    // A Dart flag or an externally supplied Intent is not a gate.
                    val component = ComponentName(this, QaNativeGraphicsActivity::class.java)
                    val permitted = try {
                        @Suppress("DEPRECATION")
                        val info = packageManager.getActivityInfo(component, 0)
                        info.enabled && !info.exported
                    } catch (_: PackageManager.NameNotFoundException) {
                        false
                    }
                    val provenance = call.arguments as? String
                    if (!permitted || provenance == null || provenance.length > 2048) {
                        result.error("qa-disabled", "Native graphics probe unavailable", null)
                    } else if (nativeGraphicsResult != null || !hasWindowFocus()) {
                        result.error("qa-busy", "Native graphics probe already launching", null)
                    } else {
                        nativeGraphicsResult = result
                        try {
                            @Suppress("DEPRECATION")
                            startActivityForResult(Intent().setComponent(component)
                                .putExtra("provenance", provenance), nativeGraphicsRequest)
                        } catch (e: Exception) {
                            nativeGraphicsResult = null
                            result.error("qa-launch", e.message, null)
                        }
                    }
                }
                "getQaFrameClockAnchor" -> result.success(
                    mapOf(
                        // System.nanoTime is the native monotonic-clock anchor.
                        // elapsedRealtimeNanos uses the boot-time clock.
                        "monotonicNs" to System.nanoTime(),
                        "boottimeNs" to SystemClock.elapsedRealtimeNanos()
                    )
                )
                // TJ-45L: only invoked in its dedicated QA APK, nine
                // times at run start and nine times on report export.
                // Passive trace marker; never requests an Android frame.
                "resetQaSlowFrameMarkers" -> {
                    qaSlowFrameMarkers = 0
                    result.success(null)
                }
                "traceQaSlowFrame" -> {
                    val args = call.arguments as? Map<*, *>
                    val frameId = (args?.get("frameId") as? Number)?.toLong() ?: -1L
                    val waitUs = (args?.get("requestToBeginUs") as? Number)?.toLong() ?: -1L
                    val nativeReceiptBootNs = SystemClock.elapsedRealtimeNanos()
                    var status = "rejected"
                    if (frameId > 0L && waitUs >= 35714L &&
                        qaSlowFrameMarkers < qaMaxSlowFrameMarkers) {
                        qaSlowFrameMarkers++
                        // Trace.isEnabled() reports whether app tracing is enabled,
                        // not whether Perfetto ultimately retained this section.
                        val traceEnabled = android.os.Trace.isEnabled()
                        if (traceEnabled) {
                            // IPC receipt breadcrumb only, never presentation.
                            android.os.Trace.beginSection("TJ45N_f${frameId}_w${waitUs}")
                            android.os.Trace.endSection()
                            status = "emitted"
                        } else {
                            status = "disabled"
                        }
                    }
                    result.success(mapOf(
                        "status" to status,
                        "frameId" to frameId,
                        "nativeReceiptBootNs" to nativeReceiptBootNs
                    ))
                }
                "getQaNativeHandoffClockAnchor" -> {
                    android.os.Trace.beginSection("TJ45L_clock_anchor")
                    try {
                        val monoBefore = System.nanoTime()
                        val boot = SystemClock.elapsedRealtimeNanos()
                        val monoAfter = System.nanoTime()
                        result.success(
                            mapOf(
                                "monoBeforeNs" to monoBefore,
                                "boottimeNs" to boot,
                                "monoAfterNs" to monoAfter
                            )
                        )
                    } finally {
                        android.os.Trace.endSection()
                    }
                }
                else -> result.notImplemented()
            }
        }

        // Registration alone adds no frame listener. Only the QA Dart flag
        // invokes "start" during a measured game session.
        qaWindowChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger, qaWindowChannelName
        )
        qaWindowChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    val probe = qaWindowProbe ?: QaWindowFrameMetrics(window).also {
                        qaWindowProbe = it
                    }
                    result.success(probe.start())
                }
                "snapshot" -> result.success(
                    qaWindowProbe?.snapshot() ?: "qaAndroidWindowFrameProbe: not-started"
                )
                "stop" -> {
                    qaWindowProbe?.stop()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    @Deprecated("Activity result bridge for the isolated QA activity")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == nativeGraphicsRequest) {
            val pending = nativeGraphicsResult
            nativeGraphicsResult = null
            pending?.success(resultCode == Activity.RESULT_OK)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        qaCadenceWindowProbe?.stop("engineDetached")
        qaCadenceWindowProbe = null
        releaseQaLabScreenAwake()
        nativeGraphicsResult?.error("qa-detached", "Flutter engine detached", null)
        nativeGraphicsResult = null
        qaWindowProbe?.stop()
        qaWindowChannel?.setMethodCallHandler(null)
        qaWindowChannel = null
        lifecycleChannel?.setMethodCallHandler(null)
        lifecycleChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onStart() {
        super.onStart()
        registerScreenshotExceptionSources()
    }

    override fun onStop() {
        unregisterScreenshotExceptionSources()
        super.onStop()
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        sendNativeDebug("onUserLeaveHint")
        cancelFocusPause()
        sendNativePause("userLeaveHint")
    }

    override fun onPause() {
        qaCadenceWindowProbe?.stop("activityPaused")
        releaseQaLabScreenAwake()
        super.onPause()
        sendNativeDebug("onPause")
        cancelFocusPause()
        sendNativePause("onPause")
    }

    override fun onResume() {
        super.onResume()
        sendNativeDebug("onResume")
        cancelFocusPause()
        sendNativeResume()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)

        sendNativeDebug("windowFocusChanged=$hasFocus")

        if (hasFocus) {
            cancelFocusPause()
            sendNativeResume()
            return
        }

        scheduleFocusPause()
    }

    private fun registerScreenshotExceptionSources() {
        registerScreenCaptureCallbackIfAvailable()
        registerScreenshotMediaObserver()
    }

    private fun unregisterScreenshotExceptionSources() {
        unregisterScreenCaptureCallbackIfAvailable()
        unregisterScreenshotMediaObserver()
    }

    private fun registerScreenCaptureCallbackIfAvailable() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return
        if (screenCaptureCallback != null) return

        try {
            val callback = Activity.ScreenCaptureCallback {
                markScreenshotException("screenCaptureCallback")
            }

            screenCaptureCallback = callback
            registerScreenCaptureCallback(screenCaptureExecutor, callback)
        } catch (_: Throwable) {
            screenCaptureCallback = null
        }
    }

    private fun unregisterScreenCaptureCallbackIfAvailable() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return

        val callback = screenCaptureCallback ?: return

        try {
            unregisterScreenCaptureCallback(callback)
        } catch (_: Throwable) {
            // Safety cleanup only.
        } finally {
            screenCaptureCallback = null
        }
    }

    private fun registerScreenshotMediaObserver() {
        if (screenshotObserver != null) return

        try {
            val observer = object : ContentObserver(mainHandler) {
                override fun onChange(selfChange: Boolean) {
                    super.onChange(selfChange)
                    markScreenshotException("mediaStoreImageChange")
                }
            }

            screenshotObserver = observer
            contentResolver.registerContentObserver(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                true,
                observer
            )
        } catch (_: Throwable) {
            screenshotObserver = null
        }
    }

    private fun unregisterScreenshotMediaObserver() {
        val observer = screenshotObserver ?: return

        try {
            contentResolver.unregisterContentObserver(observer)
        } catch (_: Throwable) {
            // Safety cleanup only.
        } finally {
            screenshotObserver = null
        }
    }

    private fun markScreenshotException(source: String) {
        suppressFocusPauseUntilMs = SystemClock.uptimeMillis() + screenshotSuppressMs
        cancelFocusPause()
        sendNativeDebug("screenshotException=$source")

        if (sentPaused) {
            sentPaused = false
            lifecycleChannel?.invokeMethod("nativeResumeSilent", null)
        }
    }

    private fun isScreenshotExceptionActive(): Boolean {
        return SystemClock.uptimeMillis() < suppressFocusPauseUntilMs
    }

    private fun scheduleFocusPause() {
        cancelFocusPause()

        val runnable = Runnable {
            if (isScreenshotExceptionActive()) {
                sendNativeDebug("focusPauseSuppressed=screenshot")
                return@Runnable
            }

            sendNativePause("windowFocusLost")
        }

        focusPauseRunnable = runnable
        mainHandler.postDelayed(runnable, focusPauseDelayMs)
    }

    private fun cancelFocusPause() {
        focusPauseRunnable?.let { mainHandler.removeCallbacks(it) }
        focusPauseRunnable = null
    }

    private fun sendNativePause(reason: String) {
        if (isScreenshotExceptionActive()) {
            sendNativeDebug("nativePauseSuppressed=$reason")
            return
        }

        if (sentPaused) return

        sentPaused = true
        lifecycleChannel?.invokeMethod("nativePause", reason)
    }

    private fun sendNativeResume() {
        if (!sentPaused) return

        sentPaused = false
        lifecycleChannel?.invokeMethod("nativeResume", null)
    }

    private fun buildDeviceDiagnostics(): Map<String, Any> {
        val bytesPerMb = 1024L * 1024L
        val runtime = Runtime.getRuntime()

        val appHeapUsedMb = (runtime.totalMemory() - runtime.freeMemory()) / bytesPerMb
        val appHeapMaxMb = runtime.maxMemory() / bytesPerMb

        val memInfo = ActivityManager.MemoryInfo()
        val activityManager = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        activityManager.getMemoryInfo(memInfo)

        return mapOf(
            "manufacturer" to Build.MANUFACTURER,
            "model" to Build.MODEL,
            "sdkInt" to Build.VERSION.SDK_INT,
            "hardware" to Build.HARDWARE,
            "refreshHz" to currentRefreshRate().toDouble(),
            "appHeapUsedMb" to appHeapUsedMb,
            "appHeapMaxMb" to appHeapMaxMb,
            "systemAvailMb" to (memInfo.availMem / bytesPerMb),
            "systemTotalMb" to (memInfo.totalMem / bytesPerMb),
            "systemThresholdMb" to (memInfo.threshold / bytesPerMb),
            "lowMemory" to memInfo.lowMemory,
            "surfacePolicy" to surfacePolicy.name,
            "observedRenderSurface" to (qaRenderSurfaceSnapshot()["observedSurface"] ?: "unverified")
        )
    }

    @Suppress("DEPRECATION")
    private fun currentRefreshRate(): Float {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                display?.refreshRate ?: windowManager.defaultDisplay.refreshRate
            } else {
                windowManager.defaultDisplay.refreshRate
            }
        } catch (_: Throwable) {
            0f
        }
    }

    private fun sendNativeDebug(message: String) {
        lifecycleChannel?.invokeMethod("nativeDebug", message)
    }
}
