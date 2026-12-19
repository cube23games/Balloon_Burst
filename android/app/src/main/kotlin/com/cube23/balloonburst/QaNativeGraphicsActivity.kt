package com.cube23.balloonburst

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.PowerManager
import android.os.BatteryManager
import android.os.Trace
import android.os.SystemClock
import android.view.Choreographer
import android.view.FrameMetrics
import android.view.View
import android.view.Window
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import org.json.JSONObject

/**
 * Independent native Android Window/HWUI probe. No FlutterView, platform view,
 * engine, game state, storage, audio, or recurring Flutter IPC in this Activity.
 * Choreographer callbacks and window timings are not physical presents.
 * The Flutter Activity remains stopped in the same app process.
 */
class QaNativeGraphicsActivity : Activity() {
    private val main = Handler(Looper.getMainLooper())
    private val choreographer by lazy { Choreographer.getInstance() }
    private var view: Scene? = null
    private var mode = ""
    private val traceParity get() = mode == "parityTrace"
    private val parity get() = mode == "parityMinimal" || mode == "parityInstrumented" || traceParity
    private var traceToken = ""
    private var traceStart: Map<String, Any>? = null
    private var traceStop: Map<String, Any>? = null
    private val parityInstrumented get() = mode == "parityInstrumented"
    private var parityOriginNs = -1L
    private var previousWallUs = -1L
    private var previousScheduledUs = -1L
    private var pairedCount = 0L
    private var pairedInvalid = 0L
    private var pairedWallHitches = 0L
    private var pairedScheduledHitches = 0L
    private var pairedWorstWallUs = 0L
    private var pairedWorstScheduledUs = 0L
    private fun recordParityPair(scheduledUs: Long, wallUs: Long) {
        if (previousWallUs >= 0 && previousScheduledUs >= 0) {
            val wallGap = wallUs - previousWallUs
            val scheduledGap = scheduledUs - previousScheduledUs
            if (wallGap <= 0 || scheduledGap <= 0) {
                pairedInvalid++
            } else {
                pairedCount++
                if (wallGap >= 35715L) pairedWallHitches++
                if (scheduledGap >= 35715L) pairedScheduledHitches++
                pairedWorstWallUs = maxOf(pairedWorstWallUs, wallGap)
                pairedWorstScheduledUs = maxOf(pairedWorstScheduledUs, scheduledGap)
            }
        }
        previousWallUs = wallUs
        previousScheduledUs = scheduledUs
    }
    private var running = false
    private var draining = false
    private var firstNs = -1L
    private var lastNs = -1L
    private var wallStartNs = 0L
    private var callbacks = 0L
    private var invalidCallbacks = 0L
    private var shortGaps = 0L
    private var mediumGaps = 0L
    private var longGaps = 0L
    private var veryLongGaps = 0L
    private var hitches = 0L
    private var startupHitches = 0L
    private var worstGapNs = 0L
    private var drawCount = 0L
    private var softwareDraws = 0L
    private var metrics: NativeMetrics? = null
    private var startEnvironment = JSONObject()
    private var provenance = JSONObject()
    private val stopTask = Runnable { stop("durationReached") }
    private val watchdog = Runnable {
        if (running && firstNs < 0) stop("noFrameCallback")
    }

