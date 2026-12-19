/// Release-equivalent opt-in: no auto-tap or legacy diagnostic flags.
class ReleaseMotionFlags {
  static const bool enabled =
      bool.fromEnvironment('TJ45O_RELEASE_MOTION', defaultValue: false);
  static const bool sceneRepaintEnabled = enabled &&
      bool.fromEnvironment('TJ45O_SCENE_REPAINT', defaultValue: false);
  static const String commit = String.fromEnvironment('TJ45O_BUILD_COMMIT');
  static const String runId = String.fromEnvironment('TJ45O_BUILD_RUN_ID');
  static const String runNumber = String.fromEnvironment('TJ45O_BUILD_RUN_NUMBER');
  static const String runAttempt = String.fromEnvironment('TJ45O_BUILD_RUN_ATTEMPT');
  static const String variant = String.fromEnvironment('TJ45O_BUILD_VARIANT');
}

/// Constant-memory paired callback intervals, not physical presentation.
/// Observe once at existing ticker entry; no per-frame objects, callbacks,
/// platform calls, logs, sorting or gameplay timing adjustments.
class ReleaseMotionStats {
  ReleaseMotionStats({int Function()? nowUs})
      : _nowUs = nowUs ?? _monotonicClock();

  static int Function() _monotonicClock() {
    final clock = Stopwatch()..start();
    return () => clock.elapsedMicroseconds;
  }

  static const int hitchUs = 35715; // ceil(1e6 / 28)
  final int Function() _nowUs;
  int? _previousEngine;
  int? _previousWall;
  int scenePaintOnlyTicks = 0;
  int sceneFullRebuildTicks = 0;
  void recordSceneRoute({required bool paintOnly}) {
    if (paintOnly) {
      scenePaintOnlyTicks++;
    } else {
      sceneFullRebuildTicks++;
    }
  }

  int pairs = 0;
  int invalidPairs = 0;
  int wallOnly = 0;
  int engineOnly = 0;
  int both = 0;
  int neither = 0;
  int wallAtMost16700 = 0;
  int wallOver16700To33333 = 0;
  int wallOver33333To50000 = 0;
  int wallOver50000 = 0;
  int wallElapsedUs = 0;
  int worstWallUs = 0;
  int worstEngineUs = 0;
  int maxIntervalDifferenceUs = 0;

  void observe(int engineUs) {
    final wallUs = _nowUs();
    final previousEngine = _previousEngine;
    final previousWall = _previousWall;
    _previousEngine = engineUs;
    _previousWall = wallUs;
    if (previousEngine == null || previousWall == null) return;
    final engineGap = engineUs - previousEngine;
    final wallGap = wallUs - previousWall;
    if (engineGap <= 0 || wallGap <= 0) {
      invalidPairs++;
      return;
    }
    pairs++;
    wallElapsedUs += wallGap;
    if (wallGap > worstWallUs) worstWallUs = wallGap;
    if (engineGap > worstEngineUs) worstEngineUs = engineGap;
    final difference = (wallGap - engineGap).abs();
    if (difference > maxIntervalDifferenceUs) maxIntervalDifferenceUs = difference;
    if (wallGap <= 16700) {
      wallAtMost16700++;
    } else if (wallGap <= 33333) {
      wallOver16700To33333++;
    } else if (wallGap <= 50000) {
      wallOver33333To50000++;
    } else {
      wallOver50000++;
    }
    if (wallGap >= hitchUs) {
      if (engineGap >= hitchUs) {
        both++;
      } else {
        wallOnly++;
      }
    } else if (engineGap >= hitchUs) {
      engineOnly++;
    } else {
      neither++;
    }
  }

  void breakInterval() {
    _previousEngine = null;
    _previousWall = null;
  }

  void reset() {
    breakInterval();
    scenePaintOnlyTicks = sceneFullRebuildTicks = 0;
    pairs = invalidPairs = wallOnly = engineOnly = both = neither = 0;
    wallAtMost16700 = wallOver16700To33333 = wallOver33333To50000 = wallOver50000 = 0;
    wallElapsedUs = worstWallUs = worstEngineUs = maxIntervalDifferenceUs = 0;
  }

  String get reportFields => [
    'releaseMotionDiagnostic: enabled',
    'releaseMotionScope: paired-active-ticker-intervals-not-presentation',
    'releaseMotionTimingScope: ordinary-Flutter-timing-receipt-window-not-frame-ownership',
    'releaseMotionBuildCommit: ${ReleaseMotionFlags.commit}',
    'releaseMotionCiRunId: ${ReleaseMotionFlags.runId}',
    'releaseMotionCiRunNumber: ${ReleaseMotionFlags.runNumber}',
    'releaseMotionCiRunAttempt: ${ReleaseMotionFlags.runAttempt}',
    'releaseMotionBuildVariant: ${ReleaseMotionFlags.variant}',
    'releaseMotionSceneRepaintEnabled: ${ReleaseMotionFlags.sceneRepaintEnabled}',
    'releaseMotionScenePaintOnlyTicks: $scenePaintOnlyTicks',
    'releaseMotionSceneFullRebuildTicks: $sceneFullRebuildTicks',
    'releaseMotionPairs: $pairs',
    'releaseMotionInvalidPairs: $invalidPairs',
    'releaseMotionHitchThresholdUs: $hitchUs',
    'releaseMotionWallHitches: ${wallOnly + both}',
    'releaseMotionEngineHitches: ${engineOnly + both}',
    'releaseMotionWallOnly: $wallOnly',
    'releaseMotionEngineOnly: $engineOnly',
    'releaseMotionBoth: $both',
    'releaseMotionNeither: $neither',
    'releaseMotionWallAtMost16_7Ms: $wallAtMost16700',
    'releaseMotionWallOver16_7To33_3Ms: $wallOver16700To33333',
    'releaseMotionWallOver33_3To50Ms: $wallOver33333To50000',
    'releaseMotionWallOver50Ms: $wallOver50000',
    'releaseMotionPairedWallElapsedUs: $wallElapsedUs',
    'releaseMotionWorstWallUs: $worstWallUs',
    'releaseMotionWorstEngineUs: $worstEngineUs',
    'releaseMotionMaxIntervalDifferenceUs: $maxIntervalDifferenceUs',
  ].join('\n');
}
