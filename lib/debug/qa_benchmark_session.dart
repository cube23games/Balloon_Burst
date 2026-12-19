import 'dart:ui' show FramePhase, FrameTiming;

import '../game/balloon_spawner.dart';
import '../game/game_state.dart';
import '../game/qa_gradient_balloon_glow.dart';
import '../game/qa_tight_aura_glow.dart';
import '../tj_engine/engine/tj_engine.dart';
import '../screens/game/render/score_burst_artwork_cache.dart';
import 'auto_tap/auto_tap_controller.dart';
import 'debug_controller.dart';
import 'debug_log.dart';
import 'flutter_frame_timing_stats.dart';
import 'frame_phase_slow_stats.dart';
import 'qa_benchmark_clock.dart';
import 'qa_benchmark_engine_factory.dart';
import 'qa_benchmark_flags.dart';
import 'qa_benchmark_frame_ownership.dart';

/// Owns fresh benchmark objects, never borrowed from the player session.
///
/// GameScreen accepts an explicit session binding. The dedicated QA route
/// creates and disposes each session without borrowing the player's engine.
class QaBenchmarkSession {
  /// Fixed workload seed for comparable benchmark runs on the same SDK.
  static const int spawnSeed = 45001;

  /// Separate random stream for controlled input, never the spawn stream.
  static const int autoTapSeed = 45002;

  /// Null preserves the existing no-input benchmark. A mode is selected
  /// explicitly at creation and cannot be changed by legacy QA controls.
  final AutoTapMode? autoTapMode;
  final QaBenchmarkBalloonArtwork balloonArtwork;
  final QaBenchmarkSceneIsolation sceneIsolation;
  final QaBenchmarkScoreRenderer scoreRenderer;
  final ScoreBurstArtworkCache? scoreArtworkCache;

  final TJEngine engine;
  final GameState gameState;
  final BalloonSpawner spawner;
  final DebugController debug;

  /// Logical simulation time belongs exclusively to this benchmark session.
  final QaBenchmarkClock clock;

  /// Asynchronous timing ownership belongs to the same isolated session.
  /// No caller may inject a shared tracker or reuse a disposed tracker.
  /// The selected identity domain is fixed when the session is created.
  /// The gameplay binding registers frames; the route seals and freezes
  /// receipt before exporting ownership evidence.
  final QaBenchmarkFrameOwnership frameOwnership;

  // Independent fixed-memory collectors. Legacy diagnostics retain their
  // original receipt cutoff and do not share these accumulators.
  final FlutterFrameTimingStats _ownedTimings = FlutterFrameTimingStats();
  final FramePhaseSlowStats _ownedPhases = FramePhaseSlowStats();

  /// Admit timing data only after exact ownership matching. Timestamp
  /// identity remains a legacy comparison path, not owned-engine evidence.
  bool acceptFrameTiming(FrameTiming timing) {
    if (_disposed) return false;
    final matched = frameOwnership.acceptObservedTiming(
      vsyncStartUs: timing.timestampInMicroseconds(FramePhase.vsyncStart),
      engineFrameNumber: timing.frameNumber,
    );
    if (!matched ||
        frameOwnership.identity !=
            QaBenchmarkFrameIdentity.engineFrameNumber) {
      return matched;
    }

    // Ownership and timing validity are separate. A malformed matched
    // receipt consumes its registration but cannot enter duration stats.
    final before = _ownedPhases.samples;
    _ownedPhases.record(timing);
    if (_ownedPhases.samples > before) {
      _ownedTimings.record(
        buildDuration: timing.buildDuration,
        rasterDuration: timing.rasterDuration,
        vsyncOverhead: timing.vsyncOverhead,
        totalSpan: timing.totalSpan,
      );
    }
    return true;
  }

  /// Immutable snapshot; the ownership gate also freezes timing receipt.
  /// Read after freeze for final evidence, never as presentation proof.
  Map<String, Object?> get ownedFrameTimingReport =>
      Map<String, Object?>.unmodifiable({
        'scope': 'matchedEngineFrames',
        'receiptFrozen': frameOwnership.isFrozen,
        'matchedTimingReceipts':
            _ownedPhases.samples + _ownedPhases.invalidPhaseOrder,
        'sampleCount': _ownedTimings.samples,
        'invalidPhaseOrderCount': _ownedPhases.invalidPhaseOrder,
        'flutterFrameTiming': _ownedTimings.reportFields,
        'framePhaseSlow': _ownedPhases.reportFields,
      });

  bool _disposed = false;
  bool get isDisposed => _disposed;

