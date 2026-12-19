package com.cube23.balloonburst

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.PowerManager
import android.os.Process
import android.view.FrameMetrics
import android.view.Window

/** B20e observes host-window FrameMetrics without scheduling native frames.
 * Native receipt boundaries are not exact Flutter measurement boundaries.
 * All methods except the listener are called on the Activity main thread.
 */
class QaCadenceWindowProbe(val session: Long, private val window: Window,
                           private val context: Context) {
    private val evidence = QaCadenceWindowEvidence()
    private var worker: HandlerThread? = null
    private var listener: Window.OnFrameMetricsAvailableListener? = null
    private var startStatus = "notStarted"
    private var stopReason: String? = null

    private fun thermal(): Int? = if (Build.VERSION.SDK_INT >= 29) {
        try {
            (context.getSystemService(Context.POWER_SERVICE) as PowerManager)
                .currentThermalStatus
        } catch (_: Exception) { null }
    } else null

    fun start(): String {
        if (Build.VERSION.SDK_INT < 26) {
            startStatus = "unsupportedSdk"
            return startStatus
        }
        val thread = HandlerThread("tj45o-b20e-window", Process.THREAD_PRIORITY_BACKGROUND)
        thread.start()
        val callback = Window.OnFrameMetricsAvailableListener { _, frame, dropped ->
            evidence.record(
                frame.getMetric(FrameMetrics.INTENDED_VSYNC_TIMESTAMP),
                frame.getMetric(FrameMetrics.TOTAL_DURATION),
                if (Build.VERSION.SDK_INT >= 31) frame.getMetric(FrameMetrics.DEADLINE) else -1L,
                dropped
            )
        }
        try {
            window.addOnFrameMetricsAvailableListener(callback, Handler(thread.looper))
            listener = callback
            worker = thread
            startStatus = "enabled"
        } catch (_: Exception) {
            thread.quitSafely()
            startStatus = "attachFailed"
        }
        return startStatus
    }

    fun mark(index: Int, open: Boolean): Boolean {
        if (startStatus != "enabled" || stopReason != null) return false
        val status = thermal()
        return if (open) evidence.openNow(index, status)
            else evidence.closeNow(index, status)
    }

    fun stop(reason: String) {
        if (stopReason != null) return
        stopReason = reason
        evidence.freezeNow(thermal())
        listener?.let {
            try { window.removeOnFrameMetricsAvailableListener(it) } catch (_: Exception) {}
        }
        listener = null
        worker?.quitSafely()
        worker = null
    }

    fun finish(): Map<String, Any?> {
        stop("finishRequested")
        return mutableMapOf<String, Any?>().apply {
            putAll(evidence.snapshot())
            put("status", startStatus)
            put("stopReason", stopReason)
            put("scope", "hostWindow-intendedVsyncIntervals-notPhysicalPresentation")
            put("phaseBoundaries", "nativeMethodReceipt")
            put("nativeFrameRequests", false)
        }
    }
}
