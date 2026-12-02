/// Benchmark-only simulation time. Does not schedule frames or read wall time.
///
/// Feed nonnegative active ticker deltas, excluding lifecycle pauses.
/// Each successful callback advances exactly one logical 60 Hz step.
/// A backlog is retained, never silently discarded. Any catch-up limit hit
/// invalidates workload comparison until reset.
class QaBenchmarkClock {
  static const int stepsPerSecond = 60;
  static const int maxStepsPerFrame = 4;
  static const int _unitsPerStep = Duration.microsecondsPerSecond;
  static const double stepSeconds = 1.0 / stepsPerSecond;

  int _pendingUnits = 0;
  int _completedSteps = 0;
  int _catchUpLimitHits = 0;
  bool _advancing = false;
  bool _stepFailed = false;

  int get completedSteps => _completedSteps;
  int get pendingSteps => _pendingUnits ~/ _unitsPerStep;
  int get catchUpLimitHits => _catchUpLimitHits;
  bool get workloadValid => _catchUpLimitHits == 0 && !_stepFailed;
  int get elapsedMilliseconds =>
      _completedSteps * Duration.millisecondsPerSecond ~/ stepsPerSecond;

  /// Callback receives the fixed dt and the logical end-of-step index.
  /// Zero delta can drain existing backlog. Callers must stop advancing
  /// when the benchmark ends; lifecycle gaps must not be supplied as deltas.
  int advance(
    Duration activeDelta,
    void Function(double dt, int stepIndex) simulate,
  ) {
    if (activeDelta.isNegative) {
      throw ArgumentError.value(activeDelta, 'activeDelta', 'must be nonnegative');
    }
    if (_advancing || _stepFailed) {
      throw StateError('Benchmark clock is busy or requires reset');
    }
    _pendingUnits += activeDelta.inMicroseconds * stepsPerSecond;
    if (pendingSteps > maxStepsPerFrame) _catchUpLimitHits++;
    var executed = 0;
    _advancing = true;
    try {
      while (pendingSteps > 0 && executed < maxStepsPerFrame) {
        simulate(stepSeconds, _completedSteps + 1);
        _pendingUnits -= _unitsPerStep;
        _completedSteps++;
        executed++;
      }
    } catch (_) {
      // A callback may have partially mutated gameplay state. Do not retry
      // that step or treat this run as comparable.
      _stepFailed = true;
      rethrow;
    } finally {
      _advancing = false;
    }
    return executed;
  }

  void reset() {
    if (_advancing) throw StateError('Cannot reset during simulation');
    _pendingUnits = 0;
    _completedSteps = 0;
    _catchUpLimitHits = 0;
    _stepFailed = false;
  }
}
