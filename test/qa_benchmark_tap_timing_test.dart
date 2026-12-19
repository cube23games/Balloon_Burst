import 'package:balloon_burst/debug/debug_log.dart';
import 'package:balloon_burst/debug/qa_benchmark_clock.dart';
import 'package:balloon_burst/engine/momentum/momentum_controller.dart';
import 'package:balloon_burst/engine/speed/speed_curve.dart';
import 'package:balloon_burst/engine/tier/tier_controller.dart';
import 'package:balloon_burst/game/game_controller.dart';
import 'package:balloon_burst/game/game_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final epoch = DateTime.utc(2000);
  GameController controller({DateTime Function()? now}) => GameController(
        momentum: MomentumController(),
        tier: TierController(),
        speed: const SpeedCurve(),
        gameState: GameState(debugLog: DebugLog.isolated()),
        tapNow: now,
      );

  for (final gap in [114, 115, 255, 256]) {
    test('injected tap timing preserves the ${gap}ms rhythm boundary', () {
      var now = epoch;
      final game = controller(now: () => now);
      game.registerTap(hit: true);
      now = now.add(Duration(milliseconds: gap));
      game.registerTap(hit: true);
      final qualifies = gap >= 115 && gap <= 255;
      expect(game.timingChain, qualifies ? 2 : 1);
      expect(game.timingLockActive, isFalse);
      now = now.add(Duration(milliseconds: gap));
      game.registerTap(hit: true);
      expect(game.timingChain, qualifies ? 3 : 1);
      expect(game.timingLockActive, qualifies);
      expect(game.lastTapTime, now);
      expect(game.timeSinceLastTap, Duration.zero);
    });
  }

  test('miss breaks logical timing lock and the next hit starts a new chain', () {
    var now = epoch;
    final game = controller(now: () => now);
    for (var i = 0; i < 3; i++) {
      game.registerTap(hit: true, perfect: true);
      now = now.add(const Duration(milliseconds: 150));
    }
    expect(game.timingChain, 3);
    expect(game.timingLockActive, isTrue);
    expect(game.perfectChain, 3);
    game.registerTap(hit: false);
    expect(game.timingChain, 0);
    expect(game.timingLockActive, isFalse);
    expect(game.perfectChain, 0);
    expect(game.missCount, 1);
    expect(game.lastTapTime, now);
    now = now.add(const Duration(milliseconds: 150));
    game.registerTap(hit: true);
    expect(game.timingChain, 1);
    expect(game.timingLockActive, isFalse);
    expect(game.perfectHits, 3);
  });

  test('last tap age uses injected time at the strict mercy boundary', () {
    var now = epoch;
    final game = controller(now: () => now);
    const mercy = Duration(milliseconds: 120);
    expect(game.timeSinceLastTap, isNull);
    game.registerTap(hit: false);
    expect(game.lastTapTime, epoch);
    expect(game.timeSinceLastTap, Duration.zero);
    now = epoch.add(const Duration(microseconds: 119999));
    expect(game.timeSinceLastTap, const Duration(microseconds: 119999));
    expect(game.timeSinceLastTap! < mercy, isTrue);
    // Repeated reads cannot advance a frozen logical clock.
    expect(game.timeSinceLastTap! < mercy, isTrue);
    now = epoch.add(mercy);
    expect(game.timeSinceLastTap, mercy);
    expect(game.timeSinceLastTap! < mercy, isFalse);
    game.registerTap(hit: true);
    expect(game.timeSinceLastTap, Duration.zero);
  });

  test('independent controllers never share tap timestamps or timing lock', () {
    var firstNow = epoch;
    var secondNow = epoch.add(const Duration(seconds: 100));
    final first = controller(now: () => firstNow);
    final second = controller(now: () => secondNow);
    first.registerTap(hit: true);
    firstNow = firstNow.add(const Duration(milliseconds: 150));
    first.registerTap(hit: true);
    expect(second.timeSinceLastTap, isNull);
    expect(second.timingChain, 0);
    second.registerTap(hit: true);
    firstNow = firstNow.add(const Duration(milliseconds: 150));
    first.registerTap(hit: true);
    secondNow = secondNow.add(const Duration(milliseconds: 50));
    expect(first.timingLockActive, isTrue);
    expect(second.timingLockActive, isFalse);
    expect(second.timeSinceLastTap, const Duration(milliseconds: 50));
    expect(first.timeSinceLastTap, Duration.zero);
  });

  test('fixed-step tap timing matches across ticker partitions', () {
    List<Object?> replay(List<int> partition) {
      final clock = QaBenchmarkClock();
      var now = epoch;
      final game = controller(now: () => now);
      final evidence = <Object?>[];
      for (var block = 0; block < 10; block++) {
        for (final us in partition) {
          clock.advance(Duration(microseconds: us), (dt, step) {
            now = epoch.add(Duration(
              microseconds: step * Duration.microsecondsPerSecond ~/
                  QaBenchmarkClock.stepsPerSecond,
            ));
            game.update([], dt);
            if (step % 9 == 0) {
              game.registerTap(hit: step != 36, perfect: step != 36);
            }
            evidence.add([
              step,
              game.timingChain,
              game.timingLockActive,
              game.timeSinceLastTap?.inMicroseconds,
              game.perfectChain,
              game.missCount,
              game.accuracy01,
            ]);
          });
        }
      }
      expect(clock.completedSteps, 60);
      expect(clock.pendingSteps, 0);
      expect(clock.workloadValid, isTrue);
      expect(game.gameState.framesSinceStart, 60);
      expect(game.missCount, 1);
      expect(game.perfectHits, 5);
      expect(game.timingChain, 2);
      expect(evidence, hasLength(60));
      return evidence;
    }

    final fast = replay(List<int>.filled(10, 10000));
    expect(replay([50000, 50000]), equals(fast));
    expect(replay([1000, 49000, 17000, 33000]), equals(fast));
  });

  test('ordinary controller still defaults to wall-clock tap timestamps', () {
    final game = controller();
    expect(game.timeSinceLastTap, isNull);
    final before = DateTime.now();
    game.registerTap(hit: true);
    final after = DateTime.now();
    expect(game.lastTapTime!.isBefore(before), isFalse);
    expect(game.lastTapTime!.isAfter(after), isFalse);
  });
}
