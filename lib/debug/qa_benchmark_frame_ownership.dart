/// The key domain is fixed for the entire lifetime of an ownership tracker.
/// Legacy timestamp matching is retained for regression comparison only.
/// Engine frame numbers must be validated on the target device.
enum QaBenchmarkFrameIdentity { schedulerTimestamp, engineFrameNumber }

/// Benchmark-only ownership bookkeeping for asynchronous Flutter timings.
///
/// Registration and receipt must use the same explicitly selected key
/// domain. No clock conversion, nearest-neighbor matching, fallback to a
/// different identity domain, extra frame requests or timers.
class QaBenchmarkFrameOwnership {
  static const int maxPendingFrames = 256;

  final QaBenchmarkFrameIdentity identity;

  QaBenchmarkFrameOwnership({
    this.identity = QaBenchmarkFrameIdentity.schedulerTimestamp,
  });

  /// Select the registration key from the observation made in the active
  /// frame callback. A negative engine frame number is unavailable, not
  /// permission to substitute a timestamp.
  bool registerObservedFrame({
    required int schedulerTimestampUs,
    required int engineFrameNumber,
  }) => registerFrame(identity == QaBenchmarkFrameIdentity.engineFrameNumber
      ? engineFrameNumber
      : schedulerTimestampUs);

  /// Select the corresponding receipt key from the asynchronous timing.
  /// Missing engine numbers are unmatched rather than guessed.
  bool acceptObservedTiming({
    required int vsyncStartUs,
    required int engineFrameNumber,
  }) => acceptTiming(identity == QaBenchmarkFrameIdentity.engineFrameNumber
      ? engineFrameNumber
      : vsyncStartUs);

  final Set<int> _pending = <int>{};
  int? _lastRegisteredKey;
  int _registered = 0;
  int _matched = 0;
  int _matchedAfterSeal = 0;
  int _unmatched = 0;
  int _capacityRejected = 0;
  int _invalidRegistration = 0;
  bool _sealed = false;
  bool _frozen = false;

  bool get isSealed => _sealed;
  bool get isFrozen => _frozen;
  int get pendingCount => _pending.length;

  /// Register an observed gameplay frame before asynchronous receipt.
  /// Strictly increasing keys prevent duplicate registrations from
  /// reintroducing already matched frames. Zero is a legal key.
  /// On overflow, retain existing pending frames and report the omission.
  bool registerFrame(int frameKey) {
    if (_sealed || _frozen) return false;
    final previous = _lastRegisteredKey;
    if (frameKey < 0 ||
        (previous != null && frameKey <= previous)) {
      _invalidRegistration++;
      return false;
    }
    _lastRegisteredKey = frameKey;
    if (_pending.length >= maxPendingFrames) {
      _capacityRejected++;
      return false;
    }
    _pending.add(frameKey);
    _registered++;
    return true;
  }

  /// Match by exact key, at most once per registration. Receipt may
  /// be out of order or delayed past seal. Foreign/duplicate deliveries
  /// are counted together and never enter owned-frame timing aggregates.
  /// Frozen collectors reject all deliveries without altering evidence.
  bool acceptTiming(int frameKey) {
    if (_frozen) return false;
    if (!_pending.remove(frameKey)) {
      _unmatched++;
      return false;
    }
    _matched++;
    if (_sealed) _matchedAfterSeal++;
    return true;
  }

  /// End registration at the logical boundary, but allow late delivery.
  /// This does not certify that the engine submitted every observed frame.
  void seal() {
    _sealed = true;
  }

  /// End receipt at the caller's cutoff, retaining missing-frame counts.
  /// A frozen instance is never reused for another benchmark.
  void freeze() {
    seal();
    _frozen = true;
  }

  /// Immutable, fixed-size evidence. A fully matched registration set is
  /// not proof of physical presentation or completeness of all app frames.
  Map<String, Object?> get reportFields =>
      Map<String, Object?>.unmodifiable({
        'maxPendingFrames': maxPendingFrames,
        'registeredFrames': _registered,
        'matchedFrames': _matched,
        'matchedAfterSeal': _matchedAfterSeal,
        'pendingFrames': pendingCount,
        'unmatchedTimings': _unmatched,
        'capacityRejectedFrames': _capacityRejected,
        'invalidRegistrations': _invalidRegistration,
        'registrationSealed': _sealed,
        'receiptFrozen': _frozen,
        'allRegisteredMatched': _sealed &&
            _registered > 0 &&
            _pending.isEmpty &&
            _capacityRejected == 0 &&
            _invalidRegistration == 0,
      });
}
