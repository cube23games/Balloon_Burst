/// Benchmark-only ownership bookkeeping for asynchronous Flutter timings.
///
/// Both registration and receipt must use the same raw engine frame
/// timestamp domain. No wall-clock conversion, nearest-neighbor matching,
/// extra frame requests, timers or assumptions about raster completion.
/// Callers must establish that their timestamp sources actually agree on
/// the target device. An unmatched timing is not a registered frame.
class QaBenchmarkFrameOwnership {
  static const int maxPendingFrames = 256;

  final Set<int> _pending = <int>{};
  int? _lastRegisteredStamp;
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
  /// Strictly increasing timestamps prevent duplicate registrations from
  /// reintroducing already matched frames. Zero is legal in test clocks.
  /// On overflow, retain existing pending frames and report the omission.
  bool registerFrame(int rawFrameStampUs) {
    if (_sealed || _frozen) return false;
    final previous = _lastRegisteredStamp;
    if (rawFrameStampUs < 0 ||
        (previous != null && rawFrameStampUs <= previous)) {
      _invalidRegistration++;
      return false;
    }
    _lastRegisteredStamp = rawFrameStampUs;
    if (_pending.length >= maxPendingFrames) {
      _capacityRejected++;
      return false;
    }
    _pending.add(rawFrameStampUs);
    _registered++;
    return true;
  }

  /// Match by exact timestamp, at most once per registration. Receipt may
  /// be out of order or delayed past seal. Foreign/duplicate deliveries
  /// are counted together and never enter owned-frame timing aggregates.
  /// Frozen collectors reject all deliveries without altering evidence.
  bool acceptTiming(int rawFrameStampUs) {
    if (_frozen) return false;
    if (!_pending.remove(rawFrameStampUs)) {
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