    private val frame = object : Choreographer.FrameCallback {
        override fun doFrame(frameTimeNanos: Long) {
            if (!running) return
            if (parity) {
                if (parityOriginNs < 0) parityOriginNs = frameTimeNanos
                val elapsed = frameTimeNanos - parityOriginNs
                if (elapsed >= 2000000000L) {
                    recordParityPair(frameTimeNanos / 1000L, System.nanoTime() / 1000L)
                }
                view?.let {
                    val phase = (elapsed % 1600000000L) / 800000000.0
                    it.position = (if (phase <= 1.0) phase else 2.0 - phase).toFloat()
                    it.invalidate()
                }
                if (elapsed < 2000000000L) {
                    choreographer.postFrameCallback(this)
                    return
                }
            }
            if (firstNs < 0) {
                firstNs = frameTimeNanos
                wallStartNs = System.nanoTime()
                metrics?.open(frameTimeNanos)
                main.removeCallbacks(watchdog)
                main.postDelayed(stopTask, if (traceParity) 20000L else if (parity) 90000L else 10000L)
                if (traceParity) {
                    traceStart = QaParityTraceBoundary.capture("native", traceToken, "start")
                } else traceMark("TJ45B12_native_start")
            }
            callbacks++
            if (lastNs >= 0) {
                val gap = frameTimeNanos - lastNs
                if (gap <= 0) {
                    invalidCallbacks++
                } else {
                    worstGapNs = maxOf(worstGapNs, gap)
                    when {
                        gap <= 16700000L -> shortGaps++
                        gap <= 33333333L -> mediumGaps++
                        gap <= 50000000L -> longGaps++
                        else -> veryLongGaps++
                    }
                    if (gap >= 35714286L) {
                        hitches++
                        if (frameTimeNanos - firstNs < 1000000000L) startupHitches++
                    }
                }
            }
            lastNs = frameTimeNanos
            if (!parity) view?.let {
                if (mode == "animated") {
                    it.position = ((frameTimeNanos - firstNs) % 2000000000L) / 2000000000f
                }
                // For scheduled mode explicitly invalidate the static view.
                // This asks HWUI to draw, not merely dispatch a callback.
                it.invalidate()
            }
            if (mode != "idle") choreographer.postFrameCallback(this)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Only the private component in a benchmark APK can launch this.
        provenance = try {
            JSONObject(intent.getStringExtra("provenance") ?: "{}")
        } catch (_: Exception) { JSONObject() }
        if (provenance.optString("buildVariant") != "qa-benchmark") {
            finish()
            return
        }
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        // Install content before configuring fullscreen. Android 16 can
        // throw in PhoneWindow.getInsetsController before decor creation.
        // Apply immersive mode once the installed window receives focus.
        val layout = panel()
        layout.addView(TextView(this).apply {
            text = "QA NATIVE ANDROID PROBE\nNo Flutter rendering in this Activity.\n" +
                "10 seconds, then 1.5 seconds to collect late window timings.\n" +
                "Back cancels; keep this window in focus."
            textSize = 18f
        })
        button(layout, "STATIC — IDLE") { start("idle") }
        button(layout, "STATIC — CONTINUOUS INVALIDATION") { start("scheduled") }
        button(layout, "ANIMATED — ONE MOVING CIRCLE") { start("animated") }
        layout.addView(TextView(this).apply {
            text = "Cadence parity: 2s warmup + 90s moving circle, matched Flutter geometry."
        })
        button(layout, "NATIVE PARITY — CALLBACK ONLY") { start("parityMinimal") }
        button(layout, "NATIVE PARITY — FRAME METRICS") { start("parityInstrumented") }
        button(layout, "NATIVE PRESENTATION TRACE — 20 SECONDS") { start("parityTrace") }
        button(layout, "RETURN TO FLUTTER PROBE") { finish() }
    }

    @Suppress("DEPRECATION")
    private fun immersive() {
        val decor = window.decorView
        if (!decor.isAttachedToWindow) return
        if (Build.VERSION.SDK_INT >= 30) {
            window.setDecorFitsSystemWindows(false)
            decor.windowInsetsController?.let {
                it.hide(WindowInsets.Type.systemBars())
                it.systemBarsBehavior =
                    WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            }
        } else {
            decor.systemUiVisibility =
                View.SYSTEM_UI_FLAG_FULLSCREEN or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or
                View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or
                View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION or View.SYSTEM_UI_FLAG_LAYOUT_STABLE
        }
    }

    private fun panel(): LinearLayout {
        val content = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            val padding = (24 * resources.displayMetrics.density).toInt()
            setPadding(padding, padding, padding, padding)
        }
        setContentView(ScrollView(this).apply { addView(content) })
        return content
    }

    private fun button(layout: LinearLayout, label: String, action: () -> Unit) {
        layout.addView(Button(this).apply {
            text = label
            setOnClickListener { action() }
        })
    }

