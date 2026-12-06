/// Immutable evidence of a catch-up limit hit, before executing its batch.
/// Pending units use the clock's integer time accumulator: one logical
/// step is 1,000,000 units, and each active microsecond adds 60 units.
/// This preserves fractional backlog without rounding or wall-clock reads.
class QaBenchmarkCatchUpEvent {
  final int hitIndex;
  final int completedStepsBefore;
  final int activeDeltaMicros;
  final int pendingUnitsBeforeDelta;
  final int pendingUnitsAfterDelta;

  const QaBenchmarkCatchUpEvent._({
    required this.hitIndex,
    required this.completedStepsBefore,
    required this.activeDeltaMicros,
    required this.pendingUnitsBeforeDelta,
    required this.pendingUnitsAfterDelta,
  });

  int get dueSteps =>
      pendingUnitsAfterDelta ~/ QaBenchmarkClock._unitsPerStep;
}

/// Benchmark-only simulation time. Does not schedule frames or read wall time.
///
/// Feed nonnegative active ticker deltas, excluding lifecycle pauses.
/// Each successful callback advances exactly one logical 60 Hz step.
/// A backlog is retained, never silently discarded. Any catch-up limit hit
/// invalidates workload comparison until reset.
class QaBenchmarkClock {
  static const int stepsPerSecond = 60;
  static const int maxStepsPerFrame = 4;
  static const int maxRetainedCatchUpEvents = 16;
  static const int _unitsPerStep = Duration.microsecondsPerSecond;
  static const double stepSeconds = 1.0 / stepsPerSecond;

  /// Optional exact logical endpoint. Null preserves open-ended operation.
  /// Reset retains this configuration; a different target needs a new clock.
  final int? targetSteps;

  QaBenchmarkClock({this.targetSteps}) {
    final target = targetSteps;
    if (target != null && target <= 0) {
      throw ArgumentError.value(target, 'targetSteps', 'must be positive');
    }
  }

  /// Reaching the endpoint does not certify clock validity or render speed.
  /// Early terminal gameplay and operator stops may finish below the target.
  bool get targetReached =>
      targetSteps != null && _completedSteps == targetSteps;

  int _pendingUnits = 0;
  int _completedSteps = 0;
  int _catchUpLimitHits = 0;
  final List<QaBenchmarkCatchUpEvent> _catchUpEvents = [];
  QaBenchmarkCatchUpEvent? _peakCatchUpEvent;
  bool _advancing = false;
  bool _stepFailed = false;
  bool _stopped = false;

  /// A terminal run cannot advance again until reset.
  bool get isStopped => _stopped;
  int get completedSteps => _completedSteps;
  int get pendingSteps => _pendingUnits ~/ _unitsPerStep;
  int get catchUpLimitHits => _catchUpLimitHits;

  /// Keep the earliest hits in chronological order. Counts remain exact
  /// even after the retained sample reaches capacity. The separate peak
  /// preserves the largest due backlog, with earliest-hit tie breaking.
  /// Returned lists are immutable snapshots, not live views of the clock.
  List<QaBenchmarkCatchUpEvent> get catchUpEvents =>
      List<QaBenchmarkCatchUpEvent>.unmodifiable(_catchUpEvents);
  int get omittedCatchUpEvents => _catchUpLimitHits - _catchUpEvents.length;
  QaBenchmarkCatchUpEvent? get peakCatchUpEvent => _peakCatchUpEvent;
  bool get workloadValid => _catchUpLimitHits == 0 && !_stepFailed;
  int get elapsedMilliseconds =>
      _completedSteps * Duration.millisecondsPerSecond ~/ stepsPerSecond;

  /// Callback receives the fixed dt and the logical end-of-step index.
  /// Zero delta can drain existing backlog. Call [stop] when the run ends,
  /// including from within a simulation callback. The successful terminal
  /// step is counted, but no subsequent steps execute until reset.
  /// Lifecycle gaps must not be supplied as deltas.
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
    if (_stopped) return 0;
    final pendingBeforeDelta = _pendingUnits;
    final deltaMicros = activeDelta.inMicroseconds;
    _pendingUnits += deltaMicros * stepsPerSecond;
    // Preserve the existing conservative overload rule even near a target.
    // A short remaining workload must not conceal an overloaded frame.
    if (pendingSteps > maxStepsPerFrame) {
      _catchUpLimitHits++;
      final peak = _peakCatchUpEvent;
      final retain = _catchUpEvents.length < maxRetainedCatchUpEvents;
      final newPeak = peak == null ||
          _pendingUnits > peak.pendingUnitsAfterDelta;
      if (retain || newPeak) {
        final event = QaBenchmarkCatchUpEvent._(
          hitIndex: _catchUpLimitHits,
          completedStepsBefore: _completedSteps,
          activeDeltaMicros: deltaMicros,
          pendingUnitsBeforeDelta: pendingBeforeDelta,
          pendingUnitsAfterDelta: _pendingUnits,
        );
        if (retain) _catchUpEvents.add(event);
        if (newPeak) _peakCatchUpEvent = event;
      }
    }
    var executed = 0;
    _advancing = true;
    try {
      while (!_stopped && pendingSteps > 0 && executed < maxStepsPerFrame) {
        simulate(stepSeconds, _completedSteps + 1);
        _pendingUnits -= _unitsPerStep;
        _completedSteps++;
        executed++;
        // Count the successful endpoint step before stopping. Retain any
        // unused incoming time as evidence, never execute beyond the target.
        if (targetReached) stop();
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

  /// Permanently stops this run without erasing its timing evidence.
  /// Safe and idempotent inside or outside a simulation callback. A callback
  /// that stops and then throws still follows the existing failure contract.
  /// Unexecuted backlog is retained for inspection, not replayed.
  void stop() {
    _stopped = true;
  }

  void reset() {
    if (_advancing) throw StateError('Cannot reset during simulation');
    _pendingUnits = 0;
    _completedSteps = 0;
    _catchUpLimitHits = 0;
    _catchUpEvents.clear();
    _peakCatchUpEvent = null;
    _stepFailed = false;
    _stopped = false;
  }
}
