#!/usr/bin/env python3
"""B20h: correlate bounded QA runs with Perfetto trace-processor SQL.

No absolute Flutter/Android clock assumption. Use actual trace marker slices,
not report timestamps, as the interval; Flutter markers are IPC receipts.
Process-owned surface rows are not callback identities or physical presents.
"""
import argparse
import csv
import io
import json
import re
import sqlite3
import subprocess
from pathlib import Path


def report_contract(report):
    if (report.get("reportType") != "cadencePresentationTraceLab"
            or report.get("captureReason") != "durationReached"
            or report.get("requestedDurationMilliseconds") != 20000
            or report.get("instrumentation") != "callbackOnly"):
        raise ValueError("completed 20s callback-only presentation trace required")
    path = {"flutterPainterSignal": "flutter",
            "nativeAndroidViewCanvas": "native"}.get(report.get("platformPath"))
    token = report.get("traceRunToken")
    if not path or not isinstance(token, str) or not re.fullmatch(r"[0-9]{1,20}", token):
        raise ValueError("invalid trace identity")
    names = [f"TJ45B20h_{path}_{token}_{edge}" for edge in ("start", "stop")]
    receipts = [report.get("traceStart"), report.get("traceStop")]
    for name, receipt in zip(names, receipts):
        if not isinstance(receipt, dict) or receipt.get("name") != name or receipt.get("status") != "emitted":
            raise ValueError("missing/disabled trace marker receipt")
        if any(type(receipt.get(key)) is not int or receipt[key] <= 0 for key in ("pid", "tid")):
            raise ValueError("invalid marker process/thread identity")
        if path == "flutter" and not 0 <= receipt.get("roundTripUs", -1) <= 250000:
            raise ValueError("Flutter IPC boundary round-trip absent or excessive")
    if receipts[0]["pid"] != receipts[1]["pid"] or receipts[0]["tid"] != receipts[1]["tid"]:
        raise ValueError("marker process/thread changed")
    elapsed = report.get("wallElapsedMicros")
    if type(elapsed) is not int or not 19_000_000 <= elapsed <= 21_000_000:
        raise ValueError("invalid measured run duration")
    return names, receipts, elapsed


def marker_sql(names):
    # Names only come from the restricted report token grammar.
    return f"""SELECT s.name, s.ts, s.dur, p.upid, p.pid, t.tid
      FROM slice s JOIN thread_track tt ON tt.id=s.track_id
      JOIN thread t ON t.utid=tt.utid JOIN process p ON p.upid=t.upid
      WHERE s.name IN ('{names[0]}','{names[1]}') ORDER BY s.ts"""


def validate_markers(rows, names, receipts, elapsed):
    if len(rows) != 2 or [r["name"] for r in rows] != names:
        raise ValueError("missing, duplicate, or out-of-order trace marker slices")
    for row, receipt in zip(rows, receipts):
        if int(row["dur"]) < 0 or int(row["pid"]) != receipt["pid"] or int(row["tid"]) != receipt["tid"]:
            raise ValueError("trace marker identity mismatch or unfinished slice")
    upid = int(rows[0]["upid"])
    if upid != int(rows[1]["upid"]):
        raise ValueError("markers belong to different trace processes")
    start = int(rows[0]["ts"])
    stop = int(rows[1]["ts"])
    if stop <= start or abs(stop - start - elapsed * 1000) > 500_000_000:
        raise ValueError("trace marker duration inconsistent with report")
    return start, stop, upid


def timeline_sql(start, stop, upid):
    # Keep expected and actual rows separate, and display vs process-owned
    # surfaces separate. Only slices starting AND ending inside the window.
    return f"""WITH frames AS (
      SELECT 'actual' AS kind, ts, dur, upid, layer_name, display_frame_token,
             surface_frame_token, present_type, jank_type
        FROM actual_frame_timeline_slice
      UNION ALL
      SELECT 'expected', ts, dur, upid, layer_name, display_frame_token,
             surface_frame_token, NULL, NULL FROM expected_frame_timeline_slice
    )
    SELECT kind, CASE WHEN surface_frame_token IS NULL THEN 'displayWide'
             ELSE 'processOwnedSurface' END AS scope,
           COALESCE(layer_name, '') AS layer,
           COALESCE(present_type, '') AS present_type,
           COALESCE(jank_type, '') AS jank_type,
           COUNT(*) AS rows,
           COUNT(DISTINCT display_frame_token) AS distinct_display_tokens,
           COUNT(DISTINCT surface_frame_token) AS distinct_surface_tokens
    FROM frames
    WHERE ts >= {start} AND dur >= 0 AND ts + dur <= {stop}
      AND (surface_frame_token IS NULL OR upid = {upid})
    GROUP BY kind, scope, layer, present_type, jank_type
    ORDER BY kind, scope, layer, present_type, jank_type"""


def scheduling_sql(start, stop, upid):
    return f"""SELECT t.utid, COALESCE(t.name, '') AS thread, st.state,
        COUNT(*) AS overlapping_state_slices,
        SUM(MIN(st.ts+st.dur,{stop})-MAX(st.ts,{start})) AS clipped_duration_ns
      FROM thread_state st JOIN thread t ON t.utid=st.utid
      WHERE t.upid={upid} AND st.dur>0 AND st.ts<{stop} AND st.ts+st.dur>{start}
      GROUP BY t.utid, t.name, st.state ORDER BY t.utid, st.state"""