    @Suppress("DEPRECATION")
    private fun environment(): JSONObject {
        val power = getSystemService(Context.POWER_SERVICE) as PowerManager
        val battery = getSystemService(Context.BATTERY_SERVICE) as BatteryManager
        val display = windowManager.defaultDisplay
        val size = android.graphics.Point()
        display.getRealSize(size)
        return JSONObject().apply {
            put("manufacturer", Build.MANUFACTURER)
            put("model", Build.MODEL)
            put("sdkInt", Build.VERSION.SDK_INT)
            put("powerSaveMode", power.isPowerSaveMode)
            put("thermalStatus", if (Build.VERSION.SDK_INT >= 29)
                power.currentThermalStatus else JSONObject.NULL)
            put("batteryPercent", battery.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY))
            put("charging", battery.isCharging)
            put("reportedRefreshHz", display.refreshRate.toDouble())
            put("physicalWidth", size.x)
            put("physicalHeight", size.y)
            put("density", resources.displayMetrics.density.toDouble())
            put("viewWidth", view?.width ?: 0)
            put("viewHeight", view?.height ?: 0)
        }
    }

    private fun start(selected: String) {
        if (running || draining || isFinishing || !hasWindowFocus()) return
        mode = selected
        if (traceParity) traceToken = SystemClock.elapsedRealtimeNanos().toString()
        running = true
        val scene = Scene(this)
        view = scene
        setContentView(scene)
        immersive()
        startEnvironment = environment()
        if (!parity || parityInstrumented) {
            metrics = NativeMetrics(window).also { it.attach() }
        }
        main.postDelayed(watchdog, if (parity) 7000L else 5000L)
        choreographer.postFrameCallback(frame)
    }

    private fun stop(reason: String) {
        if (!running) return
        running = false
        draining = true
        choreographer.removeFrameCallback(frame)
        main.removeCallbacks(stopTask)
        main.removeCallbacks(watchdog)
        val stopNs = System.nanoTime()
        metrics?.seal(stopNs)
        if (traceParity && traceStart != null) {
            traceStop = QaParityTraceBoundary.capture("native", traceToken, "stop")
        } else if (!traceParity) traceMark("TJ45B12_native_stop")
        val elapsed = if (firstNs >= 0) stopNs - wallStartNs else 0L
        val endEnvironment = environment()
        main.postDelayed({
            if (!draining || isFinishing || isDestroyed) return@postDelayed
            draining = false
            val windowEvidence = metrics?.freeze() ?: JSONObject()
            metrics = null
            val json = JSONObject().apply {
                put("schemaVersion", 1)
                put("reportType", if (traceParity) "cadencePresentationTraceLab" else if (parity) "cadenceParityLab" else "nativeAndroidGraphicsProbe")
                put("mode", mode)
                put("captureReason", reason)
                put("requestedDurationMilliseconds", if (traceParity) 20000 else if (parity) 90000 else 10000)
                if (traceParity) {
                    put("traceRunToken", traceToken)
                    put("traceBoundaryScope", "native measurement boundary; not presentation")
                    put("traceStart", traceStart?.let { JSONObject(it) } ?: JSONObject.NULL)
                    put("traceStop", traceStop?.let { JSONObject(it) } ?: JSONObject.NULL)
                }
                if (parity) {
                    put("platformPath", "nativeAndroidViewCanvas")
                    put("instrumentation", if (parityInstrumented) "windowFrameMetrics" else "callbackOnly")
                    put("warmupMilliseconds", 2000)
                    put("workload", "whiteCircleVerticalTriangle")
                    put("radiusLogicalPx", 18)
                    put("amplitudeLogicalPx", 48)
                    put("speedLogicalPxPerSecond", 120)
                    put("screenAwakeRequested", true)
                    put("measuredPaintCount", drawCount)
                    put("pairedCallbackIntervals", JSONObject().apply {
                        put("pairs", pairedCount)
                        put("invalidPairs", pairedInvalid)
                        put("wallHitches", pairedWallHitches)
                        put("scheduledHitches", pairedScheduledHitches)
                        put("hitchThresholdUs", 35715)
                        put("worstWallUs", pairedWorstWallUs)
                        put("worstScheduledUs", pairedWorstScheduledUs)
                    })
                }
                put("configuredDrainMilliseconds", 1500)
                put("wallElapsedMicros", elapsed / 1000)
                put("buildIdentifiers", provenance)
                put("renderPath", "nativeAndroidViewCanvas")
                put("staticSchedulingPolicy", "explicitViewInvalidation")
                put("monotonicStartNs", if (firstNs >= 0) firstNs else JSONObject.NULL)
                put("monotonicStopNs", stopNs)
                put("physicalPresentationVerified", false)
                put("environmentStart", startEnvironment)
                put("environmentEnd", endEnvironment)
                put("evidence", JSONObject().apply {
                    put("callbackCount", callbacks)
                    put("callbackSpanMicros", if (firstNs >= 0) (lastNs - firstNs) / 1000 else 0)
                    put("nonIncreasingTimestamps", invalidCallbacks)
                    put("callbackGaps", JSONObject().apply {
                        put("atMost16_7Ms", shortGaps)
                        put("over16_7To33_3Ms", mediumGaps)
                        put("over33_3To50Ms", longGaps)
                        put("over50Ms", veryLongGaps)
                        put("hitches", hitches)
                        put("firstSecondHitches", startupHitches)
                        put("laterHitches", hitches - startupHitches)
                        put("hitchThresholdMs", 35.714286)
                        put("worstMs", worstGapNs / 1e6)
                    })
                    put("canvasDrawCount", drawCount)
                    put("softwareCanvasDrawCount", softwareDraws)
                    put("nativeWindowFrameMetrics",
                        if (parity && !parityInstrumented) JSONObject.NULL else windowEvidence)
                })
            }.toString(2)
            showReport(json)
        }, 1500)
    }

    private fun showReport(json: String) {
        val content = panel()
        button(content, "COPY JSON") {
            val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            clipboard.setPrimaryClip(ClipData.newPlainText("Native graphics probe", json))
            Toast.makeText(this, "Report copied", Toast.LENGTH_SHORT).show()
        }
        button(content, "RETURN TO FLUTTER PROBE") {
            setResult(RESULT_OK)
            finish()
        }
        content.addView(TextView(this).apply {
            text = json
            setTextIsSelectable(true)
        })
    }

    private fun cancel() {
        running = false
        draining = false
        choreographer.removeFrameCallback(frame)
        main.removeCallbacksAndMessages(null)
        metrics?.freeze()
        metrics = null
    }

    override fun onPause() {
        val interrupted = running || draining
        cancel()
        super.onPause()
        if (interrupted) finish()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && !running && !draining && !isFinishing && !isDestroyed) {
            immersive()
        }
        if (!hasFocus && (running || draining)) {
            cancel()
            finish()
        }
    }

    override fun onDestroy() {
        cancel()
        view = null
        super.onDestroy()
    }

    private fun traceMark(label: String) {
        if (Build.VERSION.SDK_INT >= 29 && Trace.isEnabled()) {
            Trace.beginSection(label)
            Trace.endSection()
        }
    }

    private inner class Scene(context: Context) : View(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }
        var position = 0f

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            if (running && firstNs >= 0) {
                drawCount++
                if (drawCount == 1L) {
                    startEnvironment.put("viewWidth", width)
                    startEnvironment.put("viewHeight", height)
                }
                if (!canvas.isHardwareAccelerated) softwareDraws++
            }
            canvas.drawColor(Color.rgb(16, 34, 56))
            if (parity) {
                val dp = resources.displayMetrics.density
                canvas.drawCircle(width / 2f, height / 2f - 48 * dp + 96 * dp * position,
                    18 * dp, paint)
            } else if (mode == "animated") {
                val dp = resources.displayMetrics.density
                val travel = (width - 48 * dp).coerceAtLeast(0f)
                canvas.drawCircle(24 * dp + travel * position, height / 2f, 18 * dp, paint)
            }
        }
    }
}

