import 'package:balloon_burst/debug/release_motion_stats.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('paired clock categories, exact thresholds and bounded counters', () {
    var wall = 0;
    var engine = 0;
    final stats = ReleaseMotionStats(nowUs: () => wall);
    stats.observe(engine);
    void pair(int e, int w) {
      engine += e;
      wall += w;
      stats.observe(engine);
    }
    pair(16667, 16667);
    pair(16667, 46000);
    pair(50000, 16000);
    pair(35715, 35715);
    pair(35714, 35714);
    pair(33333, 50001);
    expect(stats.pairs, 6);
    expect(stats.wallOnly, 2);
    expect(stats.engineOnly, 1);
    expect(stats.both, 1);
    expect(stats.neither, 2);
    expect(stats.wallAtMost16700, 2);
    expect(stats.wallOver16700To33333, 0);
    expect(stats.wallOver33333To50000, 3);
    expect(stats.wallOver50000, 1);
    expect(stats.worstWallUs, 50001);
    expect(stats.worstEngineUs, 50000);
    expect(stats.maxIntervalDifferenceUs, 34000);
    expect(stats.reportFields, contains('releaseMotionWallHitches: 3'));
  });

  test('pause, replay and invalid timestamps never become synthetic hitches', () {
    var wall = 0;
    final stats = ReleaseMotionStats(nowUs: () => wall);
    stats.observe(0);
    wall = 16667;
    stats.observe(16667);
    stats.breakInterval();
    wall += 5000000;
    stats.observe(5016667);
    expect(stats.pairs, 1);
    wall += 16667;
    stats.observe(5033334);
    stats.observe(5033334);
    expect(stats.invalidPairs, 1);
    expect(stats.pairs, 2);
    stats.reset();
    wall += 10000000;
    stats.observe(0);
    expect(stats.pairs, 0);
    expect(stats.invalidPairs, 0);
    expect(stats.wallElapsedUs, 0);
    expect(stats.worstWallUs, 0);
    expect(stats.wallOnly + stats.both + stats.engineOnly + stats.neither, 0);
  });

  test('diagnostics are opt-in, independent of debug mode', () {
    expect(ReleaseMotionFlags.enabled,
        const bool.fromEnvironment('TJ45O_RELEASE_MOTION'));
  });
}