def analyze(report, query):
    names, receipts, elapsed = report_contract(report)
    start, stop, upid = validate_markers(query(marker_sql(names)), names, receipts, elapsed)

    def optional(sql):
        try:
            rows = query(sql)
            return {"status": "observed" if rows else "noMatchingRows", "rows": rows}
        except (RuntimeError, sqlite3.Error) as err:
            return {"status": "unavailable", "error": str(err)[:500], "rows": []}

    return {
        "traceRunToken": report["traceRunToken"],
        "platformPath": report["platformPath"],
        "scope": "marker-bounded window; Flutter boundaries are Android IPC receipts",
        "markerStartTraceNs": start, "markerStopTraceNs": stop,
        "traceProcessId": upid,
        "markerDurationUs": (stop - start) / 1000,
        "reportWallElapsedUs": elapsed,
        "callbackCount": report.get("evidence", {}).get("callbackCount"),
        "frameTimeline": optional(timeline_sql(start, stop, upid)),
        "threadStates": optional(scheduling_sql(start, stop, upid)),
        "physicalPresentationVerified": False,
        "callbackToSurfaceIdentity": "UNPROVEN",
        "limitations": "Rows and distinct tokens are per group, not additive across groups. "
                       "Trace loss/coverage and layer attribution need manual review. "
                       "No missing-row result establishes zero events.",
    }


def self_test():
    db = sqlite3.connect(":memory:")
    db.row_factory = sqlite3.Row
    db.executescript("""
      CREATE TABLE slice(name,ts,dur,track_id);
      CREATE TABLE thread_track(id,utid);
      CREATE TABLE thread(utid,upid,tid,name);
      CREATE TABLE process(upid,pid);
      CREATE TABLE actual_frame_timeline_slice(ts,dur,upid,layer_name,display_frame_token,surface_frame_token,present_type,jank_type);
      CREATE TABLE expected_frame_timeline_slice(ts,dur,upid,layer_name,display_frame_token,surface_frame_token);
      CREATE TABLE thread_state(ts,dur,utid,state);
      INSERT INTO process VALUES(7,42),(8,43);
      INSERT INTO thread VALUES(2,7,42,'UI'),(3,8,43,'Other');
      INSERT INTO thread_track VALUES(9,2);
      INSERT INTO slice VALUES('TJ45B20h_flutter_123_start',1000000000,10,9),
        ('TJ45B20h_flutter_123_stop',21000000000,10,9);
      INSERT INTO actual_frame_timeline_slice VALUES
        (2000000000,100,7,'ours',11,21,'Late','App Deadline Missed'),
        (2000000000,100,7,'ours',11,21,'Late','App Deadline Missed'),
        (2000000000,100,8,'other',11,22,'Late','App Deadline Missed'),
        (2000000000,100,8,NULL,11,NULL,'On-time','None'),
        (20999999999,100,7,'crossesStop',12,23,'Late','None');
      INSERT INTO expected_frame_timeline_slice VALUES(2000000000,100,7,'ours',11,21);
      INSERT INTO thread_state VALUES(900000000,200000000,2,'R'),(2000000000,100,3,'R');
    """)
    query = lambda sql: [dict(row) for row in db.execute(sql)]
    report = {"reportType": "cadencePresentationTraceLab", "captureReason": "durationReached",
              "requestedDurationMilliseconds": 20000, "instrumentation": "callbackOnly",
              "platformPath": "flutterPainterSignal", "traceRunToken": "123",
              "wallElapsedMicros": 20000000, "evidence": {"callbackCount": 725}}
    for edge in ("start", "stop"):
        report["trace" + edge.title()] = {"name": f"TJ45B20h_flutter_123_{edge}",
            "status": "emitted", "pid": 42, "tid": 42, "roundTripUs": 100}
    out = analyze(report, query)
    rows = out["frameTimeline"]["rows"]
    actual = next(r for r in rows if r["kind"] == "actual" and r["layer"] == "ours")
    assert actual["rows"] == 2 and actual["distinct_surface_tokens"] == 1
    assert not any(r["layer"] in ("other", "crossesStop") for r in rows)
    assert any(r["scope"] == "displayWide" for r in rows)
    assert out["threadStates"]["rows"][0]["clipped_duration_ns"] == 100000000
    assert not out["physicalPresentationVerified"]
    def rejects(candidate):
        try:
            analyze(candidate, query)
        except ValueError:
            return
        raise AssertionError("invalid evidence accepted")
    rejects({**report, "captureReason": "lifecycleInterrupted"})
    rejects({**report, "traceStop": {**report["traceStop"], "status": "disabled"}})
    rejects({**report, "traceStart": {**report["traceStart"], "pid": 43}})
    rejects({**report, "traceStart": {**report["traceStart"], "roundTripUs": 500000}})
    db.execute("INSERT INTO slice VALUES('TJ45B20h_flutter_123_start',1000000001,10,9)")
    rejects(report)
    db.close()
    print("TJ-45O-B20h correlation self-test PASS")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", type=Path)
    parser.add_argument("--trace", type=Path)
    parser.add_argument("--processor", default="trace_processor",
                        help="installed modern Perfetto trace_processor executable")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return
    if not args.report or not args.trace:
        parser.error("--report and --trace required")
    def query(sql):
        try:
            result = subprocess.run([args.processor, "query", "--format", "csv",
                                     str(args.trace), sql], text=True,
                                    capture_output=True, timeout=180, check=True)
        except (OSError, subprocess.SubprocessError) as err:
            raise RuntimeError("Perfetto query failed: " + str(err)) from err
        return list(csv.DictReader(io.StringIO(result.stdout)))
    print(json.dumps(analyze(json.loads(args.report.read_text()), query), indent=2))


if __name__ == "__main__":
    main()