/** Shared, bounded app trace boundary. No recurring listeners or frame requests. */
internal object QaParityTraceBoundary {
    fun capture(path: String, token: String, boundary: String): Map<String, Any> {
        require(path == "native" || path == "flutter")
        require(token.matches(Regex("[0-9]{1,20}")))
        require(boundary == "start" || boundary == "stop")
        val name = "TJ45B20h_${path}_${token}_${boundary}"
        val monoBefore = System.nanoTime()
        val bootBefore = SystemClock.elapsedRealtimeNanos()
        val enabled = Build.VERSION.SDK_INT >= 29 && Trace.isEnabled()
        if (enabled) {
            Trace.beginSection(name)
            Trace.endSection()
        }
        val bootAfter = SystemClock.elapsedRealtimeNanos()
        val monoAfter = System.nanoTime()
        return mapOf(
            "name" to name, "status" to if (enabled) "emitted" else "disabled",
            "pid" to android.os.Process.myPid(), "tid" to android.os.Process.myTid(),
            "nativeMonoBeforeNs" to monoBefore, "nativeMonoAfterNs" to monoAfter,
            "nativeBootBeforeNs" to bootBefore, "nativeBootAfterNs" to bootAfter
        )
    }
}

/** Window-level interval filter; not exact callback-to-present correlation.
 * Timestamp is INTENDED_VSYNC_TIMESTAMP, same monotonic domain as Choreographer.
 * Retain only aggregates; freeze before rendering the report.
 */
