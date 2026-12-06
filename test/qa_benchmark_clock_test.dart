import 'package:balloon_burst/debug/qa_benchmark_clock.dart';
import 'package:flutter_test/flutter_test.dart';

void ignoreStep(double dt, int index) {}

void main() {
  late QaBenchmarkClock clock;
  setUp(() => clock = QaBenchmarkClock());

  test('catch-up evidence records exact fractional backlog before execution', () {
    expect(clock.catchUpEvents, isEmpty);
    expect(clock.peakCatchUpEvent, isNull);
    expect(clock.omittedCatchUpEvents, 0);
    expect(clock.advance(const Duration(microseconds: 16666), ignoreStep), 0);
    expect(clock.advance(const Duration(microseconds: 66667), ignoreStep), 4);
    expect(clock.catchUpEvents, isEmpty);
    // The first batch left 999980 units. One microsecond crosses a step,
    // but the later long delta must preserve the remaining 40 units.
    expect(clock.advance(const Duration(microseconds: 1), ignoreStep), 1);
    expect(clock.advance(const Duration(microseconds: 100001), (_, index) {
      final event = clock.catchUpEvents.single;
      expect(event.hitIndex, 1);
      expect(event.completedStepsBefore, 5);
      expect(event.activeDeltaMicros, 100001);
      expect(event.pendingUnitsBeforeDelta, 40);
      expect(event.pendingUnitsAfterDelta, 6000100);
      expect(event.dueSteps, 6);
      expect(index, greaterThan(5));
      expect(clock.workloadValid, isFalse);
    }), 4);
    expect(clock.completedSteps, 9);
    expect(clock.pendingSteps, 2);
    expect(clock.catchUpLimitHits, 1);
    expect(clock.peakCatchUpEvent, same(clock.catchUpEvents.single));
    expect(clock.omittedCatchUpEvents, 0);
  });

  test('catch-up evidence distinguishes incoming delay from retained backlog', () {
    expect(clock.advance(const Duration(milliseconds: 200), ignoreStep), 4);
    final firstSnapshot = clock.catchUpEvents;
    expect(clock.advance(Duration.zero, ignoreStep), 4);
    expect(clock.advance(Duration.zero, ignoreStep), 4);
    final events = clock.catchUpEvents;
    expect(events.length, 2);
    expect(firstSnapshot.length, 1);
    expect(events.first.activeDeltaMicros, 200000);
    expect(events.first.pendingUnitsBeforeDelta, 0);
    expect(events.first.pendingUnitsAfterDelta, 12000000);
    expect(events.first.completedStepsBefore, 0);
    expect(events.last.hitIndex, 2);
    expect(events.last.activeDeltaMicros, 0);
    expect(events.last.pendingUnitsBeforeDelta, 8000000);
    expect(events.last.pendingUnitsAfterDelta, 8000000);
    expect(events.last.completedStepsBefore, 4);
    expect(events.last.dueSteps, 8);
    expect(clock.peakCatchUpEvent, same(events.first));
    expect(clock.pendingSteps, 0);
    expect(clock.completedSteps, 12);
    expect(clock.workloadValid, isFalse);
    expect(() => events.clear(), throwsUnsupportedError);
    expect(() => events.add(events.first), throwsUnsupportedError);
  });

  test('catch-up evidence retains earliest events and later peak with exact counts', () {
    const capacity = QaBenchmarkClock.maxRetainedCatchUpEvents;
    expect(capacity, 16);
    // Each isolated 100 ms delay creates six due steps. Drain the
    // remaining two before the next delay to create exact peak ties.
    for (var i = 0; i < capacity + 3; i++) {
      expect(clock.advance(const Duration(milliseconds: 100), ignoreStep), 4);
      expect(clock.advance(Duration.zero, ignoreStep), 2);
    }
    final firstEvents = clock.catchUpEvents;
    final firstPeak = clock.peakCatchUpEvent!;
    expect(firstEvents.length, capacity);
    expect(firstEvents.map((event) => event.hitIndex),
        List.generate(capacity, (i) => i + 1));
    expect(firstPeak, same(firstEvents.first));
    expect(clock.catchUpLimitHits, capacity + 3);
    expect(clock.omittedCatchUpEvents, 3);
    // A fractional increase is a new peak even when whole due steps tie.
    expect(clock.advance(const Duration(microseconds: 100001), ignoreStep), 4);
    final laterPeak = clock.peakCatchUpEvent!;
    expect(laterPeak.hitIndex, capacity + 4);
    expect(laterPeak.completedStepsBefore, (capacity + 3) * 6);
    expect(laterPeak.pendingUnitsBeforeDelta, 0);
    expect(laterPeak.pendingUnitsAfterDelta, 6000060);
    expect(laterPeak.dueSteps, firstPeak.dueSteps);
    expect(clock.catchUpEvents, equals(firstEvents));
    expect(clock.omittedCatchUpEvents, 4);
    expect(clock.catchUpLimitHits, capacity + 4);
    expect(clock.advance(Duration.zero, ignoreStep), 2);
    expect(clock.pendingSteps, 0);
    expect(clock.workloadValid, isFalse);
    expect(firstPeak.pendingUnitsAfterDelta, 6000000);
    expect(clock.peakCatchUpEvent, same(laterPeak));
  });

  test('catch-up evidence survives endpoint stop and rejects later deltas', () {
    final c = QaBenchmarkClock(targetSteps: 2);
    expect(c.advance(const Duration(milliseconds: 100), ignoreStep), 2);
    final events = c.catchUpEvents;
    expect(events.single.completedStepsBefore, 0);
    expect(events.single.dueSteps, 6);
    expect(c.targetReached, isTrue);
    expect(c.workloadValid, isFalse);
    expect(c.pendingSteps, 4);
    c.stop();
    expect(c.advance(const Duration(seconds: 1), ignoreStep), 0);
    expect(c.catchUpLimitHits, 1);
    expect(c.catchUpEvents, equals(events));
    expect(c.peakCatchUpEvent, same(events.single));
  });

  test('catch-up evidence survives failed callback without fabricating hits', () {
    expect(() => clock.advance(const Duration(milliseconds: 100), (_, index) {
      if (index == 2) throw StateError('staged overloaded callback failure');
    }), throwsStateError);
    final event = clock.catchUpEvents.single;
    expect(event.completedStepsBefore, 0);
    expect(event.dueSteps, 6);
    expect(clock.completedSteps, 1);
    expect(clock.pendingSteps, 5);
    expect(clock.workloadValid, isFalse);
    expect(() => clock.advance(Duration.zero, ignoreStep), throwsStateError);
    expect(clock.catchUpLimitHits, 1);
    expect(clock.peakCatchUpEvent, same(event));

    final other = QaBenchmarkClock();
    expect(() => other.advance(const Duration(milliseconds: 20),
        (_, __) => throw StateError('failure without overload')), throwsStateError);
    expect(other.workloadValid, isFalse);
    expect(other.catchUpLimitHits, 0);
    expect(other.catchUpEvents, isEmpty);
    expect(other.peakCatchUpEvent, isNull);
  });

  test('catch-up evidence reset is isolated and preserves old snapshots', () {
    final c = QaBenchmarkClock(targetSteps: 2);
    c.advance(const Duration(milliseconds: 100), ignoreStep);
    clock.advance(const Duration(milliseconds: 200), ignoreStep);
    final saved = c.catchUpEvents;
    final savedPeak = c.peakCatchUpEvent;
    final otherPeak = clock.peakCatchUpEvent;
    c.reset();
    expect(c.targetSteps, 2);
    expect(c.catchUpEvents, isEmpty);
    expect(c.peakCatchUpEvent, isNull);
    expect(c.omittedCatchUpEvents, 0);
    expect(c.catchUpLimitHits, 0);
    expect(c.workloadValid, isTrue);
    expect(c.isStopped, isFalse);
    expect(saved.single.activeDeltaMicros, 100000);
    expect(savedPeak, same(saved.single));
    expect(clock.peakCatchUpEvent, same(otherPeak));
    expect(clock.catchUpLimitHits, 1);
    c.advance(const Duration(milliseconds: 200), ignoreStep);
    expect(c.catchUpEvents.single.hitIndex, 1);
    expect(c.peakCatchUpEvent!.activeDeltaMicros, 200000);
    expect(c.peakCatchUpEvent, isNot(same(savedPeak)));
    expect(saved.single.activeDeltaMicros, 100000);
  });

  test('exact target rejects zero and negative configuration', () {
    expect(() => QaBenchmarkClock(targetSteps: 0), throwsArgumentError);
    expect(() => QaBenchmarkClock(targetSteps: -1), throwsArgumentError);
    expect(clock.targetSteps, isNull);
    expect(clock.targetReached, isFalse);
    expect(clock.isStopped, isFalse);
  });

  test('exact target produces identical steps across frame schedules', () {
    // Test a non-round endpoint too, so the final physical batch can contain
    // more due steps than the target permits.
    for (final target in [600, 601]) {
      for (final pattern in [
        [10000],
        [50000],
        [1000, 49000, 17000, 33000],
      ]) {
        final c = QaBenchmarkClock(targetSteps: target);
        final trace = <int>[];
        var callback = 0;
        while (!c.isStopped && callback < 2000) {
          c.advance(Duration(microseconds: pattern[callback % pattern.length]),
              (dt, index) {
            expect(dt, QaBenchmarkClock.stepSeconds);
            expect(c.completedSteps, index - 1);
            expect(c.targetReached, isFalse);
            trace.add(index);
          });
          callback++;
        }
        expect(c.targetReached, isTrue);
        expect(c.isStopped, isTrue);
        expect(c.targetSteps, target);
        expect(c.completedSteps, target);
        expect(c.elapsedMilliseconds, target * 1000 ~/ 60);
        expect(c.workloadValid, isTrue);
        expect(c.catchUpLimitHits, 0);
        expect(trace, List.generate(target, (i) => i + 1));
        final pending = c.pendingSteps;
        for (final delta in [Duration.zero, const Duration(seconds: 10)]) {
          expect(c.advance(delta, (_, __) => fail('Target overshoot')), 0);
        }
        expect(c.completedSteps, target);
        expect(c.pendingSteps, pending);
        expect(c.workloadValid, isTrue);
      }
    }
  });

  for (var target = 1; target <= 4; target++) {
    final endpoint = target;
    test('exact target stops at batch position $endpoint', () {
      final c = QaBenchmarkClock(targetSteps: endpoint);
      final trace = <int>[];
      expect(c.advance(const Duration(microseconds: 66667), (_, index) {
        trace.add(index);
        expect(c.targetReached, isFalse);
        expect(c.isStopped, isFalse);
      }), endpoint);
      expect(trace, List.generate(endpoint, (i) => i + 1));
      expect(c.completedSteps, endpoint);
      expect(c.pendingSteps, 4 - endpoint);
      expect(c.targetReached, isTrue);
      expect(c.isStopped, isTrue);
      expect(c.workloadValid, isTrue);
    });
  }

  test('early stop is distinct from exact target completion', () {
    final c = QaBenchmarkClock(targetSteps: 4);
    expect(c.advance(const Duration(microseconds: 66667), (_, index) {
      if (index == 2) c.stop();
    }), 2);
    expect(c.completedSteps, 2);
    expect(c.pendingSteps, 2);
    expect(c.isStopped, isTrue);
    expect(c.targetReached, isFalse);
    expect(c.workloadValid, isTrue);
    expect(c.advance(Duration.zero, ignoreStep), 0);
  });

  test('natural terminal step coinciding with exact target counts once', () {
    final c = QaBenchmarkClock(targetSteps: 3);
    final trace = <int>[];
    expect(c.advance(const Duration(microseconds: 66667), (_, index) {
      trace.add(index);
      if (index == 3) c.stop();
    }), 3);
    expect(trace, [1, 2, 3]);
    expect(c.targetReached, isTrue);
    expect(c.isStopped, isTrue);
    expect(c.pendingSteps, 1);
    expect(c.advance(Duration.zero, ignoreStep), 0);
  });

  test('exact endpoint does not conceal overloaded incoming frame', () {
    final c = QaBenchmarkClock(targetSteps: 2);
    expect(c.advance(const Duration(milliseconds: 100), ignoreStep), 2);
    expect(c.completedSteps, 2);
    expect(c.targetReached, isTrue);
    expect(c.isStopped, isTrue);
    expect(c.pendingSteps, 4);
    expect(c.catchUpLimitHits, 1);
    expect(c.workloadValid, isFalse);
    expect(c.advance(Duration.zero, ignoreStep), 0);
    expect(c.pendingSteps, 4);
    expect(c.catchUpLimitHits, 1);
  });

  test('failed endpoint callback never counts as completion', () {
    final c = QaBenchmarkClock(targetSteps: 2);
    expect(() => c.advance(const Duration(milliseconds: 50), (_, index) {
      if (index == 2) throw StateError('staged endpoint failure');
    }), throwsStateError);
    expect(c.completedSteps, 1);
    expect(c.pendingSteps, 2);
    expect(c.targetReached, isFalse);
    expect(c.workloadValid, isFalse);
    expect(() => c.advance(Duration.zero, ignoreStep), throwsStateError);
    c.stop();
    expect(c.targetReached, isFalse);
    expect(c.isStopped, isTrue);
  });

  test('reset preserves exact target but clears prior endpoint and overload', () {
    final c = QaBenchmarkClock(targetSteps: 2);
    c.advance(const Duration(milliseconds: 100), ignoreStep);
    expect(c.targetReached, isTrue);
    expect(c.workloadValid, isFalse);
    c.reset();
    expect(c.targetSteps, 2);
    expect(c.targetReached, isFalse);
    expect(c.isStopped, isFalse);
    expect(c.completedSteps, 0);
    expect(c.pendingSteps, 0);
    expect(c.catchUpLimitHits, 0);
    expect(c.workloadValid, isTrue);
    expect(c.advance(const Duration(microseconds: 16666), ignoreStep), 0);
    expect(c.advance(const Duration(microseconds: 1), ignoreStep), 1);
    expect(c.targetReached, isFalse);
    expect(c.advance(const Duration(microseconds: 16667), ignoreStep), 1);
    expect(c.targetReached, isTrue);
    expect(c.completedSteps, 2);
    expect(c.isStopped, isTrue);
    expect(c.pendingSteps, 0);
    expect(c.workloadValid, isTrue);
  });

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
