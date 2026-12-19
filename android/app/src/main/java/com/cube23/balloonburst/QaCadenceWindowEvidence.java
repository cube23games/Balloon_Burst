package com.cube23.balloonburst;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * B20e passive host-window evidence. Windows are half-open native monotonic
 * intervals, not Flutter frame IDs. Bounded by the 18 planned phases.
 * Only aggregates are retained; late receipts are classified by timestamp.
 */
public final class QaCadenceWindowEvidence {
    public static final int PHASE_COUNT = 18;
    private final List<Phase> phases = new ArrayList<>();
    private Phase active;
    private boolean frozen;
    private long droppedReceipts;
    private long invalidSamples;
    private long outsideSamples;
    private long rejectedMarks;

    // Take the live clock under the same lock used by listener receipts.
    public synchronized boolean openNow(int index, Integer thermalStatus) {
        return open(index, System.nanoTime(), thermalStatus);
    }

    public synchronized boolean closeNow(int index, Integer thermalStatus) {
        return close(index, System.nanoTime(), thermalStatus);
    }

    public synchronized void freezeNow(Integer thermalStatus) {
        freeze(System.nanoTime(), thermalStatus);
    }

    public synchronized boolean open(int index, long nowNs, Integer thermalStatus) {
        Phase previous = phases.isEmpty() ? null : phases.get(phases.size() - 1);
        if (frozen) return false;
        if (active != null || index < 0 || index >= PHASE_COUNT ||
                nowNs <= 0 || (previous != null &&
                (index <= previous.index || nowNs < previous.endNs))) {
            rejectedMarks++;
            return false;
        }
        active = new Phase(index, nowNs, thermalStatus);
        phases.add(active);
        return true;
    }

    public synchronized boolean close(int index, long nowNs, Integer thermalStatus) {
        if (frozen) return false;
        if (active == null || active.index != index || nowNs <= active.startNs) {
            rejectedMarks++;
            return false;
        }
        active.close(nowNs, thermalStatus, true);
        active = null;
        return true;
    }

    public synchronized void record(long intendedVsyncNs, long totalNs, long deadlineNs,
                                    int dropped) {
        if (frozen) return;
        // FrameMetrics does not identify the timestamps of dropped receipts.
        droppedReceipts += Math.max(0, dropped);
        if (intendedVsyncNs <= 0 || totalNs < 0) {
            invalidSamples++;
            return;
        }
        for (int i = phases.size() - 1; i >= 0; i--) {
            Phase phase = phases.get(i);
            if (intendedVsyncNs >= phase.startNs && intendedVsyncNs < phase.endNs) {
                phase.record(intendedVsyncNs, totalNs, deadlineNs);
                return;
            }
        }
        outsideSamples++;
    }

    public synchronized void freeze(long nowNs, Integer thermalStatus) {
        if (frozen) return;
        if (active != null) {
            active.close(Math.max(active.startNs + 1, nowNs), thermalStatus, false);
            active = null;
        }
        frozen = true;
    }

    public synchronized Map<String, Object> snapshot() {
        Map<String, Object> report = new LinkedHashMap<>();
        report.put("frozen", frozen);
        report.put("listenerDropCount", droppedReceipts);
        report.put("invalidSampleCount", invalidSamples);
        report.put("outsideIntervalCount", outsideSamples);
        report.put("rejectedMarkCount", rejectedMarks);
        List<Map<String, Object>> results = new ArrayList<>();
        for (Phase phase : phases) results.add(phase.report());
        report.put("phases", results);
        return report;
    }

    private static final class Phase {
        final int index;
        final long startNs;
        final Integer thermalStart;
        long endNs = Long.MAX_VALUE;
        Integer thermalEnd;
        boolean explicitClose;
        long samples;
        long firstNs;
        long lastNs;
        long nonIncreasing;
        long equalToHighWater;
        long belowHighWater;
        long previousReceiptNs;
        long equalToPreviousReceipt;
        long backwardFromPreviousReceipt;
        long gapCount;
        long gapsOver16700;
        long gapsOver33333;
        long gapsOver35714;
        long worstGapNs;
        long totalWorstNs;
        double totalSumNs;
        long validDeadlines;
        long missedDeadlines;

