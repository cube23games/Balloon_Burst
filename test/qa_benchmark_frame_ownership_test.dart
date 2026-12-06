import 'package:balloon_burst/debug/qa_benchmark_frame_ownership.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late QaBenchmarkFrameOwnership tracker;
  setUp(() => tracker = QaBenchmarkFrameOwnership());

  test('empty frame ownership is not evidence of complete measurement', () {
    expect(tracker.reportFields, {
      'maxPendingFrames': 256,
      'registeredFrames': 0,
      'matchedFrames': 0,
      'matchedAfterSeal': 0,
      'pendingFrames': 0,
      'unmatchedTimings': 0,
      'capacityRejectedFrames': 0,
      'invalidRegistrations': 0,
      'registrationSealed': false,
      'receiptFrozen': false,
      'allRegisteredMatched': false,
    });
    tracker.freeze();
    expect(tracker.isSealed, isTrue);
    expect(tracker.isFrozen, isTrue);
    expect(tracker.reportFields['allRegisteredMatched'], isFalse);
  });

  test('frame ownership matches exact timestamps in arbitrary receipt order', () {
    for (final stamp in [100000, 116667, 133334]) {
      expect(tracker.registerFrame(stamp), isTrue);
    }
    expect(tracker.acceptTiming(116666), isFalse);
    expect(tracker.acceptTiming(116668), isFalse);
    expect(tracker.acceptTiming(133334), isTrue);
    expect(tracker.acceptTiming(100000), isTrue);
    expect(tracker.acceptTiming(133334), isFalse);
    expect(tracker.acceptTiming(116667), isTrue);
    expect(tracker.pendingCount, 0);
    expect(tracker.reportFields['allRegisteredMatched'], isFalse);
    tracker.seal();
    expect(tracker.reportFields, {
      'maxPendingFrames': 256,
      'registeredFrames': 3,
      'matchedFrames': 3,
      'matchedAfterSeal': 0,
      'pendingFrames': 0,
      'unmatchedTimings': 3,
      'capacityRejectedFrames': 0,
      'invalidRegistrations': 0,
      'registrationSealed': true,
      'receiptFrozen': false,
      'allRegisteredMatched': true,
    });
  });

  test('frame ownership accepts late owned timings after registration seal', () {
    for (final stamp in [10, 20, 30]) {
      expect(tracker.registerFrame(stamp), isTrue);
    }
    expect(tracker.acceptTiming(10), isTrue);
    tracker.seal();
    tracker.seal();
    expect(tracker.registerFrame(40), isFalse);
    expect(tracker.acceptTiming(40), isFalse);
    expect(tracker.acceptTiming(30), isTrue);
    expect(tracker.reportFields['allRegisteredMatched'], isFalse);
    expect(tracker.acceptTiming(20), isTrue);
    expect(tracker.acceptTiming(20), isFalse);
    expect(tracker.reportFields['matchedFrames'], 3);
    expect(tracker.reportFields['matchedAfterSeal'], 2);
    expect(tracker.reportFields['unmatchedTimings'], 2);
    expect(tracker.reportFields['invalidRegistrations'], 0);
    expect(tracker.reportFields['allRegisteredMatched'], isTrue);
    tracker.freeze();
    expect(tracker.reportFields['receiptFrozen'], isTrue);
    expect(tracker.reportFields['allRegisteredMatched'], isTrue);
  });

  test('frame ownership freeze preserves missing timings and rejects mutation', () {
    tracker.registerFrame(10);
    tracker.registerFrame(20);
    tracker.acceptTiming(10);
    final before = tracker.reportFields;
    tracker.freeze();
    final frozen = tracker.reportFields;
    expect(frozen['pendingFrames'], 1);
    expect(frozen['matchedFrames'], 1);
    expect(frozen['allRegisteredMatched'], isFalse);
    expect(tracker.acceptTiming(20), isFalse);
    expect(tracker.acceptTiming(999), isFalse);
    expect(tracker.registerFrame(30), isFalse);
    tracker.seal();
    tracker.freeze();
    expect(tracker.reportFields, equals(frozen));
    expect(before['registrationSealed'], isFalse);
    expect(before['receiptFrozen'], isFalse);
    expect(() => frozen['matchedFrames'] = 2, throwsUnsupportedError);
  });

  test('frame ownership rejects negative duplicate and regressed registration', () {
    expect(tracker.registerFrame(-1), isFalse);
    expect(tracker.registerFrame(0), isTrue);
    expect(tracker.acceptTiming(0), isTrue);
    expect(tracker.registerFrame(0), isFalse);
    expect(tracker.registerFrame(20), isTrue);
    expect(tracker.registerFrame(10), isFalse);
    expect(tracker.registerFrame(20), isFalse);
    expect(tracker.acceptTiming(20), isTrue);
    expect(tracker.acceptTiming(10), isFalse);
    expect(tracker.registerFrame(21), isTrue);
    expect(tracker.acceptTiming(21), isTrue);
    tracker.freeze();
    expect(tracker.reportFields['registeredFrames'], 3);
    expect(tracker.reportFields['matchedFrames'], 3);
    expect(tracker.reportFields['invalidRegistrations'], 4);
    expect(tracker.reportFields['unmatchedTimings'], 1);
    expect(tracker.pendingCount, 0);
    expect(tracker.reportFields['allRegisteredMatched'], isFalse);
  });

  test('frame ownership bounds pending memory and preserves overflow evidence', () {
    const capacity = QaBenchmarkFrameOwnership.maxPendingFrames;
    expect(capacity, 256);
    for (var stamp = 0; stamp < capacity; stamp++) {
      expect(tracker.registerFrame(stamp), isTrue);
    }
    expect(tracker.registerFrame(capacity), isFalse);
    expect(tracker.registerFrame(capacity + 1), isFalse);
    expect(tracker.pendingCount, capacity);
    expect(tracker.acceptTiming(capacity), isFalse);
    expect(tracker.acceptTiming(0), isTrue);
    // A previously rejected stamp must not be reintroduced.
    expect(tracker.registerFrame(capacity + 1), isFalse);
    expect(tracker.registerFrame(capacity + 2), isTrue);
    expect(tracker.pendingCount, capacity);
    tracker.seal();
    for (var stamp = 1; stamp < capacity; stamp++) {
      expect(tracker.acceptTiming(stamp), isTrue);
    }
    expect(tracker.acceptTiming(capacity + 2), isTrue);
    expect(tracker.acceptTiming(capacity + 1), isFalse);
    tracker.freeze();
    expect(tracker.reportFields['registeredFrames'], capacity + 1);
    expect(tracker.reportFields['matchedFrames'], capacity + 1);
    expect(tracker.reportFields['matchedAfterSeal'], capacity);
    expect(tracker.reportFields['capacityRejectedFrames'], 2);
    expect(tracker.reportFields['invalidRegistrations'], 1);
    expect(tracker.reportFields['unmatchedTimings'], 2);
    expect(tracker.pendingCount, 0);
    expect(tracker.reportFields['allRegisteredMatched'], isFalse);
  });

  test('frame ownership reuses pending capacity across a long workload', () {
    for (var i = 0; i < 10000; i++) {
      final stamp = i * 16667;
      expect(tracker.registerFrame(stamp), isTrue);
      expect(tracker.pendingCount, 1);
      expect(tracker.acceptTiming(stamp), isTrue);
      expect(tracker.pendingCount, 0);
    }
    tracker.freeze();
    expect(tracker.reportFields['registeredFrames'], 10000);
    expect(tracker.reportFields['matchedFrames'], 10000);
    expect(tracker.reportFields['capacityRejectedFrames'], 0);
    expect(tracker.reportFields['invalidRegistrations'], 0);
    expect(tracker.reportFields['allRegisteredMatched'], isTrue);
  });

  test('independent frame ownership trackers never share receipt or seal state', () {
    final other = QaBenchmarkFrameOwnership();
    tracker.registerFrame(10);
    other.registerFrame(20);
    expect(other.acceptTiming(10), isFalse);
    expect(tracker.acceptTiming(20), isFalse);
    tracker.freeze();
    expect(other.isFrozen, isFalse);
    expect(other.isSealed, isFalse);
    expect(other.acceptTiming(20), isTrue);
    expect(other.registerFrame(30), isTrue);
    expect(other.acceptTiming(30), isTrue);
    other.freeze();
    expect(other.reportFields['allRegisteredMatched'], isTrue);
    expect(tracker.reportFields['allRegisteredMatched'], isFalse);
    expect(tracker.pendingCount, 1);
    expect(other.pendingCount, 0);
  });
}