  QaBenchmarkSession._({
    required this.autoTapMode,
    required this.balloonArtwork,
    required this.sceneIsolation,
    required this.scoreRenderer,
    required this.clock,
    required QaBenchmarkFrameIdentity frameIdentity,
  })  : scoreArtworkCache = scoreRenderer == QaBenchmarkScoreRenderer.cached
            ? ScoreBurstArtworkCache() : null,
        frameOwnership = QaBenchmarkFrameOwnership(identity: frameIdentity),
        engine = QaBenchmarkEngineFactory.create(),
        gameState = GameState(debugLog: DebugLog.isolated()),
        spawner = BalloonSpawner(benchmarkSeed: spawnSeed),
        debug = DebugController();

  /// Rejects creation unless the dedicated build flag is enabled.
  /// The factory has no player-state or Skyward progression inputs.
  static Future<QaBenchmarkSession> create({
    AutoTapMode? autoTapMode,
    QaBenchmarkBalloonArtwork balloonArtwork =
        QaBenchmarkBalloonArtwork.control,
    QaBenchmarkSceneIsolation sceneIsolation =
        QaBenchmarkSceneIsolation.control,
    QaBenchmarkScoreRenderer scoreRenderer = QaBenchmarkScoreRenderer.original,
    int? targetSteps,
    // Preserve the existing test/control path until the QA route explicitly
    // opts in to engine frame numbers. Never fall back between identities.
    QaBenchmarkFrameIdentity frameIdentity =
        QaBenchmarkFrameIdentity.schedulerTimestamp,
  }) async {
    if (!QaBenchmarkFlags.enabled) {
      throw StateError('QA benchmark is disabled in this build');
    }
    // Validate the endpoint before allocating the isolated engine and
    // notifier. No caller may supply or share a mutable clock instance.
    final clock = QaBenchmarkClock(targetSteps: targetSteps);
    final session = QaBenchmarkSession._(
      autoTapMode: autoTapMode,
      balloonArtwork: balloonArtwork,
      sceneIsolation: sceneIsolation,
      scoreRenderer: scoreRenderer,
      clock: clock,
      frameIdentity: frameIdentity,
    );
    try {
      await session.engine.loadAll();
      return session;
    } catch (_) {
      session.dispose();
      rethrow;
    }
  }

  /// Describe embedded build identifiers, not cryptographic attestation.
  /// Local/test builds may omit all identifiers. Partial or malformed input
  /// must never be reported as complete provenance.
  static Map<String, Object?> _buildProvenance() {
    const commit = String.fromEnvironment('TJ45O_BUILD_COMMIT');
    const runId = String.fromEnvironment('TJ45O_BUILD_RUN_ID');
    const runNumber = String.fromEnvironment('TJ45O_BUILD_RUN_NUMBER');
    const runAttempt = String.fromEnvironment('TJ45O_BUILD_RUN_ATTEMPT');
    const variant = String.fromEnvironment('TJ45O_BUILD_VARIANT');

    final values = [commit, runId, runNumber, runAttempt, variant];
    final absent = values.every((value) => value.isEmpty);
    final commitValid = commit.length == 40 &&
        RegExp(r'^[0-9a-f]{40}$').hasMatch(commit);
    bool positiveIdentifier(String value) =>
        value.isNotEmpty &&
        !RegExp(r'[^0-9]').hasMatch(value) &&
        !value.startsWith('0');

    final complete = commitValid &&
        positiveIdentifier(runId) &&
        positiveIdentifier(runNumber) &&
        positiveIdentifier(runAttempt) &&
        variant == 'qa-benchmark';
    return Map<String, Object?>.unmodifiable({
      'status': complete ? 'embedded' : absent ? 'unavailable' : 'incomplete',
      'commitSha': commit.isEmpty ? null : commit,
      'ciRunId': runId.isEmpty ? null : runId,
      'ciRunNumber': runNumber.isEmpty ? null : runNumber,
      'ciRunAttempt': runAttempt.isEmpty ? null : runAttempt,
      'buildVariant': variant.isEmpty ? null : variant,
    });
  }

  /// Serialize the bounded clock history without exposing live mutable data.
  static Map<String, Object?> _catchUpEventFields(
      QaBenchmarkCatchUpEvent event) => Map<String, Object?>.unmodifiable({
        'hitIndex': event.hitIndex,
        'completedStepsBefore': event.completedStepsBefore,
        'activeDeltaMicros': event.activeDeltaMicros,
        'pendingUnitsBeforeDelta': event.pendingUnitsBeforeDelta,
        'pendingUnitsAfterDelta': event.pendingUnitsAfterDelta,
        'dueSteps': event.dueSteps,
      });

