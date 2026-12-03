import 'package:balloon_burst/debug/qa_benchmark_clock.dart';
import 'package:flutter_test/flutter_test.dart';

void ignoreStep(double dt, int index) {}

void main() {
  late QaBenchmarkClock clock;
  setUp(() => clock = QaBenchmarkClock());

  test('one active second executes exactly sixty fixed steps', () {
    final indices = <int>[];
    for (var i = 0; i < 60; i++) {
      final us = (i + 1) * 1000000 ~/ 60 - i * 1000000 ~/ 60;
      clock.advance(Duration(microseconds: us), (dt, index) {
        expect(dt, 1 / 60);
        indices.add(index);
      });
    }
    expect(indices, List.generate(60, (i) => i + 1));
    expect(clock.completedSteps, 60);
    expect(clock.elapsedMilliseconds, 1000);
    expect(clock.pendingSteps, 0);
    expect(clock.workloadValid, isTrue);
  });

  test('fractional time survives across callbacks', () {
    expect(clock.advance(const Duration(microseconds: 16666), ignoreStep), 0);
    expect(clock.advance(Duration.zero, ignoreStep), 0);
    expect(clock.advance(const Duration(microseconds: 1), ignoreStep), 1);
    expect(clock.advance(const Duration(microseconds: 16666), ignoreStep), 0);
    expect(clock.advance(const Duration(microseconds: 1), ignoreStep), 1);
    expect(clock.completedSteps, 2);
    expect(clock.workloadValid, isTrue);
  });

  test('different frame schedules reproduce identical logical step sequences', () {
    List<List<num>> replay(List<int> pattern) {
      final c = QaBenchmarkClock();
      final trace = <List<num>>[];
      for (var i = 0; i < 100; i++) {
        for (final us in pattern) {
          c.advance(Duration(microseconds: us),
              (dt, index) => trace.add([dt, index]));
        }
      }
      expect(c.completedSteps, 600);
      expect(c.elapsedMilliseconds, 10000);
      expect(c.pendingSteps, 0);
      expect(c.workloadValid, isTrue);
      return trace;
    }

    final regular = replay([20000, 20000, 20000, 20000, 20000]);
    final irregular = replay([1000, 49000, 17000, 33000]);
    expect(irregular, equals(regular));
  });

  test('one hour of active time has no accumulated rounding drift', () {
    var lastIndex = 0;
    for (var i = 0; i < 216000; i++) {
      final us = (i + 1) * 1000000 ~/ 60 - i * 1000000 ~/ 60;
      clock.advance(Duration(microseconds: us), (_, index) {
        lastIndex = index;
      });
    }
    expect(lastIndex, 216000);
    expect(clock.completedSteps, 216000);
    expect(clock.elapsedMilliseconds, 3600000);
    expect(clock.pendingSteps, 0);
    expect(clock.catchUpLimitHits, 0);
    expect(clock.workloadValid, isTrue);
  });

  test('exactly four due steps stay within the processing budget', () {
    expect(clock.advance(const Duration(microseconds: 66667), ignoreStep), 4);
    expect(clock.pendingSteps, 0);
    expect(clock.catchUpLimitHits, 0);
    expect(clock.workloadValid, isTrue);
  });

  test('catch-up cap preserves backlog and permanently marks run invalid', () {
    final indices = <int>[];
    void record(double dt, int index) => indices.add(index);
    expect(clock.advance(const Duration(milliseconds: 200), record), 4);
    expect(clock.pendingSteps, 8);
    expect(clock.catchUpLimitHits, 1);
    expect(clock.workloadValid, isFalse);
    expect(clock.advance(Duration.zero, record), 4);
    expect(clock.pendingSteps, 4);
    expect(clock.catchUpLimitHits, 2);
    expect(clock.advance(Duration.zero, record), 4);
    expect(clock.pendingSteps, 0);
    expect(clock.catchUpLimitHits, 2);
    expect(clock.completedSteps, 12);
    expect(clock.elapsedMilliseconds, 200);
    expect(indices, List.generate(12, (i) => i + 1));
    expect(clock.workloadValid, isFalse);
  });

  test('logical timestamps follow completed steps not incoming wall time', () {
    final times = <int>[];
    clock.advance(const Duration(milliseconds: 100), (_, index) {
      expect(clock.completedSteps, index - 1);
      times.add(clock.elapsedMilliseconds);
    });
    expect(times, [0, 16, 33, 50]);
    expect(clock.elapsedMilliseconds, 66);
    expect(clock.pendingSteps, 2);
    clock.advance(Duration.zero, ignoreStep);
    expect(clock.elapsedMilliseconds, 100);
  });

  test('negative delta is rejected without mutating accumulated time', () {
    clock.advance(const Duration(milliseconds: 10), ignoreStep);
    expect(() => clock.advance(const Duration(microseconds: -1), ignoreStep),
        throwsArgumentError);
    expect(clock.completedSteps, 0);
    expect(clock.pendingSteps, 0);
    expect(clock.workloadValid, isTrue);
    expect(clock.advance(const Duration(milliseconds: 7), ignoreStep), 1);
  });

  test('callback failure prevents retry of a partially executed step', () {
    final attempted = <int>[];
    final failure = StateError('synthetic callback failure');
    expect(
      () => clock.advance(const Duration(milliseconds: 50), (_, index) {
        attempted.add(index);
        if (index == 2) throw failure;
      }),
      throwsA(same(failure)),
    );
    expect(attempted, [1, 2]);
    expect(clock.completedSteps, 1);
    expect(clock.pendingSteps, 2);
    expect(clock.workloadValid, isFalse);
    expect(() => clock.advance(Duration.zero, ignoreStep), throwsStateError);
    expect(clock.completedSteps, 1);
    clock.reset();
    expect(clock.workloadValid, isTrue);
    expect(clock.advance(const Duration(milliseconds: 17), ignoreStep), 1);
  });

  test('reentrant advance is rejected without adding time', () {
    clock.advance(const Duration(milliseconds: 17), (_, index) {
      expect(() => clock.advance(const Duration(seconds: 1), ignoreStep),
          throwsStateError);
    });
    expect(clock.completedSteps, 1);
    expect(clock.pendingSteps, 0);
    expect(clock.workloadValid, isTrue);
  });

  test('reset during callback is rejected without clearing active state', () {
    clock.advance(const Duration(milliseconds: 50), (_, index) {
      expect(clock.reset, throwsStateError);
      expect(clock.completedSteps, index - 1);
    });
    expect(clock.completedSteps, 3);
    expect(clock.workloadValid, isTrue);
  });

  test('reset clears backlog, fractional time, counters and invalidity', () {
    clock.advance(const Duration(microseconds: 200001), ignoreStep);
    expect(clock.workloadValid, isFalse);
    clock.reset();
    expect(clock.completedSteps, 0);
    expect(clock.pendingSteps, 0);
    expect(clock.elapsedMilliseconds, 0);
    expect(clock.catchUpLimitHits, 0);
    expect(clock.workloadValid, isTrue);
    expect(clock.advance(const Duration(microseconds: 16666), ignoreStep), 0);
    expect(clock.advance(const Duration(microseconds: 1), ignoreStep), 1);
  });

  test('independent clocks never share time or invalidity', () {
    final other = QaBenchmarkClock();
    clock.advance(const Duration(milliseconds: 200), ignoreStep);
    other.advance(const Duration(milliseconds: 50), ignoreStep);
    expect(clock.completedSteps, 4);
    expect(clock.workloadValid, isFalse);
    expect(other.completedSteps, 3);
    expect(other.pendingSteps, 0);
    expect(other.workloadValid, isTrue);
    clock.reset();
    expect(other.completedSteps, 3);
    expect(other.elapsedMilliseconds, 50);
  });
}