        Phase(int index, long startNs, Integer thermalStart) {
            this.index = index;
            this.startNs = startNs;
            this.thermalStart = thermalStart;
        }

        void close(long nowNs, Integer thermalStatus, boolean explicit) {
            endNs = nowNs;
            thermalEnd = thermalStatus;
            explicitClose = explicit;
        }

        void record(long stamp, long total, long deadline) {
            samples++;
            totalSumNs += total;
            totalWorstNs = Math.max(totalWorstNs, total);
            if (deadline > 0) {
                validDeadlines++;
                if (total >= deadline) missedDeadlines++;
            }
            // Separate consecutive equal/backward arrivals from the
            // high-water filter used for cadence gaps. Neither implies
            // duplicate *physical frames* or a known frame identity.
            if (previousReceiptNs != 0) {
                if (stamp == previousReceiptNs) equalToPreviousReceipt++;
                if (stamp < previousReceiptNs) backwardFromPreviousReceipt++;
            }
            previousReceiptNs = stamp;
            if (lastNs == 0) {
                firstNs = lastNs = stamp;
            } else if (stamp <= lastNs) {
                nonIncreasing++;
                if (stamp == lastNs) equalToHighWater++;
                else belowHighWater++;
            } else {
                long gap = stamp - lastNs;
                lastNs = stamp;
                gapCount++;
                worstGapNs = Math.max(worstGapNs, gap);
                if (gap > 16_700_000L) gapsOver16700++;
                if (gap > 33_333_333L) gapsOver33333++;
                if (gap >= 35_714_286L) gapsOver35714++;
            }
        }

        Map<String, Object> report() {
            Map<String, Object> out = new LinkedHashMap<>();
            boolean closed = endNs != Long.MAX_VALUE;
            out.put("sequenceIndex", index);
            out.put("status", !closed ? "open" : !explicitClose ? "interrupted" :
                    samples == 0 ? "noSamples" : "observed");
            out.put("nativeOpenNs", startNs);
            out.put("nativeCloseNs", closed ? endNs : null);
            out.put("nativeWindowElapsedUs", closed ? (endNs - startNs) / 1000L : null);
            out.put("thermalStatusAtOpen", thermalStart);
            out.put("thermalStatusAtClose", thermalEnd);
            out.put("sampleCount", samples);
            out.put("firstIntendedVsyncNs", samples > 0 ? firstNs : null);
            out.put("lastIncreasingIntendedVsyncNs", samples > 0 ? lastNs : null);
            out.put("nonIncreasingTimestampCount", nonIncreasing);
            out.put("equalToHighWaterCount", equalToHighWater);
            out.put("belowHighWaterCount", belowHighWater);
            out.put("equalToPreviousReceiptCount", equalToPreviousReceipt);
            out.put("backwardFromPreviousReceiptCount", backwardFromPreviousReceipt);
            out.put("increasingTimestampCount", samples == 0 ? 0L : gapCount + 1);
            out.put("gapCount", gapCount);
            out.put("gapsOver16_7Ms", gapsOver16700);
            out.put("gapsOver33_333Ms", gapsOver33333);
            out.put("gapsAtLeast35_714286Ms", gapsOver35714);
            out.put("worstGapUs", gapCount > 0 ? worstGapNs / 1000L : null);
            out.put("averageTotalMs", samples > 0 ? totalSumNs / samples / 1e6 : null);
            out.put("worstTotalMs", samples > 0 ? totalWorstNs / 1e6 : null);
            out.put("validDeadlineCount", validDeadlines);
            out.put("missedDeadlineCount", missedDeadlines);
            return out;
        }
    }
}
