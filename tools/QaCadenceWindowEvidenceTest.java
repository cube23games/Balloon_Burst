import com.cube23.balloonburst.QaCadenceWindowEvidence;
import java.util.List;
import java.util.Map;

/** Deterministic B20e native evidence contract, no Android SDK required. */
public final class QaCadenceWindowEvidenceTest {
    private static long ms(long ms) { return ms * 1_000_000L; }
    private static void check(boolean value, String message) {
        if (!value) throw new AssertionError(message);
    }
    @SuppressWarnings("unchecked")
    private static List<Map<String, Object>> phases(Map<String, Object> report) {
        return (List<Map<String, Object>>) report.get("phases");
    }
    private static long value(Map<String, Object> report, String key) {
        return ((Number) report.get(key)).longValue();
    }
    public static void main(String[] args) {
        QaCadenceWindowEvidence e = new QaCadenceWindowEvidence();
        check(e.open(0, ms(100), 0), "open phase 0");
        e.record(ms(99), ms(4), ms(16), 2); // warmup excluded, drops global
        e.record(ms(100), ms(4), ms(16), 0);
        e.record(ms(120), ms(17), ms(16), 0);
        check(!e.open(1, ms(130), 0), "reject overlapping phase");
        check(!e.close(1, ms(140), 0), "reject wrong close");
        check(e.close(0, ms(200), 1), "close phase 0");
        check(e.open(1, ms(300), 1), "open phase 1");
        e.record(ms(200), ms(5), ms(16), 0); // exact close excluded
        e.record(ms(170), ms(3), -1, 0); // late receipt owned by phase 0
        e.record(ms(160), ms(3), -1, 0); // out of order, no negative gap
        e.record(ms(300), ms(6), ms(16), 0);
        e.record(ms(310), -1, ms(16), 0); // invalid total
        check(e.close(1, ms(350), 1), "close phase 1");
        check(e.open(2, ms(400), 1), "open empty phase");
        check(e.close(2, ms(450), 1), "close empty phase");
        check(e.open(3, ms(500), null), "open interrupted phase");
        check(!e.open(18, ms(510), null), "reject beyond plan");
        e.freeze(ms(520), null);
        e.record(ms(310), ms(1), ms(16), 100); // frozen receipt ignored

        Map<String, Object> report = e.snapshot();
        List<Map<String, Object>> rows = phases(report);
        check(rows.size() == 4, "four native windows");
        check(Boolean.TRUE.equals(report.get("frozen")), "frozen");
        check(value(report, "listenerDropCount") == 2, "global drops, frozen ignored");
        check(value(report, "outsideIntervalCount") == 2, "half-open filter");
        check(value(report, "invalidSampleCount") == 1, "invalid total");
        check(value(report, "rejectedMarkCount") == 3, "invalid marks");
        Map<String, Object> first = rows.get(0);
        check(value(first, "sampleCount") == 4, "late receipt attributed by timestamp");
        check(value(first, "gapCount") == 2, "out-of-order gap excluded");
        check(value(first, "gapsOver16_7Ms") == 2, "interval bins");
        check(value(first, "gapsOver33_333Ms") == 1, "long interval bins");
        check(value(first, "gapsAtLeast35_714286Ms") == 1, "hitch interval");
        check(value(first, "worstGapUs") == 50_000, "worst gap");
        check(value(first, "validDeadlineCount") == 2, "valid deadlines");
        check(value(first, "missedDeadlineCount") == 1, "deadline miss");
        check(value(first, "nonIncreasingTimestampCount") == 1, "disordered timestamp");
        check(value(first, "thermalStatusAtClose") == 1, "thermal context");
        check(value(rows.get(1), "sampleCount") == 1, "next phase separate");
        check(value(rows.get(1), "gapCount") == 0, "no cross-window gap");
        check("noSamples".equals(rows.get(2).get("status")), "no samples not a pass");
        check(rows.get(2).get("averageTotalMs") == null, "no fabricated timing");
        check("interrupted".equals(rows.get(3).get("status")), "implicit close");
        check(!e.open(4, ms(550), null), "post-freeze mark rejected");
        check(value(e.snapshot(), "rejectedMarkCount") == 3, "frozen evidence immutable");
        // Equal high-water, backward arrival, repeated older timestamp,
        // and subsequent increase are distinct cases.
        QaCadenceWindowEvidence duplicates = new QaCadenceWindowEvidence();
        check(duplicates.open(0, ms(100), 0), "classification window");
        for (long stamp : new long[] {110, 110, 105, 105, 110, 130}) {
            duplicates.record(ms(stamp), ms(1), ms(16), 0);
        }
        check(duplicates.close(0, ms(150), 0), "classification close");
        duplicates.freeze(ms(160), 0);
        Map<String, Object> classified = phases(duplicates.snapshot()).get(0);
        check(value(classified, "sampleCount") == 6, "all receipts retained");
        check(value(classified, "increasingTimestampCount") == 2, "increasing markers");
        check(value(classified, "nonIncreasingTimestampCount") == 4, "legacy aggregate");
        check(value(classified, "equalToHighWaterCount") == 2, "equal high water");
        check(value(classified, "belowHighWaterCount") == 2, "below high water");
        check(value(classified, "equalToPreviousReceiptCount") == 2, "consecutive equal");
        check(value(classified, "backwardFromPreviousReceiptCount") == 1, "one backward arrival");
        check(value(classified, "gapCount") == 1, "no gaps assigned to stale receipts");
        check(value(classified, "worstGapUs") == 20_000, "gap from prior high water");
        System.out.println("QA cadence native evidence tests passed");
    }
}
