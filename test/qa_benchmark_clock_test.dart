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

  for (var terminalStep = 1; terminalStep <= 4; terminalStep++) {
    final stopAt = terminalStep;
    test('terminal step $stopAt is counted and blocks later batch steps', () {
      final indices = <int>[];
      expect(clock.isStopped, isFalse);
      expect(
        clock.advance(const Duration(microseconds: 66667), (dt, index) {
          expect(dt, QaBenchmarkClock.stepSeconds);
          indices.add(index);
          expect(clock.completedSteps, index - 1);
          if (index == stopAt) {
            clock.stop();
            clock.stop();
            expect(clock.isStopped, isTrue);
          }
        }),
        stopAt,
      );
      expect(indices, List.generate(stopAt, (i) => i + 1));
      expect(clock.isStopped, isTrue);
      expect(clock.completedSteps, stopAt);
      expect(clock.elapsedMilliseconds, stopAt * 1000 ~/ 60);
      expect(clock.pendingSteps, 4 - stopAt);
      expect(clock.catchUpLimitHits, 0);
      expect(clock.workloadValid, isTrue);

      for (final delta in [Duration.zero, const Duration(seconds: 1)]) {
        expect(clock.advance(delta, (_, index) => fail('Unexpected step')), 0);
      }
      expect(clock.completedSteps, stopAt);
      expect(clock.elapsedMilliseconds, stopAt * 1000 ~/ 60);
      expect(clock.pendingSteps, 4 - stopAt);
      expect(clock.catchUpLimitHits, 0);
      expect(clock.workloadValid, isTrue);
    });
  }

  test('stop before first advance rejects all simulation without adding time', () {
    clock.stop();
    clock.stop();
    expect(clock.isStopped, isTrue);
    expect(
      clock.advance(const Duration(seconds: 1), (_, index) => fail('Unexpected step')),
      0,
    );
    expect(clock.completedSteps, 0);
    expect(clock.pendingSteps, 0);
    expect(clock.elapsedMilliseconds, 0);
    expect(clock.catchUpLimitHits, 0);
    expect(clock.workloadValid, isTrue);
  });

  test('stop between callbacks preserves completed time and backlog', () {
    expect(clock.advance(const Duration(milliseconds: 100), ignoreStep), 4);
    clock.stop();
    expect(clock.advance(Duration.zero, (_, index) => fail('Unexpected step')), 0);
    expect(clock.isStopped, isTrue);
    expect(clock.completedSteps, 4);
    expect(clock.pendingSteps, 2);
    expect(clock.elapsedMilliseconds, 66);
    expect(clock.catchUpLimitHits, 1);
    expect(clock.workloadValid, isFalse);
  });

  test('reset after terminal step clears latch, backlog and fractional time', () {
    clock.advance(const Duration(microseconds: 70000), (_, index) {
      if (index == 2) clock.stop();
    });
    expect(clock.isStopped, isTrue);
    expect(clock.pendingSteps, 2);
    clock.reset();
    expect(clock.isStopped, isFalse);
    expect(clock.completedSteps, 0);
    expect(clock.pendingSteps, 0);
    expect(clock.elapsedMilliseconds, 0);
    expect(clock.catchUpLimitHits, 0);
    expect(clock.workloadValid, isTrue);
    expect(clock.advance(const Duration(microseconds: 16666), ignoreStep), 0);
    expect(clock.advance(const Duration(microseconds: 1), (_, index) {
      expect(index, 1);
    }), 1);
    expect(clock.completedSteps, 1);
  });

  test('terminal step cannot erase existing catch-up invalidity', () {
    expect(clock.advance(const Duration(milliseconds: 200), (_, index) {
      if (index == 2) clock.stop();
    }), 2);
    expect(clock.isStopped, isTrue);
    expect(clock.completedSteps, 2);
    expect(clock.pendingSteps, 10);
    expect(clock.catchUpLimitHits, 1);
    expect(clock.workloadValid, isFalse);
    expect(clock.advance(const Duration(seconds: 1), ignoreStep), 0);
    expect(clock.pendingSteps, 10);
    expect(clock.catchUpLimitHits, 1);
    expect(clock.workloadValid, isFalse);
    clock.reset();
    expect(clock.isStopped, isFalse);
    expect(clock.workloadValid, isTrue);
    expect(clock.catchUpLimitHits, 0);
  });

  test('stop followed by callback failure never counts failed terminal step', () {
    final attempted = <int>[];
    final failure = StateError('synthetic terminal failure');
    expect(
      () => clock.advance(const Duration(microseconds: 66667), (_, index) {
        attempted.add(index);
        if (index == 2) {
          clock.stop();
          throw failure;
        }
      }),
      throwsA(same(failure)),
    );
    expect(attempted, [1, 2]);
    expect(clock.isStopped, isTrue);
    expect(clock.completedSteps, 1);
    expect(clock.elapsedMilliseconds, 16);
    expect(clock.pendingSteps, 3);
    expect(clock.workloadValid, isFalse);
    expect(() => clock.advance(Duration.zero, ignoreStep), throwsStateError);
    clock.reset();
    expect(clock.isStopped, isFalse);
    expect(clock.workloadValid, isTrue);
    expect(clock.advance(const Duration(milliseconds: 17), ignoreStep), 1);
  });

  test('stopping one clock never stops an independent clock', () {
    final other = QaBenchmarkClock();
    clock.advance(const Duration(milliseconds: 50), (_, index) => clock.stop());
    expect(clock.isStopped, isTrue);
    expect(clock.completedSteps, 1);
    expect(other.isStopped, isFalse);
    expect(other.advance(const Duration(milliseconds: 50), ignoreStep), 3);
    expect(other.completedSteps, 3);
    expect(other.workloadValid, isTrue);
    clock.reset();
    expect(other.completedSteps, 3);
    expect(other.isStopped, isFalse);
  });
}