private class NativeMetrics(private val window: Window) {
    private val lock = Any()
    private var worker: HandlerThread? = null
    private var listener: Window.OnFrameMetricsAvailableListener? = null
    private var status = "notStarted"
    private var startNs = Long.MAX_VALUE
    private var endNs = Long.MAX_VALUE
    private var frozen = false
    private var samples = 0L
    private var invalid = 0L
    private var outside = 0L
    private var drops = 0L
    private var firstDraw = 0L
    private var deadlines = 0L
    private var missed = 0L
    private val values = linkedMapOf(
        "total" to Metric(FrameMetrics.TOTAL_DURATION),
        "draw" to Metric(FrameMetrics.DRAW_DURATION),
        "sync" to Metric(FrameMetrics.SYNC_DURATION),
        "commandIssue" to Metric(FrameMetrics.COMMAND_ISSUE_DURATION),
        "swapBuffers" to Metric(FrameMetrics.SWAP_BUFFERS_DURATION)
    )

    fun attach() {
        if (Build.VERSION.SDK_INT < 26) {
            status = "unsupportedSdk"
            return
        }
        if (Build.VERSION.SDK_INT >= 31) values["gpu"] = Metric(FrameMetrics.GPU_DURATION)
        val thread = HandlerThread("tj45b12-native-metrics").apply { start() }
        val callback = Window.OnFrameMetricsAvailableListener { _, frame, dropped ->
            synchronized(lock) {
                if (!frozen) {
                    drops += dropped.coerceAtLeast(0).toLong()
                    val timestamp = frame.getMetric(FrameMetrics.INTENDED_VSYNC_TIMESTAMP)
                    val total = frame.getMetric(FrameMetrics.TOTAL_DURATION)
                    if (timestamp < 0 || total < 0) {
                        invalid++
                    } else if (timestamp < startNs || timestamp > endNs) {
                        outside++
                    } else {
                        samples++
                        if (frame.getMetric(FrameMetrics.FIRST_DRAW_FRAME) == 1L) firstDraw++
                        for (metric in values.values) metric.record(frame.getMetric(metric.id))
                        if (Build.VERSION.SDK_INT >= 31) {
                            val deadline = frame.getMetric(FrameMetrics.DEADLINE)
                            if (deadline > 0) {
                                deadlines++
                                if (total >= deadline) missed++
                            }
                        }
                    }
                }
            }
        }
        try {
            window.addOnFrameMetricsAvailableListener(callback, Handler(thread.looper))
            listener = callback
            worker = thread
            status = "enabled"
        } catch (_: Exception) {
            thread.quitSafely()
            status = "attachFailed"
        }
    }

    fun open(timestampNs: Long) = synchronized(lock) { startNs = timestampNs }
    fun seal(timestampNs: Long) = synchronized(lock) { endNs = timestampNs }

    fun freeze(): JSONObject {
        val snapshot = synchronized(lock) {
            frozen = true
            JSONObject().apply {
                put("status", status)
                put("scope", "nativeWindow-intendedVsyncInterval-notPhysicalPresentation")
                put("sampleCount", samples)
                put("invalidSampleCount", invalid)
                put("outsideIntervalCount", outside)
                put("listenerDropCount", drops)
                put("firstDrawFrameCount", firstDraw)
                put("validDeadlineCount", deadlines)
                put("missedDeadlineCount", missed)
                put("durations", JSONObject().apply {
                    for ((name, metric) in values) put(name, metric.report())
                })
            }
        }
        listener?.let {
            try { window.removeOnFrameMetricsAvailableListener(it) } catch (_: Exception) {}
        }
        listener = null
        worker?.quitSafely()
        worker = null
        return snapshot
    }

    private class Metric(val id: Int) {
        private var count = 0L
        private var sum = 0.0
        private var worst = 0L
        private var overBudget = 0L
        fun record(ns: Long) {
            if (ns < 0) return
            count++
            sum += ns.toDouble()
            worst = maxOf(worst, ns)
            if (ns > 16666667L) overBudget++
        }
        fun report() = JSONObject().apply {
            put("sampleCount", count)
            put("averageMs", if (count > 0) sum / count / 1e6 else JSONObject.NULL)
            put("worstMs", if (count > 0) worst / 1e6 else JSONObject.NULL)
            put("over16_7MsCount", overBudget)
        }
    }
}