  Map<String, Object?> _catchUpEvidence() {
    final events = clock.catchUpEvents;
    final peak = clock.peakCatchUpEvent;
    return Map<String, Object?>.unmodifiable({
      'unitsPerStep': Duration.microsecondsPerSecond,
      'retentionLimit': QaBenchmarkClock.maxRetainedCatchUpEvents,
      'totalHits': clock.catchUpLimitHits,
      'omittedEvents': clock.omittedCatchUpEvents,
      'events': List<Map<String, Object?>>.unmodifiable(
          events.map(_catchUpEventFields)),
      'peakEvent': peak == null ? null : _catchUpEventFields(peak),
    });
  }

  /// A versioned, immutable evidence snapshot. Capture on the UI isolate,
  /// preferably after the clock stops and before leaving the QA route.
  /// Optional diagnostics are null when their collectors are unavailable.
  /// Clock validity is not a device-performance or full-workload verdict.
  /// Never derive workload mode from mutable legacy auto-tap settings.
  Map<String, Object?> captureEvidence() {
    final run = engine.runLifecycle.getSnapshot();
    return Map<String, Object?>.unmodifiable({
      'schemaVersion': 1,
      'workload': Map<String, Object?>.unmodifiable({
        'mode': autoTapMode?.name ?? 'passive',
        'spawnSeed': spawnSeed,
        'autoTapSeed': autoTapMode == null ? null : autoTapSeed,
        'glowRenderer': QaTightAuraGlow.enabled
            ? QaTightAuraGlow.variant
            : QaGradientBalloonGlow.variant,
        'balloonArtwork': balloonArtwork.name,
        'sceneIsolation': sceneIsolation.name,
        'scoreRenderer': scoreRenderer.name,
        'audioPolicy': 'silent',
        'surgeHapticsAllowed': false,
      }),
      'clock': Map<String, Object?>.unmodifiable({
        'stepsPerSecond': QaBenchmarkClock.stepsPerSecond,
        'maxStepsPerFrame': QaBenchmarkClock.maxStepsPerFrame,
        'completedSteps': clock.completedSteps,
        'logicalElapsedMilliseconds': clock.elapsedMilliseconds,
        'pendingSteps': clock.pendingSteps,
        'catchUpLimitHits': clock.catchUpLimitHits,
        'workloadValid': clock.workloadValid,
        'stopped': clock.isStopped,
        // Additive schema-1 fields for bounded workloads only. Preserve the
        // existing open-ended report shape and distinguish clock validity
        // from completion of the requested simulation workload.
        if (clock.targetSteps != null) ...{
          'targetSteps': clock.targetSteps,
          'targetReached': clock.targetReached,
        },
      }),
      'gameplay': Map<String, Object?>.unmodifiable({
        'runState': run.state.name,
        'endReason': run.endReason?.name,
        'score': run.score,
        'pops': run.pops,
        'misses': run.misses,
        'escapes': run.escapes,
        'streak': run.streak,
        'bestStreak': run.bestStreak,
        'accuracy01': run.accuracy01,
        'spawnerTotalPops': spawner.totalPops,
        'world': spawner.currentWorld,
        'maxWorldLevelReached': run.maxWorldLevelReached,
        'gameplayUpdates': gameState.framesSinceStart,
        'mercyEscapesPrevented': gameState.mercyEscapesPrevented,
        'shieldAbsorptions': gameState.shieldAbsorptions,
      }),
      'diagnostics': Map<String, Object?>.unmodifiable({
        'performanceHitches': gameState.perfHitchCount,
        // Always present in new reports, including zero-hit workloads.
        // Older schema-1 reports may lack this additive diagnostic.
        'catchUpOverload': _catchUpEvidence(),
        'buildProvenance': _buildProvenance(),
        'requestedRenderBackend': QaBenchmarkFlags.requestedRenderBackend,
        'requestedRenderSurface': QaBenchmarkFlags.requestedRenderSurface,
        'scoreArtworkCache': scoreArtworkCache?.report,
        'paintCost': gameState.qaPaintCostStats?.reportFields,
        'frameGaps': gameState.qaFrameGapStats?.reportFields,
        'flutterFrameTiming': gameState.qaFlutterFrameTimingStats?.reportFields,
        'gameUpdateTiming': gameState.qaGameUpdateTimingStats?.reportFields,
        'framePhaseSlow': gameState.qaFramePhaseSlowStats?.reportFields,
        'uiBuild': gameState.qaUiBuildStats?.reportFields,
        'frameScheduler': gameState.qaFrameSchedulerStats?.reportFields,
      }),
    });
  }

  /// Stop the owned clock and release the notifier after gameplay unmounts.
  /// Preserve timing evidence; do not reset or reuse a disposed session.
  /// Widget-owned tickers and global services are not managed here.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    clock.stop();
    // A disposed session must reject stale timing deliveries permanently.
    frameOwnership.freeze();
    scoreArtworkCache?.dispose();
    debug.dispose();
  }
}
