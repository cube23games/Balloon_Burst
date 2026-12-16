import 'dart:async';
import 'dart:math';
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:balloon_burst/audio/audio_player.dart';
import 'package:balloon_burst/debug/auto_tap/auto_tap_controller.dart';
import 'package:balloon_burst/debug/debug_log.dart';
import 'package:balloon_burst/debug/qa_benchmark_flags.dart';
import 'package:balloon_burst/debug/qa_benchmark_clock.dart';
import 'package:balloon_burst/debug/qa_benchmark_session.dart';
import 'package:balloon_burst/debug/frame_gap_stats.dart';
import 'package:balloon_burst/debug/release_motion_stats.dart';
import 'package:balloon_burst/debug/flutter_frame_timing_stats.dart';
import 'package:balloon_burst/debug/game_update_timing_stats.dart';
import 'package:balloon_burst/debug/frame_phase_slow_stats.dart';
import 'package:balloon_burst/debug/qa_ui_build_stats.dart';
import 'package:balloon_burst/debug/qa_paint_cost_stats.dart';
import 'package:balloon_burst/debug/qa_frame_scheduler_stats.dart';
import 'package:balloon_burst/debug/qa_frame_request_binding.dart';
import 'package:balloon_burst/debug/qa_frame_request_stats.dart';
import 'package:balloon_burst/debug/qa_android_window_frames.dart';
import 'package:balloon_burst/engine/momentum/momentum_controller.dart';
import 'package:balloon_burst/engine/speed/speed_curve.dart';
import 'package:balloon_burst/engine/tier/tier_controller.dart';
import 'package:balloon_burst/game/balloon_spawner.dart';
import 'package:balloon_burst/game/balloon_type.dart';
import 'package:balloon_burst/game/game_controller.dart';
import 'package:balloon_burst/game/game_state.dart';
import 'package:balloon_burst/game/end/run_end_overlay.dart';
import 'package:balloon_burst/game/end/run_end_state.dart';
import 'package:balloon_burst/gameplay/balloon.dart';
import 'package:balloon_burst/screens/game/effects/miss_popup.dart';
import 'package:balloon_burst/screens/game/effects/pop_particle.dart';
import 'package:balloon_burst/screens/game/effects/pop_shockwave.dart';
import 'package:balloon_burst/screens/game/effects/world_surge_pulse.dart';
import 'package:balloon_burst/screens/game/input/tap_handler.dart';
import 'package:balloon_burst/screens/game/intro/carnival_intro_overlay.dart';
import 'package:balloon_burst/screens/game/render/game_canvas.dart';
import 'package:balloon_burst/screens/game/render/scene_repaint_gate.dart';
import 'package:balloon_burst/screens/leaderboard_screen.dart';
import 'package:balloon_burst/tj_engine/engine/run/models/run_event.dart';
import 'package:balloon_burst/tj_engine/engine/run/models/run_state.dart';
import 'package:balloon_burst/tj_engine/engine/tj_engine.dart';
import 'package:balloon_burst/skyward/world_one.dart';
import 'package:balloon_burst/skyward/skyward_play_ui.dart';
import 'package:balloon_burst/skyward/lead_balloon_controller.dart';
import 'package:balloon_burst/skyward/microburst_controller.dart';
import 'package:balloon_burst/skyward/ribbon_chain_controller.dart';

class GameScreen extends StatefulWidget {
  final GameState gameState;
  final BalloonSpawner spawner;
  final TJEngine engine;
  final QaBenchmarkSession? benchmarkSession;
  final VoidCallback? onBenchmarkCompleted;
  final VoidCallback onRequestDebug;
  final VoidCallback onMainMenu;
  final SkywardLevelRun? skywardRun;
  final ValueChanged<SkywardLevelRun>? onSkywardCompleted;
  final VoidCallback? onSkywardExit;
  final VoidCallback? onSkywardNext;

  const GameScreen({
    super.key,
    required this.gameState,
    required this.spawner,
    required this.engine,
    this.benchmarkSession,
    this.onBenchmarkCompleted,
    required this.onRequestDebug,
    required this.onMainMenu,
    this.skywardRun,
    this.onSkywardCompleted,
    this.onSkywardExit,
    this.onSkywardNext,
  });

  @override
  State<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends State<GameScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late final Ticker _ticker;
  late final GameController _controller;
  late final WorldSurgePulse _surge;
  SkywardLevelRun? _skywardRun;
  late final LeadBalloonController _leadController;
  late final MicroburstController _windController;
  late final RibbonChainController _ribbonController;

  bool get _levelUsesWind =>
      _skywardRun?.level.hazards.contains(SkywardHazard.microburst) ?? false;

  bool get _levelUsesRibbon =>
      _skywardRun?.level.hazards.contains(SkywardHazard.ribbonChain) ?? false;

  bool get _levelUsesLead =>
      _skywardRun?.level.hazards.contains(SkywardHazard.leadBalloon) ?? false;

  /// The Level 7 combination, gated entirely to active Skyward gameplay.
  /// Endless Arcade never enables any of these controllers.
  bool get _levelUsesAllHazards =>
      _levelUsesLead && _levelUsesWind && _levelUsesRibbon;

  bool get _isSkyward => _skywardRun != null;

  Timer? _shieldFlashTimer;
  Timer? _reviveProtectionTimer;

  late final AnimationController _walletPulse;
  late final Animation<double> _walletScale;
  int _lastWalletBalance = 0;

  final List<Balloon> _balloons = [];
  final List<PopParticle> _particles = [];
  final List<PopShockwave> _shockwaves = [];
  final List<MissPopup> _missPopups = [];

  double _popShake = 0.0;

  Duration _lastTime = Duration.zero;
  Duration? _benchmarkLastTick;
  int? _benchmarkActiveStep;
  static final DateTime _benchmarkTapEpoch = DateTime.utc(2000);

  // During a callback use its logical end-of-step time. Outside a callback
  // use only successfully completed steps; lifecycle gaps never add time.
  int _benchmarkLogicalNowMicros() {
    final clock = widget.benchmarkSession!.clock;
    final step = _benchmarkActiveStep ?? clock.completedSteps;
    return step * Duration.microsecondsPerSecond ~/
        QaBenchmarkClock.stepsPerSecond;
  }

  DateTime _benchmarkTapNow() => _benchmarkTapEpoch.add(Duration(
        microseconds: _benchmarkLogicalNowMicros(),
      ));
  bool _benchmarkTickerEnabled = true;
  bool _benchmarkCompletionScheduled = false;
  Size _lastSize = Size.zero;

  bool _showHud = false;
  bool _showIntro = true;
  bool _canCountMisses = false;

  bool _reviveProtectionActive = false;
  bool _reviveFlashActive = false;
  bool _dangerMode = false;
  double _dangerPulseT = 0.0;

  bool _previousShieldState = false;
  bool _showShieldFlash = false;

  double _fps = 0.0;
  int _lagForgivenessTicks = 0;
  double _perfTraceClock = 0.0;
  int _perfHitchCount = 0;
  static const bool _debugReportEnabled =
      kDebugMode || kEnableQaAutoTap || ReleaseMotionFlags.enabled;
  final ReleaseMotionStats? _releaseMotion =
      ReleaseMotionFlags.enabled ? ReleaseMotionStats() : null;
  bool? _motionTickerEnabled;
  final SceneRepaintGate? _sceneRepaint = ReleaseMotionFlags.sceneRepaintEnabled
      ? SceneRepaintGate() : null;
  final FrameGapStats? _qaFrameGaps =
      _debugReportEnabled ? FrameGapStats() : null;
  final FlutterFrameTimingStats? _qaFlutterTimings =
      _debugReportEnabled ? FlutterFrameTimingStats() : null;
  final GameUpdateTimingStats? _qaGameUpdateTimings =
      FramePacingDiagnosticFlags.enabled ? GameUpdateTimingStats() : null;
  final Stopwatch? _qaUpdateClock =
      FramePacingDiagnosticFlags.enabled ? (Stopwatch()..start()) : null;
  // Special QA only. No phase sampling in public, normal QA or TJ-45D control.
  static const bool _enablePhaseStudy = FramePacingDiagnosticFlags.enabled &&
      bool.fromEnvironment('TJ45E_FRAME_PHASES', defaultValue: false);
  final FramePhaseSlowStats? _qaPhaseStats =
      _enablePhaseStudy ? FramePhaseSlowStats() : null;
  final QaFrameSchedulerStats? _qaSchedulerStats =
      QaFrameSchedulerFlags.enabled ? QaFrameSchedulerStats() : null;

  bool _leaderboardSubmitted = false;
  DateTime? _rewardCreditedEndTime;
  int? _leaderboardPlacement;
  int _lastReportedWorld = 1;

  bool _isLifecyclePaused = false;
  bool _showLifecyclePauseOverlay = false;
  DateTime? _resumeGraceUntil;

  late final AutoTapController _autoTapController;

  // Independent visual random stream per mounted benchmark. Never share
  // spawn or input randomness, and preserve ordinary per-burst randomness.
  static const int _benchmarkParticleSeed = 45003;
  static const int _benchmarkLightningSeed = 45004;
  late final Random? _benchmarkParticleRandom;

  List<PopParticle> _burstParticles(double x, double y) =>
      PopParticle.burst(x, y, random: _benchmarkParticleRandom);
  static const int _benchmarkInputWarmupSteps =
      2 * QaBenchmarkClock.stepsPerSecond;

  static const double baseRiseSpeed = 120.0;
  static const double balloonRadius = 16.0;
  static const double hitForgiveness = 18.0;
  static const double _lagHitForgiveness = 32.0;
  static const double _maxGameplayDt = 1.0 / 30.0;
  static const double _lagFrameDt = 1.0 / 24.0;
  static const int _lagForgivenessTickWindow = 8;
  static const bool _perfHitchLoggingEnabled = true;
  static const bool _perfSnapshotLoggingEnabled = false;
  static const bool _tapTraceLoggingEnabled = false;
  static const bool _skipPopAudioDuringLagForgiveness = false;
  static const double _perfTraceInterval = 0.50;
  static const double _perfHitchDt = FrameGapStats.hitchThresholdSeconds;
  static const Duration _mercyWindow = Duration(milliseconds: 120);
  static const Duration _resumeGraceDuration = Duration(milliseconds: 2500);

  static const int _reviveCost = 50;
  static const int _tapJunkieVictoryPops = 500;

  static const int _maxParticles = 96;
  static const int _maxShockwaves = 14;
  static const int _maxMissPopups = 6;

  static const MethodChannel _nativeLifecycleChannel =
      MethodChannel('com.cube23.balloonburst/lifecycle');

  bool get _isRunEnded => widget.engine.runLifecycle.state == RunState.ended;

  bool get _isGameplayFrozenByLifecycle =>
      _isLifecyclePaused || _resumeGraceUntil != null;

  double get _effectiveHitForgiveness =>
      _lagForgivenessTicks > 0 ? _lagHitForgiveness : hitForgiveness;

  /// Flutter engine frame timings arrive asynchronously in small batches.
  /// These counters are independent of game ticker callback-gap counters.
  void _onFlutterTimings(List<FrameTiming> timings) {
    final stats = _qaFlutterTimings;
    final benchmark = widget.benchmarkSession;
    // Ownership-gated aggregation is independent of legacy statistics.
    // Receipt can be delayed across pause or logical completion.
    if (stats != null && benchmark != null && mounted &&
        !benchmark.isDisposed) {
      final ownership = benchmark.frameOwnership;
      if (benchmark.clock.isStopped) ownership.seal();
      for (final timing in timings) {
        benchmark.acceptFrameTiming(timing);
      }
    }
    // Do not accept timing batches delivered after bounded completion.
    // Late delivery can include pre-end frames; this is a receipt cutoff,
    // not a claim that all submitted raster frames have completed.
    if (stats == null || _benchmarkCompletionScheduled ||
        benchmark?.clock.isStopped == true ||
        _isRunEnded || _isLifecyclePaused ||
        _resumeGraceUntil != null ||
        (_releaseMotion != null && (_showIntro ||
            _motionTickerEnabled == false || widget.gameState.screenMode != ScreenMode.game))) return;

    for (final timing in timings) {
      stats.record(
        buildDuration: timing.buildDuration,
        rasterDuration: timing.rasterDuration,
        vsyncOverhead: (FramePacingDiagnosticFlags.enabled || ReleaseMotionFlags.enabled)
            ? timing.vsyncOverhead
            : null,
        totalSpan: (FramePacingDiagnosticFlags.enabled || ReleaseMotionFlags.enabled)
            ? timing.totalSpan
            : null,
      );
      _qaPhaseStats?.record(timing);
    }
  }

  void _logPerfTrace({
    required String label,
    required double rawDt,
    required double dt,
  }) {
    final isHitchLabel = label == 'HITCH';

    if (isHitchLabel) {
      if (!_perfHitchLoggingEnabled) return;
    } else if (!_perfSnapshotLoggingEnabled) {
      return;
    }

    int activeCount = 0;
    double minY = 0.0;
    double maxY = 0.0;

    for (final b in _balloons) {
      if (b.isPopped) continue;

      if (activeCount == 0) {
        minY = b.y;
        maxY = b.y;
      } else {
        minY = min(minY, b.y);
        maxY = max(maxY, b.y);
      }

      activeCount++;
    }

    widget.gameState.log(
      'PERF $label '
      'rawMs=${(rawDt * 1000).toStringAsFixed(1)} '
      'gameMs=${(dt * 1000).toStringAsFixed(1)} '
      'fps=${_fps.toStringAsFixed(1)} '
      'hitches=$_perfHitchCount '
      'world=${widget.spawner.currentWorld} '
      'pops=${widget.spawner.totalPops} '
      'active=$activeCount/${_balloons.length} '
      'y=${minY.toStringAsFixed(1)}..${maxY.toStringAsFixed(1)} '
      'particles=${_particles.length} '
      'shock=${_shockwaves.length} '
      'score=${widget.engine.juice.scoreBursts.length} '
      'missPop=${_missPopups.length} '
      'worldSpeed=${widget.spawner.worldSpeedBaseMultiplier.toStringAsFixed(2)} '
      'worldRamp=${widget.spawner.worldRampMultiplier.toStringAsFixed(2)} '
      'accuracySpeed=${widget.spawner.accuracyModifier.toStringAsFixed(2)} '
      'engineSpeed=${widget.spawner.engineSpeedMultiplier.toStringAsFixed(2)} '
      'combinedSpeed=${widget.spawner.combinedSpeedMultiplier.toStringAsFixed(2)} '
      'risePx=${widget.spawner.nominalRiseSpeed.toStringAsFixed(1)} '
      'riseRange=${widget.spawner.minimumRiseSpeed.toStringAsFixed(1)}'
      '..${widget.spawner.maximumRiseSpeed.toStringAsFixed(1)} '
      'worldSpawn=${widget.spawner.worldSpawnTargetInterval.toStringAsFixed(2)} '
      'adaptiveEngineSpawn=${widget.spawner.adaptiveEngineSpawnInterval.toStringAsFixed(2)} '
      'adaptiveFactor=${widget.spawner.adaptiveSpawnFactor.toStringAsFixed(2)} '
      'spawnTarget=${widget.spawner.targetSpawnInterval.toStringAsFixed(2)} '
      'spawnEased=${widget.spawner.spawnInterval.toStringAsFixed(2)} '
      'effectiveSpawn=${widget.spawner.effectiveSpawnInterval.toStringAsFixed(2)} '
      'spawnFloor=${widget.spawner.spawnFloor.toStringAsFixed(2)} '
      'spawnVariance=${widget.spawner.spawnVariance.toStringAsFixed(2)} '
      'cluster=${widget.spawner.lastSpawnBatch} '
      'runSec=${widget.spawner.engineElapsedSeconds.toStringAsFixed(1)} '
      'audio=${AudioPlayerService.muted ? 'muted' : 'on'} '
      'wind=${_levelUsesWind ? _windController.phase.name : 'off'} '
      'windSway=${_levelUsesWind ? _windController.normalizedSway.toStringAsFixed(3) : '0'} '
      'lagForgive=$_lagForgivenessTicks',
      type: DebugEventType.perf,
    );
  }

  Future<void> _logDeviceDiagnostics() async {
    try {
      final diag = await _nativeLifecycleChannel
          .invokeMethod<Map<dynamic, dynamic>>('getDeviceDiagnostics');

      if (!mounted || diag == null) return;

      String value(String key) => '${diag[key] ?? '?'}';

      widget.gameState.log(
        'SYSTEM: DEVICE DIAG '
        'model=${value('model')} '
        'sdk=${value('sdkInt')} '
        'refreshHz=${value('refreshHz')} '
        'appHeap=${value('appHeapUsedMb')}/${value('appHeapMaxMb')}MB '
        'systemAvail=${value('systemAvailMb')}MB '
        'systemTotal=${value('systemTotalMb')}MB '
        'threshold=${value('systemThresholdMb')}MB '
        'lowMemory=${value('lowMemory')} '
        'surfacePolicy=${value('surfacePolicy')} '
        'observedRenderSurface=${value('observedRenderSurface')}',
        type: DebugEventType.system,
      );
    } catch (_) {
      if (!mounted) return;

      widget.gameState.log(
        'SYSTEM: DEVICE DIAG unavailable',
        type: DebugEventType.system,
      );
    }
  }

  void _validateBenchmarkBinding() {
    final session = widget.benchmarkSession;
    if (session == null) {
      if (widget.spawner.benchmarkSeed != null) {
        throw StateError('Seeded gameplay requires its benchmark session');
      }
      return;
    }
    if (!QaBenchmarkFlags.enabled || session.isDisposed ||
        widget.skywardRun != null ||
        !identical(session.engine, widget.engine) ||
        !identical(session.gameState, widget.gameState) ||
        !identical(session.spawner, widget.spawner)) {
      throw StateError('Invalid benchmark gameplay binding');
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_releaseMotion != null) {
      final enabled = TickerMode.of(context);
      if (_motionTickerEnabled != enabled) {
        _motionTickerEnabled = enabled;
        _releaseMotion?.breakInterval();
      }
    }
    if (widget.benchmarkSession == null) return;

    // A muted Flutter ticker can keep accumulating elapsed time even though
    // its callbacks are suppressed. Both mute and unmute begin a new timing
    // epoch; the next active callback establishes a baseline, not a delta.
    final enabled = TickerMode.of(context);
    if (_benchmarkTickerEnabled != enabled) {
      _benchmarkTickerEnabled = enabled;
      _benchmarkLastTick = null;
      _lastTime = Duration.zero;
    }
  }

  @override
  void didUpdateWidget(covariant GameScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.benchmarkSession, widget.benchmarkSession)) {
      throw StateError('Benchmark session changes require a new GameScreen');
    }
    if (widget.benchmarkSession != null || widget.spawner.benchmarkSeed != null) {
      _validateBenchmarkBinding();
    }
  }

  @override
  void initState() {
    super.initState();
    _validateBenchmarkBinding();
    _skywardRun = widget.skywardRun;
    _leadController = LeadBalloonController();
    _windController = MicroburstController();
    _ribbonController = RibbonChainController();

    WidgetsBinding.instance.addObserver(this);
    _nativeLifecycleChannel.setMethodCallHandler(_handleNativeLifecycleCall);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);

    if (QaPaintCostStats.enabled) {
      widget.gameState.qaPaintCostStats = QaPaintCostStats();
    }
    widget.gameState.releaseMotionStats = _releaseMotion;
    widget.gameState.qaFrameGapStats = _qaFrameGaps;
    widget.gameState.qaFlutterFrameTimingStats = _qaFlutterTimings;
    widget.gameState.qaGameUpdateTimingStats = _qaGameUpdateTimings;
    widget.gameState.qaFramePhaseSlowStats = _qaPhaseStats;
    widget.gameState.qaFrameSchedulerStats = _qaSchedulerStats;
    widget.gameState.resetRunEvidence();
    final frameRequestProbe = QaFrameRequestBinding.active;
    if (frameRequestProbe != null) {
      frameRequestProbe.stats.reset();
      if (QaNativeHandoffFlags.enabled) {
        frameRequestProbe.handoff.reset();
        // One bounded startup calibration burst, no frame listeners.
        unawaited(frameRequestProbe.handoff.samplePhase('runStart'));
      } else {
        // Retain TJ-45K behavior unchanged in its control APK.
        unawaited(_sampleNativeFrameClock(frameRequestProbe.stats));
      }
    }
    // One reset per run; no recurring platform calls or frame requests.
    if (QaAppFrameTraceFlags.enabled) {
      unawaited(_nativeLifecycleChannel
          .invokeMethod<void>('resetQaSlowFrameMarkers')
          .catchError((Object _) {}));
    }
    unawaited(QaAndroidWindowFrames.start());
    if (_qaFlutterTimings != null) {
      WidgetsBinding.instance.addTimingsCallback(_onFlutterTimings);
    }

    widget.gameState.log(
      'SYSTEM: GAME WIRED',
      type: DebugEventType.system,
    );

    unawaited(_logDeviceDiagnostics());

    // Benchmark mounting must not initialize the player's global audio pool.
    // A controlled benchmark audio policy is a separate, pending milestone.
    if (widget.benchmarkSession == null) {
      AudioPlayerService.warmUpPop();
    }

    widget.engine.difficulty.reset();
    widget.engine.runLifecycle.startRun(
      runId: DateTime.now().millisecondsSinceEpoch.toString(),
    );

    _lastReportedWorld = widget.spawner.currentWorld;

    _controller = GameController(
      momentum: MomentumController(),
      tier: TierController(),
      speed: SpeedCurve(),
      gameState: widget.gameState,
      tapNow: widget.benchmarkSession == null ? null : _benchmarkTapNow,
    );

    if (widget.benchmarkSession == null) {
      _surge = WorldSurgePulse(vsync: this);
    } else {
      // Lightning has an independent stream, consumed only on surge events.
      // Never let a controlled workload activate shared audio or haptics.
      final lightningRandom = Random(_benchmarkLightningSeed);
      _surge = WorldSurgePulse(
        vsync: this,
        audioEnabled: false,
        hapticsEnabled: false,
        hapticsAllowed: false,
        nextLightningSeed: () => lightningRandom.nextInt(1 << 31),
        logicalNowMicros: _benchmarkLogicalNowMicros,
      );
    }
    _benchmarkParticleRandom = widget.benchmarkSession == null
        ? null
        : Random(_benchmarkParticleSeed);
    final benchmarkMode = widget.benchmarkSession?.autoTapMode;
    _autoTapController = benchmarkMode == null
        ? AutoTapController()
        : AutoTapController(
            enabled: true,
            mode: benchmarkMode,
            benchmarkSeed: QaBenchmarkSession.autoTapSeed,
          );
    // Active workloads use logical warm-up instead of an animation callback.
    // Passive benchmarks and ordinary gameplay retain the original intro.
    if (benchmarkMode != null) _showIntro = false;

    _lastWalletBalance = widget.engine.wallet.balance;
    _walletPulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    );
    _walletScale = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween(begin: 1.0, end: 1.15).chain(
          CurveTween(curve: Curves.easeOut),
        ),
        weight: 50,
      ),
      TweenSequenceItem(
        tween: Tween(begin: 1.15, end: 1.0).chain(
          CurveTween(curve: Curves.easeIn),
        ),
        weight: 50,
      ),
    ]).animate(_walletPulse);

    _ticker = createTicker(_onTick)..start();
  }

  Future<void> _submitQaSlowFrameMarker(
      QaFrameRequestStats stats, QaFrameRequestObservation observation,
      int generation) async {
    try {
      final reply = await _nativeLifecycleChannel
          .invokeMapMethod<String, dynamic>('traceQaSlowFrame', <String, int>{
        'frameId': observation.frameId,
        'requestToBeginUs': observation.requestToBeginUs!,
      });
      final status = reply?['status'];
      final bootNs = reply?['nativeReceiptBootNs'];
      final echoedId = reply?['frameId'];
      stats.completeQaSlowFrameMarker(observation.frameId, generation,
          echoedId == observation.frameId && status is String
              ? status : 'failed',
          nativeBootNs: bootNs is int ? bootNs : -1);
    } catch (_) {
      stats.completeQaSlowFrameMarker(
          observation.frameId, generation, 'failed');
    }
  }

  Future<void> _sampleNativeFrameClock(QaFrameRequestStats stats) async {
    final before = stats.clockUs;
    try {
      final anchor = await _nativeLifecycleChannel.invokeMapMethod<String, dynamic>(
        'getQaFrameClockAnchor',
      );
      final after = stats.clockUs;
      if (!mounted || anchor == null) return;
      final monotonic = anchor['monotonicNs'];
      final boottime = anchor['boottimeNs'];
      if (monotonic is int && boottime is int) {
        stats.recordClockAnchor(
          dartBeforeUs: before,
          dartAfterUs: after,
          nativeMonotonicNs: monotonic,
          nativeBoottimeNs: boottime,
        );
      }
    } catch (_) {
      // The report exposes a missing anchor, without impacting gameplay.
    }
  }

  void _triggerShieldBreakFeedback() {
    _showShieldFlash = true;

    _shieldFlashTimer?.cancel();
    _shieldFlashTimer = Timer(
      const Duration(milliseconds: 250),
      () {
        if (!mounted) return;
        setState(() {
          _showShieldFlash = false;
        });
      },
    );

    if (widget.benchmarkSession == null) {
      AudioPlayerService.playShieldBreak();
    }
    if (mounted) setState(() {});
  }

  void _trimVisualEffects() {
    _trimOldest(_particles, _maxParticles);
    _trimOldest(_shockwaves, _maxShockwaves);
    _trimOldest(_missPopups, _maxMissPopups);
  }

  void _trimOldest<T>(List<T> items, int maxItems) {
    if (items.length <= maxItems) return;

    items.removeRange(0, items.length - maxItems);
  }

  int _syncQaRunEvidence() {
    final snapshot =
        widget.engine.runLifecycle.getSnapshot();

    widget.gameState.syncRunEvidence(
      runId: snapshot.runId,
      state: snapshot.state.name,
      endReason:
          snapshot.endReason?.name ?? 'none',
      misses: snapshot.misses,
      escapes: snapshot.escapes,
      bestStreak: snapshot.bestStreak,
      accuracy01: snapshot.accuracy01,
      shieldActive:
          widget.engine.runLifecycle.isShieldActive,
    );

    widget.gameState.recordDifficultyEvidence(
      combinedSpeedMultiplier:
          widget.spawner.combinedSpeedMultiplier,
      effectiveSpawnInterval:
          widget.spawner.effectiveSpawnInterval,
      spawnBatch:
          widget.spawner.lastSpawnBatch,
      hitches: _perfHitchCount,
    );

    return snapshot.escapes;
  }

  int _resumeSecondsRemaining() {
    final until = _resumeGraceUntil;
    if (until == null) return 0;

    final remainingMs = until.difference(DateTime.now()).inMilliseconds;
    if (remainingMs <= 0) return 0;

    return (remainingMs / 1000).ceil().clamp(1, 3);
  }

  bool get _isInResumeGrace {
    final until = _resumeGraceUntil;
    return until != null && DateTime.now().isBefore(until);
  }

  Future<void> _handleNativeLifecycleCall(MethodCall call) async {
    switch (call.method) {
      case 'nativePause':
        _pauseForNativeLifecycle('${call.arguments ?? 'native'}');
        return;
      case 'nativeResume':
        _resumeFromLifecyclePause();
        return;
      case 'nativeResumeSilent':
        _resumeFromNativeLifecycleSilently();
        return;
      case 'nativeDebug':
        widget.gameState.log(
          'SYSTEM: native debug ${call.arguments ?? ''}',
          type: DebugEventType.system,
        );
        return;
      default:
        return;
    }
  }

  void _pauseForNativeLifecycle(String reason) {
    if (_isRunEnded || widget.benchmarkSession?.clock.isStopped == true) {
      return;
    }

    if (_isLifecyclePaused) {
      if (!_showLifecyclePauseOverlay) {
        setState(() {
          _showLifecyclePauseOverlay = true;
        });
      }
      return;
    }

    _releaseMotion?.breakInterval();
    _qaSchedulerStats?.markLifecycle('nativePause');
    QaFrameRequestBinding.active?.stats.markLifecycle();
    if (QaClockEpochFlags.enabled) {
      QaFrameRequestBinding.active?.handoff.markLifecycle('nativePause');
    }
    _isLifecyclePaused = true;
    _showLifecyclePauseOverlay = true;
    _resumeGraceUntil = null;
    _lastTime = Duration.zero;
    _benchmarkLastTick = null;

    if (_ticker.isActive) {
      _ticker.stop();
    }

    widget.gameState.log(
      'SYSTEM: native lifecycle pause ($reason)',
      type: DebugEventType.system,
    );

    if (mounted) setState(() {});
  }

  void _pauseForLifecycle(
    AppLifecycleState state, {
    required bool showOverlayImmediately,
  }) {
    if (_isRunEnded || widget.benchmarkSession?.clock.isStopped == true) {
      return;
    }

    if (_isLifecyclePaused) {
      if (showOverlayImmediately && !_showLifecyclePauseOverlay) {
        setState(() {
          _showLifecyclePauseOverlay = true;
        });
      }
      return;
    }

    _releaseMotion?.breakInterval();
    _qaSchedulerStats?.markLifecycle('flutterPause');
    QaFrameRequestBinding.active?.stats.markLifecycle();
    if (QaClockEpochFlags.enabled) {
      QaFrameRequestBinding.active?.handoff.markLifecycle('flutterPause');
    }
    _isLifecyclePaused = true;
    _showLifecyclePauseOverlay = showOverlayImmediately;
    _resumeGraceUntil = null;
    _lastTime = Duration.zero;
    _benchmarkLastTick = null;

    if (_ticker.isActive) {
      _ticker.stop();
    }

    widget.gameState.log(
      showOverlayImmediately
          ? 'SYSTEM: lifecycle visible pause ($state)'
          : 'SYSTEM: lifecycle silent freeze ($state)',
      type: DebugEventType.system,
    );

    if (mounted) setState(() {});
  }

  void _resumeFromLifecyclePause() {
    if (_benchmarkCompletionScheduled ||
        widget.benchmarkSession?.clock.isStopped == true ||
        !_isLifecyclePaused || _isRunEnded) {
      return;
    }

    final shouldUseGrace = _showLifecyclePauseOverlay;
    _releaseMotion?.breakInterval();
    _qaSchedulerStats?.markLifecycle('resumeGraceOrSilent');
    QaFrameRequestBinding.active?.stats.markLifecycle();
    if (QaClockEpochFlags.enabled) {
      QaFrameRequestBinding.active?.handoff.markLifecycle('resumeGraceOrSilent');
    }

    _isLifecyclePaused = false;
    _showLifecyclePauseOverlay = false;
    _resumeGraceUntil =
        shouldUseGrace ? DateTime.now().add(_resumeGraceDuration) : null;
    _lastTime = Duration.zero;
    _benchmarkLastTick = null;

    widget.gameState.log(
      shouldUseGrace
          ? 'SYSTEM: lifecycle resume grace'
          : 'SYSTEM: lifecycle silent resume',
      type: DebugEventType.system,
    );

    if (!_ticker.isActive) {
      _ticker.start();
    }

    if (mounted) setState(() {});
  }

  void _resumeFromNativeLifecycleSilently() {
    if (_benchmarkCompletionScheduled ||
        widget.benchmarkSession?.clock.isStopped == true || _isRunEnded) {
      return;
    }

    _releaseMotion?.breakInterval();
    _qaSchedulerStats?.markLifecycle('nativeSilentResume');
    QaFrameRequestBinding.active?.stats.markLifecycle();
    if (QaClockEpochFlags.enabled) {
      QaFrameRequestBinding.active?.handoff.markLifecycle('nativeSilentResume');
    }
    _isLifecyclePaused = false;
    _showLifecyclePauseOverlay = false;
    _resumeGraceUntil = null;
    _lastTime = Duration.zero;
    _benchmarkLastTick = null;

    widget.gameState.log(
      'SYSTEM: native lifecycle silent resume',
      type: DebugEventType.system,
    );

    if (!_ticker.isActive) {
      _ticker.start();
    }

    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _resumeFromLifecyclePause();
      return;
    }

    if (state == AppLifecycleState.inactive) {
      // Ignore focus-loss blips entirely.
      // Screenshots, tiny system overlays, and some notification flashes can
      // report inactive even though the game is still visible.
      return;
    }

    _pauseForLifecycle(state, showOverlayImmediately: true);
  }

  void _onTick(Duration elapsed) {
    final motion = _releaseMotion;
    if (motion != null) {
      // Observe existing active callbacks only. Never request another frame.
      if (_isRunEnded || _isLifecyclePaused || _resumeGraceUntil != null ||
          _showIntro || _motionTickerEnabled == false ||
          widget.gameState.screenMode != ScreenMode.game) {
        motion.breakInterval();
      } else {
        motion.observe(elapsed.inMicroseconds);
      }
    }
    final benchmark = widget.benchmarkSession;
    if (_benchmarkCompletionScheduled) return;
    if (benchmark != null && benchmark.isDisposed) {
      benchmark.clock.stop();
      return;
    }
    // An operator may stop an open-ended benchmark while gameplay
    // remains mounted to receive outstanding raster timings. Do not
    // accumulate ticker-gap or update diagnostics during that interval.
    // Keep the ownership receipt path alive until the report cutoff.
    if (benchmark != null && benchmark.clock.isStopped) {
      benchmark.frameOwnership.seal();
      if (_finishBoundedBenchmark()) return;
      _ticker.stop();
      return;
    }
    if (benchmark != null && !_benchmarkTickerEnabled) {
      _benchmarkLastTick = null;
      return;
    }
    if (_isRunEnded) {
      benchmark?.clock.stop();
      benchmark?.frameOwnership.seal();
      _syncQaRunEvidence();
      if (_finishBoundedBenchmark()) return;
      _lastTime = elapsed;
      _maybeSubmitLeaderboard();
      if (mounted) setState(() {});
      return;
    }

    if (_isLifecyclePaused) {
      _benchmarkLastTick = null;
      _lastTime = elapsed;
      return;
    }

    if (_resumeGraceUntil != null) {
      _benchmarkLastTick = null;
      if (_isInResumeGrace) {
        _lastTime = elapsed;
        if (mounted) setState(() {});
        return;
      }

      _resumeGraceUntil = null;
      _lastTime = Duration.zero;
      if (mounted) setState(() {});
      return;
    }

    // One registration per active benchmark ticker callback, including
    // baseline/zero-step callbacks and the final gameplay frame. This is
    // an observation, not proof of engine submission or presentation.
    // Paused, muted, grace and already-stopped callbacks are excluded.
    if (benchmark != null && _qaFlutterTimings != null &&
        !benchmark.clock.isStopped) {
      final scheduler = SchedulerBinding.instance;
      benchmark.frameOwnership.registerObservedFrame(
        schedulerTimestampUs:
            scheduler.currentSystemFrameTimeStamp.inMicroseconds,
        engineFrameNumber: scheduler.platformDispatcher.frameData.frameNumber,
      );
    }

    final rawDt = (_lastTime == Duration.zero)
        ? 0.016
        : (elapsed - _lastTime).inMicroseconds / 1e6;

    // TJ-45H observes this existing Ticker callback without scheduling
    // additional frames or changing frame pacing.
    final schedulerStats = _qaSchedulerStats;
    if (schedulerStats != null) {
      final scheduler = SchedulerBinding.instance;
      final rawStampUs =
          scheduler.currentSystemFrameTimeStamp.inMicroseconds;
      final sample = schedulerStats.recordTick(
        tickerElapsedUs: elapsed.inMicroseconds,
        engineFrameStampUs: rawStampUs,
        wallStampUs: schedulerStats.clockUs,
        transientPhase: scheduler.schedulerPhase == SchedulerPhase.transientCallbacks,
        debugVisible: widget.gameState.screenMode == ScreenMode.debug,
      );
      // Same existing callback, same frame ID, no extra scheduling.
      final frameProbe = QaFrameRequestBinding.active;
      if (frameProbe != null) {
        final observation = frameProbe.stats.recordTicker(
          tickerSample: schedulerStats.tickSamples,
          wallUs: frameProbe.stats.clockUs,
          rawStampUs: rawStampUs,
        );
        // TJ-45N: at most 32 platform-channel breadcrumbs per RUN,
        // only for slow request-to-begin events already detected by TJ-45K.
        // The marker is created after the observed callback; it does NOT
        // timestamp native VSync or prove actual Surface presentation.
        if (QaAppFrameTraceFlags.enabled && observation != null &&
            (observation.requestToBeginUs ?? 0) >=
                QaFrameRequestStats.slowThresholdUs) {
          final generation =
              frameProbe.stats.reserveQaSlowFrameMarker(observation);
          if (generation != null) {
            // The reply establishes native receipt, NOT that Perfetto
            // recorded the marker or the screen presented this frame.
            unawaited(_submitQaSlowFrameMarker(
              frameProbe.stats, observation, generation,
            ));
          }
        }
      }
      if (sample != null) {
        scheduler.addPostFrameCallback((_) {
          if (!mounted) return;
          schedulerStats.recordPostFrame(
            sample, schedulerStats.clockUs,
            scheduler.currentSystemFrameTimeStamp.inMicroseconds,
          );
        });
      }
    }

    _lastTime = elapsed;

    final dt = rawDt.clamp(0.0, _maxGameplayDt).toDouble();

    if (rawDt >= _lagFrameDt) {
      _lagForgivenessTicks = _lagForgivenessTickWindow;
    } else if (_lagForgivenessTicks > 0) {
      _lagForgivenessTicks--;
    }

    final instFps = rawDt > 0 ? (1.0 / rawDt) : 0.0;
    _fps = (_fps == 0.0) ? instFps : (_fps * 0.9 + instFps * 0.1);
    _perfTraceClock += rawDt;
    final isPerfHitch = rawDt >= _perfHitchDt;
    _qaFrameGaps?.record(
      rawDeltaSeconds: rawDt,
      runSeconds: widget.spawner.engineElapsedSeconds,
    );
    if (isPerfHitch) {
      _perfHitchCount++;
    }
    widget.gameState.viewportHeight = _lastSize.height;

    // Monotonic wall time of this tick's synchronous game update only.
    // The preceding ticker gap is a separate clock; do not infer causality.
    final updateStartUs = _qaUpdateClock?.elapsedMicroseconds;
    final continueFrame = benchmark == null
        ? _updateGameplayStep(dt)
        : _advanceBenchmarkGameplay(benchmark, elapsed);
    if (benchmark != null && benchmark.clock.isStopped) {
      benchmark.frameOwnership.seal();
    }
    if (!continueFrame) {
      if (_finishBoundedBenchmark()) return;
      if (mounted) setState(() {});
      return;
    }

    if (isPerfHitch || _perfTraceClock >= _perfTraceInterval) {
      _logPerfTrace(
        label: isPerfHitch ? 'HITCH' : 'SNAP',
        rawDt: rawDt,
        dt: dt,
      );

      if (_perfTraceClock >= _perfTraceInterval) {
        _perfTraceClock = 0.0;
      }
    }

    if (updateStartUs != null) {
      _qaGameUpdateTimings?.record(
        durationMicros: _qaUpdateClock!.elapsedMicroseconds - updateStartUs,
        precedingTickerHitch: isPerfHitch,
      );
    }
    if (_finishBoundedBenchmark()) return;
    _renderGameplayTick();
  }

  // B20a deliberately starts with balloon-only ordinary Endless frames.
  // Every other case retains the original full widget rebuild, including
  // score snapshots, animated widget effects, Skyward and benchmark sessions.
  bool get _scenePaintOnlyEligible =>
      widget.benchmarkSession == null && !_isSkyward && !_showIntro &&
      !_isRunEnded && !_isGameplayFrozenByLifecycle && !_showHud &&
      _motionTickerEnabled != false &&
      widget.gameState.screenMode == ScreenMode.game &&
      !widget.gameState.autoTapEnabled &&
      !_dangerMode && !_showShieldFlash && !_reviveFlashActive &&
      !_reviveProtectionActive && !_surge.hasRunningVisualAnimation &&
      !_surge.showNextWorldColor &&
      _particles.isEmpty && _shockwaves.isEmpty && _missPopups.isEmpty &&
      !widget.engine.juice.hasScoreBursts && _popShake == 0.0;

  void _renderGameplayTick() {
    final gate = _sceneRepaint;
    if (gate != null) {
      final painted = gate.tryPaintOnly(
        eligible: _scenePaintOnlyEligible,
        world: widget.spawner.currentWorld,
        streak: widget.engine.runLifecycle.getSnapshot().streak,
        wallet: widget.engine.wallet.balance,
        muted: widget.engine.isMuted,
      );
      _releaseMotion?.recordSceneRoute(paintOnly: painted);
      if (painted) return;
    }
    setState(() {});
  }

  /// Freeze bounded workload ticking and notify the route once, after the
  /// current frame's synchronous build/paint work. Natural termination may
  /// finish before the target; the clock retains that distinction.
  bool _finishBoundedBenchmark() {
    final session = widget.benchmarkSession;
    if (session == null || session.clock.targetSteps == null ||
        !session.clock.isStopped || session.isDisposed) return false;
    if (_benchmarkCompletionScheduled) return true;
    _benchmarkCompletionScheduled = true;
    session.frameOwnership.seal();
    _ticker.stop();
    _syncQaRunEvidence();
    if (mounted) setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || session.isDisposed ||
          !identical(widget.benchmarkSession, session)) return;
      widget.onBenchmarkCompleted?.call();
    });
    return true;
  }

  /// Uses the session-owned clock, never the clamped production delta.
  /// A fresh ticker epoch establishes a baseline without inventing time.
  /// Frame diagnostics remain outside this batch, once per ticker callback.
  bool _advanceBenchmarkGameplay(QaBenchmarkSession session, Duration elapsed) {
    final clock = session.clock;
    if (!mounted || session.isDisposed ||
        widget.engine.runLifecycle.state != RunState.running) {
      clock.stop();
      return false;
    }
    final previous = _benchmarkLastTick;
    _benchmarkLastTick = elapsed;
    if (previous == null || clock.isStopped) return true;

    var continueFrame = true;
    clock.advance(elapsed - previous, (stepDt, stepIndex) {
      _benchmarkActiveStep = stepIndex;
      try {
        continueFrame = _updateGameplayStep(stepDt);
      } finally {
        _benchmarkActiveStep = null;
      }
      // The helper's bool controls legacy diagnostics, not run state.
      // Stop after a successful terminal step, before any subsequent step.
      if (!continueFrame || !mounted || session.isDisposed ||
          widget.engine.runLifecycle.state != RunState.running) {
        clock.stop();
      }
    });
    return continueFrame && mounted && !session.isDisposed;
  }

  /// Advances gameplay once, without recording ticker/frame diagnostics.
  /// False preserves the existing early-victory path, which skips the
  /// remaining frame diagnostics. Other run-end paths retain their behavior.
  /// This still uses existing gameplay clocks and is not deterministic yet.
  bool _updateGameplayStep(double dt) {
    widget.engine.update(dt);

    final shieldNow =
        widget.engine.runLifecycle.isShieldActive;

    if (!_previousShieldState && shieldNow) {
      widget.gameState.recordShieldActivation(
        world: widget.spawner.currentWorld,
        pops: widget.spawner.totalPops,
        runSeconds:
            widget.spawner.engineElapsedSeconds,
      );
    }

    if (_previousShieldState && !shieldNow) {
      _triggerShieldBreakFeedback();
    }

    _previousShieldState = shieldNow;

    final currentBalance = widget.engine.wallet.balance;
    if (currentBalance < _lastWalletBalance) {
      _walletPulse.forward(from: 0);
    }
    _lastWalletBalance = currentBalance;

    final accuracy = _controller.accuracy01;

    double adaptiveFactor = 1.0;

    if (accuracy > 0.93) {
      adaptiveFactor = 0.94;
    } else if (accuracy < 0.75) {
      adaptiveFactor = 1.08;
    }

    final adaptiveSpawnInterval =
        widget.engine.difficulty.snapshot.spawnInterval * adaptiveFactor;

    widget.spawner.update(
      dt: dt,
      tier: 0,
      balloons: _balloons,
      viewportHeight: _lastSize.height,
      engineSpawnInterval: adaptiveSpawnInterval,
      engineSpeedMultiplier:
          widget.engine.difficulty.snapshot.speedMultiplier,
      adaptiveSpawnFactor: adaptiveFactor,
      engineElapsedSeconds: widget.engine.difficulty.elapsed,
      baseRiseSpeed: baseRiseSpeed,
      engineMaxSimultaneousSpawns:
          widget.engine.difficulty.snapshot.maxSimultaneousSpawns,
    );

    if (_levelUsesLead && !_showIntro && _lastSize.height > 0) {
      final hasLead = _balloons.any(
        (balloon) => balloon.type == BalloonType.lead && !balloon.isPopped,
      );
      if (_leadController.update(dt: dt, hasActiveLead: hasLead)) {
        final lead = _leadController.createLead();
        _balloons.add(lead);
        AudioPlayerService.playLeadWhistle();
        widget.gameState.log(
          'SKYWARD LEAD SPAWN id=${lead.id} y=${lead.y.toStringAsFixed(1)}',
          type: DebugEventType.system,
        );
        if (_levelUsesAllHazards) {
          final ribbonActive = _balloons.any(
            (balloon) =>
                balloon.type == BalloonType.ribbon && !balloon.isPopped,
          );
          widget.gameState.log(
            'SKYWARD LEADSTORM LEAD_SPAWN id=${lead.id} '
            'windPhase=${_windController.phase.name} '
            'ribbonActive=$ribbonActive',
            type: DebugEventType.system,
          );
        }
      }
    }

    // Skyward-only wind is scheduled after the intro, never during Endless.
    // The same normalized offset drives rendering and hit testing, because
    // the moved Balloon model stores its actual tappable xOffset.
    if (_levelUsesWind && !_showIntro && _lastSize.width > 0) {
      if (_windController.update(dt)) {
        final phase = _windController.phase.name;
        final direction = _windController.direction > 0 ? 'right' : 'left';
        widget.gameState.log(
          'SKYWARD WIND phase=$phase direction=$direction '
          'gusts=${_windController.gustCount}',
          type: DebugEventType.system,
        );
      }
    }

    // Skyward ribbon groups use a separate deterministic spawn schedule.
    // They are never added to Endless Arcade's random balloon pool.
    if (_levelUsesRibbon && !_showIntro && _lastSize.height > 0) {
      final hasRibbon = _balloons.any(
        (balloon) => balloon.type == BalloonType.ribbon && !balloon.isPopped,
      );
      if (_ribbonController.update(dt: dt, hasActiveRibbon: hasRibbon)) {
        final pair = _ribbonController.createPair(
          viewportHeight: _lastSize.height,
        );
        _balloons.addAll(pair);
        widget.gameState.log(
          'SKYWARD RIBBON SPAWN group=${pair.first.ribbonGroupId} '
          'members=${pair.length} '
          'windPhase=${_levelUsesWind ? _windController.phase.name : 'off'}',
          type: DebugEventType.system,
        );
        if (_levelUsesAllHazards) {
          final leadActive = _balloons.any(
            (balloon) => balloon.type == BalloonType.lead && !balloon.isPopped,
          );
          widget.gameState.log(
            'SKYWARD LEADSTORM RIBBON_SPAWN '
            'group=${pair.first.ribbonGroupId} '
            'windPhase=${_windController.phase.name} '
            'leadActive=$leadActive',
            type: DebugEventType.system,
          );
        }
      }
    }

    final currentWorld = widget.spawner.currentWorld;
    if (currentWorld != _lastReportedWorld) {
      _lastReportedWorld = currentWorld;
      widget.engine.runLifecycle.report(
        WorldTransitionEvent(newWorldLevel: currentWorld),
      );
    }

    if (!_isSkyward && widget.spawner.totalPops >= _tapJunkieVictoryPops &&
        widget.engine.runLifecycle.state == RunState.running) {
      widget.engine.runLifecycle.endRun(EndReason.victory);
      _syncQaRunEvidence();
      _maybeSubmitLeaderboard();
      return false;
    }

    if (!_canCountMisses && _balloons.isNotEmpty) {
      _canCountMisses = true;
    }

    for (int i = 0; i < _balloons.length; i++) {
      final b = _balloons[i];

      final engineSpeed = widget.engine.difficulty.snapshot.speedMultiplier;

      final isRibbon = _levelUsesRibbon && b.type == BalloonType.ribbon;
      final speed = baseRiseSpeed *
          widget.spawner.speedMultiplier *
          engineSpeed *
          (isRibbon
              ? RibbonChainController.sharedRiseSpeedMultiplier
              : b.riseSpeedMultiplier);

      final isLead = b.type == BalloonType.lead;
      final moved = b.movedBy(isLead
          ? LeadBalloonController.descentPixelsPerSecond *
              b.riseSpeedMultiplier * dt
          : -speed * dt);
      final driftX = moved.driftedX(
        // Ribbon partners have distinct phases, so each one drifts
        // independently without changing the regular/Endless motion.
        amplitude: isLead
            ? 0.015
            : (isRibbon ? RibbonChainController.swayAmplitude : 0.035),
        frequency: 0.015,
      );

      _balloons[i] = moved.withXOffset(
        _levelUsesWind && !isLead && !isRibbon
            ? _windController.applySway(driftX)
            : driftX,
      );
    }

    // Level 6 mixed hazard: gusts move each connected ribbon group as
    // one object, preserving the two balloons' organic independent sway.
    // A member at the edge caps the group's shared wind displacement.
    // This runs only for Skyward levels containing BOTH hazards; normal
    // balloons still use the original independent wind limit above.
    if (_levelUsesWind && _levelUsesRibbon && _windController.isGusting) {
      final groups = <String, List<int>>{};
      for (var i = 0; i < _balloons.length; i++) {
        final b = _balloons[i];
        final groupId = b.ribbonGroupId;
        if (!b.isPopped &&
            b.type == BalloonType.ribbon &&
            groupId != null) {
          groups.putIfAbsent(groupId, () => <int>[]).add(i);
        }
      }
      for (final members in groups.values) {
        final shift = _windController.boundedGroupSway(
          members.map((index) => _balloons[index].xOffset),
        );
        if (shift == 0) continue;
        for (final index in members) {
          final b = _balloons[index];
          _balloons[index] = b.withXOffset(b.xOffset + shift);
        }
      }
    }

    for (int i = 0; i < _particles.length; i++) {
      _particles[i] = _particles[i].advance(dt);
    }
    _particles.removeWhere((p) => !p.alive);

    for (int i = 0; i < _shockwaves.length; i++) {
      _shockwaves[i] = _shockwaves[i].advance(dt);
    }
    _shockwaves.removeWhere((w) => !w.alive);

    for (int i = 0; i < _missPopups.length; i++) {
      _missPopups[i] = _missPopups[i].advance(dt);
    }
    _missPopups.removeWhere((m) => !m.alive);
    _trimVisualEffects();

    _popShake *= 0.68;
    if (_popShake < 0.1) {
      _popShake = 0;
    }

    int escapedThisTick = 0;

    for (int i = _balloons.length - 1; i >= 0; i--) {
      final b = _balloons[i];
      if (LeadBalloonController.isBeyondExit(
        balloon: b,
        viewportHeight: _lastSize.height,
        margin: balloonRadius,
      )) {
        if (!b.isPopped) {
          // A connected ribbon PAIR is one missed opportunity, even when
          // the two members cross the exit on adjacent frames.
          if (_levelUsesRibbon && b.type == BalloonType.ribbon) {
            if (_ribbonController.shouldCountEscape(b)) escapedThisTick++;
          } else {
            escapedThisTick++;
          }
          if (b.type == BalloonType.lead) {
            widget.gameState.log(
              'SKYWARD LEAD ESCAPED id=${b.id}',
              type: DebugEventType.system,
            );
          }
        }
        _balloons.removeAt(i);
      }
    }

    if (escapedThisTick > 0) {
      final tapAge = _controller.timeSinceLastTap;

      if (tapAge != null && tapAge < _mercyWindow) {
        widget.gameState.recordMercyEscapePrevention(
          escapesPrevented: escapedThisTick,
          world: widget.spawner.currentWorld,
          pops: widget.spawner.totalPops,
          runSeconds:
              widget.spawner.engineElapsedSeconds,
        );

        escapedThisTick = 0;
      }

      if (escapedThisTick > 0 &&
          !_reviveProtectionActive) {
        if (widget.engine.runLifecycle.isShieldActive) {
          widget.gameState.recordShieldAbsorption(
            escapesPrevented: escapedThisTick,
            world: widget.spawner.currentWorld,
            pops: widget.spawner.totalPops,
            runSeconds:
                widget.spawner.engineElapsedSeconds,
          );
        }

        _controller.registerEscapes(
          escapedThisTick,
        );

        // Keep level failures consistent with TJ Engine's active shield:
        // one shielded escape event is absorbed rather than charged.
        final shieldAbsorbsEvent =
            widget.engine.runLifecycle.isShieldActive;
        if (_skywardRun != null && !shieldAbsorbsEvent) {
          for (var i = 0; i < escapedThisTick; i++) {
            _skywardRun!.recordEscape();
          }
        }

        widget.engine.runLifecycle.report(
          EscapeEvent(count: escapedThisTick),
        );

        if (_skywardRun?.isFailed == true && !_isRunEnded) {
          widget.engine.runLifecycle.endRun(EndReason.escapeLimit);
        }

        if (_isRunEnded) {
          _syncQaRunEvidence();
        }
      }
    }

    _balloons.sort((a, b) =>
        balloonTypeConfig[a.type]!.zLayer.compareTo(
          balloonTypeConfig[b.type]!.zLayer,
        ));

    _controller.update(_balloons, dt);

    // Legacy QA auto-tap uses wall time and frame-sensitive input behavior.
    // Never consume legacy settings in a benchmark.
    if (widget.benchmarkSession == null) {
      _autoTapController
        ..enabled = widget.gameState.autoTapEnabled
        ..mode = _autoTapModeFromIndex(widget.gameState.autoTapModeIndex);

      _autoTapController.update(
        canTap:
            !_showIntro && !_isRunEnded && !_isGameplayFrozenByLifecycle && _canCountMisses,
        lastSize: _lastSize,
        balloons: _balloons,
        onTapAt: _handleAutoTapAt,
      );
    } else if (widget.benchmarkSession!.autoTapMode != null) {
      final step = _benchmarkActiveStep!;
      if (step >= _benchmarkInputWarmupSteps &&
          !_isRunEnded &&
          !_isGameplayFrozenByLifecycle &&
          _canCountMisses &&
          _lastSize.width > 0 &&
          _lastSize.height > 0) {
        // Exclude off-screen targets: a pop should exercise visible rendering.
        final visible = _balloons.where((balloon) =>
            !balloon.isPopped &&
            balloon.y >= 0 &&
            balloon.y <= _lastSize.height &&
            balloon.xOffset >= -1 &&
            balloon.xOffset <= 1).toList();
        _autoTapController.update(
          canTap: true,
          lastSize: _lastSize,
          balloons: visible,
          onTapAt: _handleBenchmarkTapAt,
          benchmarkElapsedMs: step * Duration.millisecondsPerSecond ~/
              QaBenchmarkClock.stepsPerSecond,
        );
      }
    }

    final escapesNow =
        _syncQaRunEvidence();

    _dangerMode =
        _controller.missCount >= 9 ||
        escapesNow >= 2;

    if (_dangerMode) {
      _dangerPulseT += dt * 1.45;
    } else {
      _dangerPulseT = 0.0;
    }

    _surge.maybeTrigger(
      totalPops: widget.spawner.totalPops,
      currentWorld: widget.spawner.currentWorld,
      world2Pops: BalloonSpawner.world2Pops,
      world3Pops: BalloonSpawner.world3Pops,
      world4Pops: BalloonSpawner.world4Pops,
    );

    return true;
  }

  void _maybeSubmitLeaderboard() {
    // Level-based attempts must not contaminate Endless Arcade rankings.
    if (_isSkyward || widget.spawner.benchmarkSeed != null) return;
    final summary = widget.engine.runLifecycle.latestSummary;
    if (summary == null) return;

    if (_rewardCreditedEndTime != summary.endTime) {
      _rewardCreditedEndTime = summary.endTime;
      widget.engine.creditRunCoins(summary);
    }

    if (_leaderboardSubmitted) return;
    _leaderboardSubmitted = true;

    widget.engine.submitLatestRunToLeaderboard().then((placement) {
      if (!mounted) return;
      setState(() {
        _leaderboardPlacement = placement;
      });
    });
  }

  int _milestoneForStreak(int streak) {
    if (streak >= 30) return 3;
    if (streak >= 20) return 2;
    if (streak >= 10) return 1;
    return 0;
  }

  void _handleAutoTapAt(Offset localPosition) {
    _handleTap(
      TapDownDetails(
        localPosition: localPosition,
        globalPosition: localPosition,
      ),
    );
  }

  AutoTapMode _autoTapModeFromIndex(int index) {
    switch (index) {
      case 1:
        return AutoTapMode.human;
      case 2:
        return AutoTapMode.fail;
      default:
        return AutoTapMode.clean;
    }
  }

  void _toggleAutoTap() {
    if (widget.benchmarkSession != null) return;
    setState(() {
      widget.gameState.toggleAutoTap();
    });

    if (!widget.gameState.autoTapEnabled) {
      _autoTapController.reset();
    }
  }

  void _cycleAutoTapMode() {
    if (widget.benchmarkSession != null) return;
    setState(() {
      widget.gameState.cycleAutoTapMode();
    });
  }

  Widget _buildDebugHudChip({
    required String label,
    required VoidCallback onTap,
    bool active = false,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: active
                ? Colors.amberAccent.withOpacity(0.16)
                : Colors.black.withOpacity(0.35),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: active
                  ? Colors.amberAccent.withOpacity(0.55)
                  : Colors.white.withOpacity(0.10),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: active ? Colors.amberAccent : Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.4,
            ),
          ),
        ),
      ),
    );
  }

  int _popLinkedRibbonPeers(Balloon? tapped) {
    if (!_levelUsesRibbon || tapped == null) return 0;
    final peers = RibbonChainController.linkedPeers(
      tapped: tapped,
      balloons: _balloons,
    );
    if (peers.isEmpty) return 0;

    var extraPops = 0;
    for (final peer in peers) {
      final index = _balloons.indexWhere(
        (balloon) => balloon.id == peer.id && !balloon.isPopped,
      );
      if (index < 0) continue;
      _balloons[index] = _balloons[index].pop();

      // Each physically popped balloon is worth one pop in the spawner,
      // TJ run lifecycle and level objective. Only the player's initial
      // contact counts as a tap, so accuracy/streak is not artificially
      // multiplied by the chain's automatic secondary pops.
      widget.spawner.registerPop(widget.gameState);
      widget.engine.runLifecycle.report(PopEvent(points: 1));
      extraPops++;

      final x = _lastSize.width * (0.5 + peer.xOffset * 0.5);
      widget.engine.juice.spawnScoreBurst(
        x: x,
        y: peer.y,
        value: 1,
        isPerfect: false,
      );
      // Keep auxiliary effects lightweight on lower-end Android devices.
      _particles.addAll(_burstParticles(x, peer.y).take(5));
      _shockwaves.add(
        PopShockwave(x: x, y: peer.y, age: 0, life: 0.28),
      );
    }

    if (extraPops > 0) {
      widget.gameState.log(
        'SKYWARD RIBBON CHAIN group=${tapped.ribbonGroupId} '
        'pops=${1 + extraPops} extra=$extraPops',
        type: DebugEventType.system,
      );
    }
    return extraPops;
  }

  void _handleTap(TapDownDetails details) {
    // Manual and legacy QA taps cannot alter a controlled benchmark workload.
    if (widget.benchmarkSession != null) return;
    _sceneRepaint?.invalidate();
    _applyGameplayTap(details);
  }

  /// Private entry point for the explicitly configured benchmark controller.
  /// Only an opted-in, live benchmark may tap inside its logical step.
  void _handleBenchmarkTapAt(Offset localPosition) {
    final session = widget.benchmarkSession;
    if (session == null ||
        session.autoTapMode == null ||
        session.isDisposed ||
        session.clock.isStopped ||
        _benchmarkActiveStep == null ||
        !mounted) {
      return;
    }
    _applyGameplayTap(TapDownDetails(
      localPosition: localPosition,
      globalPosition: localPosition,
    ));
  }

  void _applyGameplayTap(TapDownDetails details) {
    if (_showIntro) return;
    if (_isGameplayFrozenByLifecycle) return;
    if (_isRunEnded || !_canCountMisses) return;

    final prevStreak = widget.engine.runLifecycle.getSnapshot().streak;
    final missesBefore = _controller.missCount;
    final popsBefore = widget.spawner.totalPops;
    final activeBefore = _balloons.where((b) => !b.isPopped).length;
    final p = details.localPosition;

    if (_tapTraceLoggingEnabled) {
      widget.gameState.log(
        'TAP DOWN '
        'x=${p.dx.toStringAsFixed(1)} '
        'y=${p.dy.toStringAsFixed(1)} '
        'world=${widget.spawner.currentWorld} '
        'active=$activeBefore/${_balloons.length} '
        'particles=${_particles.length} '
        'shock=${_shockwaves.length} '
        'score=${widget.engine.juice.scoreBursts.length} '
        'audio=${AudioPlayerService.muted ? 'muted' : 'on'}',
        type: DebugEventType.perf,
      );
    }

    widget.engine.input.registerTap();
    final poppedBalloon = TapHandler.handleTap(
      details: details,
      lastSize: _lastSize,
      balloons: _balloons,
      gameState: widget.gameState,
      spawner: widget.spawner,
      controller: _controller,
      surge: _surge,
      balloonRadius: balloonRadius,
      hitForgiveness: widget.benchmarkSession == null
          ? _effectiveHitForgiveness
          : hitForgiveness,
    );

    final missesAfter = _controller.missCount;

    if (missesAfter > missesBefore) {
      _skywardRun?.recordMiss();
      _missPopups.add(
        MissPopup(
          x: p.dx,
          y: p.dy,
          age: 0,
          life: 0.42,
          label: 'MISS',
          color: const Color(0xFFFF6B6B),
        ),
      );

      for (final b in _balloons) {
        if (b.isPopped) continue;

        final bx = (_lastSize.width / 2) + b.xOffset * _lastSize.width * 0.5;
        final by = b.y;

        final dx = p.dx - bx;
        final dy = p.dy - by;
        final dist = sqrt(dx * dx + dy * dy);

        if (dist < balloonRadius + 32 && dist > balloonRadius) {
          final nearMissBurst = _burstParticles(p.dx, p.dy);

          _particles.addAll(
            nearMissBurst
                .map((p) => PopParticle(
                      x: p.x,
                      y: p.y,
                      vx: p.vx * 0.55,
                      vy: p.vy * 0.55,
                      age: p.age,
                      life: 0.24,
                      color: const Color(0xFFEAF7FF),
                    ))
                .toList(),
          );

          _particles.addAll(
            nearMissBurst.take(6).map((p) => PopParticle(
                  x: p.x,
                  y: p.y,
                  vx: p.vx * 0.28,
                  vy: p.vy * 0.28,
                  age: p.age,
                  life: 0.14,
                  color: Colors.white,
                )),
          );

          break;
        }
      }

      if (!_reviveProtectionActive) {
        widget.engine.runLifecycle.report(
          const MissEvent(),
        );

        if (_isRunEnded) {
          _syncQaRunEvidence();
        }
      }

      _trimVisualEffects();

      if (_tapTraceLoggingEnabled) {
        widget.gameState.log(
          'TAP RESULT miss '
          'missDelta=${missesAfter - missesBefore} '
          'popsDelta=${widget.spawner.totalPops - popsBefore} '
          'activeBefore=$activeBefore '
          'activeAfter=${_balloons.where((b) => !b.isPopped).length} '
          'particles=${_particles.length} '
          'shock=${_shockwaves.length} '
          'score=${widget.engine.juice.scoreBursts.length}',
          type: DebugEventType.perf,
        );
      }

      return;
    }

    final leadCaught = poppedBalloon?.type == BalloonType.lead;
    final earnedPoints = leadCaught ? 5 : 1;
    if (leadCaught) {
      widget.gameState.log(
        'SKYWARD LEAD CAUGHT id=${poppedBalloon!.id} bonus=$earnedPoints',
        type: DebugEventType.system,
      );
    }
    widget.engine.runLifecycle.report(PopEvent(points: earnedPoints));
    final chainExtraPops = _popLinkedRibbonPeers(poppedBalloon);

    final shouldPlayPopSound =
        !_skipPopAudioDuringLagForgiveness || _lagForgivenessTicks == 0;

    if (widget.benchmarkSession == null && shouldPlayPopSound) {
      AudioPlayerService.playPop();
    }

    widget.engine.juice.spawnScoreBurst(
      x: p.dx,
      y: p.dy,
      value: earnedPoints,
      isPerfect: _controller.lastTapPerfect,
    );

    final popBurst = _burstParticles(p.dx, p.dy);
    _particles.addAll(
      popBurst.take(_controller.timingLockActive ? 6 : 10),
    );

    if (_controller.timingLockActive) {
      final timingBurst = _burstParticles(p.dx, p.dy);

      _particles.addAll(
        timingBurst.take(3).map((p) => PopParticle(
              x: p.x,
              y: p.y,
              vx: p.vx * 0.42,
              vy: p.vy * 0.42,
              age: p.age,
              life: 0.22,
              color: const Color(0xFF7EEBFF),
            )),
      );
    }

    _shockwaves.add(
      PopShockwave(
        x: p.dx,
        y: p.dy,
        age: 0,
        life: _controller.timingLockActive ? 0.34 : 0.35,
      ),
    );

    _trimVisualEffects();

    if (_tapTraceLoggingEnabled) {
      widget.gameState.log(
        'TAP RESULT hit '
        'perfect=${_controller.lastTapPerfect} '
        'timing=${_controller.timingLockActive} '
        'popsDelta=${widget.spawner.totalPops - popsBefore} '
        'activeBefore=$activeBefore '
        'activeAfter=${_balloons.where((b) => !b.isPopped).length} '
        'particles=${_particles.length} '
        'shock=${_shockwaves.length} '
        'score=${widget.engine.juice.scoreBursts.length}',
        type: DebugEventType.perf,
      );
    }

    _popShake = _controller.lastTapPerfect
        ? (_controller.timingLockActive ? 4.0 : 3.0)
        : (_controller.timingLockActive ? 3.0 : 2.0);

    final nextStreak = widget.engine.runLifecycle.getSnapshot().streak;
    final prevMilestone = _milestoneForStreak(prevStreak);
    final nextMilestone = _milestoneForStreak(nextStreak);

    if (widget.benchmarkSession == null && nextMilestone > prevMilestone) {
      AudioPlayerService.playStreakMilestone(nextMilestone);
    }

    // A linked pair counts two physical pops and one actual player tap.
    // Ribbon objectives require at least one SECONDARY pop in the same
    // group, preventing an isolated ribbon or normal tap from earning a chain.
    if (_skywardRun != null && widget.spawner.totalPops > popsBefore) {
      _skywardRun!.recordPop(
        balloonsPopped: 1 + chainExtraPops,
        leadCaught: leadCaught,
        triggeredChain: chainExtraPops > 0,
      );
      if (_levelUsesAllHazards && (leadCaught || chainExtraPops > 0)) {
        final run = _skywardRun!;
        widget.gameState.log(
          'SKYWARD LEADSTORM OBJECTIVE '
          'pops=${run.popped}/${run.level.popsRequired} '
          'lead=${run.leadCatches}/${run.level.leadCatchesRequired} '
          'chains=${run.chainReactions}/${run.level.chainReactionsRequired} '
          'windPhase=${_windController.phase.name}',
          type: DebugEventType.system,
        );
      }
      if (_skywardRun!.isComplete) {
        widget.engine.runLifecycle.endRun(EndReason.victory);
        _syncQaRunEvidence();
        if (_skywardRun!.level.unlocksCarnival) {
          final run = _skywardRun!;
          widget.gameState.log(
            'SKYWARD CARNIVAL GATE OPENED '
            'pops=${run.popped} lead=${run.leadCatches} '
            'chains=${run.chainReactions} escapes=${run.escaped} '
            'stars=${run.stars}',
            type: DebugEventType.system,
          );
        }
        widget.onSkywardCompleted?.call(_skywardRun!);
      }
    }
  }

  void _exitSkyward() {
    if (!_isSkyward) return;
    if (!_isRunEnded) {
      widget.engine.runLifecycle.endRun(EndReason.playerQuit);
      _syncQaRunEvidence();
    }
    widget.onSkywardExit?.call();
  }

  void _returnToMainMenu() {
    // Endless results have already finalized their reward and leaderboard.
    // Leaving must not end or credit the same run a second time.
    if (_isSkyward || !_isRunEnded) return;
    _ticker.stop();
    widget.onMainMenu();
  }

  void _handleLongPress() {
    if (!_debugReportEnabled) return;
    if (_showIntro) return;
    _releaseMotion?.breakInterval();
    setState(() => _showHud = !_showHud);
    widget.onRequestDebug();
  }

  void _replay() {
    // Benchmark replay must create a fresh session; never reuse a stopped clock.
    if (widget.benchmarkSession != null) return;
    _sceneRepaint?.invalidate();
    _leadController.reset();
    _windController.reset();
    _ribbonController.reset();
    if (_skywardRun != null) {
      _skywardRun = SkywardLevelRun(_skywardRun!.level);
    }
    _balloons.clear();
    _particles.clear();
    _shockwaves.clear();
    _missPopups.clear();
    _canCountMisses = false;

    _leaderboardSubmitted = false;
    _rewardCreditedEndTime = null;
    _leaderboardPlacement = null;

    _isLifecyclePaused = false;
    _showLifecyclePauseOverlay = false;
    _resumeGraceUntil = null;

    if (!_ticker.isActive) {
      _ticker.start();
    }

    _controller.reset();
    widget.spawner.resetForNewRun();
    _surge.reset();

    widget.gameState.clearLogs();
    widget.gameState.resetRunEvidence();
    if (QaClockEpochFlags.enabled) {
      // Replays in the same app session must not inherit old clock epochs.
      final frameProbe = QaFrameRequestBinding.active;
      if (frameProbe != null) {
        frameProbe.stats.reset();
        frameProbe.handoff.reset();
        unawaited(frameProbe.handoff.samplePhase('runStart'));
      }
    }

    _previousShieldState = false;
    _perfHitchCount = 0;
    _perfTraceClock = 0.0;
    _lastTime = Duration.zero;

    widget.engine.difficulty.reset();
    widget.engine.runLifecycle.startRun(
      runId: DateTime.now().millisecondsSinceEpoch.toString(),
    );

    setState(() {});
  }

  Future<void> _revive() async {
    if (widget.spawner.benchmarkSeed != null) return;
    final summary = widget.engine.runLifecycle.latestSummary;
    if (summary == null || summary.endReason == EndReason.victory) return;

    final success = await widget.engine.wallet.spendCoins(_reviveCost);
    if (!success) return;

    widget.gameState.recordRevive(
      missesBeforeReset: summary.misses,
      escapesBeforeReset: summary.escapes,
      world: widget.spawner.currentWorld,
      pops: widget.spawner.totalPops,
      runSeconds:
          widget.spawner.engineElapsedSeconds,
    );

    // Keep the original leaderboard submission. A revive must not submit
    // the same logical run twice. Clear only the displayed placement so it
    // is not presented beside later cumulative stats.
    _leaderboardPlacement = null;

    _dangerMode = false;
    _dangerPulseT = 0.0;
    _controller.clearDangerTelemetryForRevive();

    _releaseMotion?.breakInterval();
    widget.engine.runLifecycle.revive();
    _syncQaRunEvidence();

    _reviveProtectionActive = true;
    _reviveProtectionTimer?.cancel();
    _reviveProtectionTimer = Timer(
      const Duration(milliseconds: 1250),
      () {
        if (!mounted) return;
        setState(() {
          _reviveProtectionActive = false;
        });
      },
    );

    _reviveFlashActive = true;
    AudioPlayerService.playStreakMilestone(1);

    Future.delayed(
      const Duration(milliseconds: 500),
      () {
        if (!mounted) return;
        setState(() {
          _reviveFlashActive = false;
        });
      },
    );

    setState(() {});
  }

  @override
  void dispose() {
    widget.benchmarkSession?.clock.stop();
    widget.benchmarkSession?.frameOwnership.freeze();
    if (_qaFlutterTimings != null) {
      WidgetsBinding.instance.removeTimingsCallback(_onFlutterTimings);
    }
    _nativeLifecycleChannel.setMethodCallHandler(null);
    unawaited(QaAndroidWindowFrames.stop());
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    WidgetsBinding.instance.removeObserver(this);
    _shieldFlashTimer?.cancel();
    _reviveProtectionTimer?.cancel();
    _walletPulse.dispose();
    _surge.dispose();
    _ticker.dispose();
    _sceneRepaint?.dispose();
    super.dispose();
  }

  Widget _buildLifecyclePauseOverlay() {
    final shouldShowPausedOverlay =
        _isLifecyclePaused && _showLifecyclePauseOverlay;

    if (_showIntro ||
        _isRunEnded ||
        (!shouldShowPausedOverlay && _resumeGraceUntil == null)) {
      return const SizedBox.shrink();
    }

    final paused = shouldShowPausedOverlay;
    final seconds = _resumeSecondsRemaining();

    return Positioned.fill(
      child: IgnorePointer(
        child: Container(
          color: Colors.black.withOpacity(0.48),
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 20),
              decoration: BoxDecoration(
                color: const Color(0xEE08121C),
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                  color: const Color(0x6600D8FF),
                  width: 1.4,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.45),
                    blurRadius: 24,
                    offset: const Offset(0, 12),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    paused ? 'PAUSED' : 'GET READY',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w900,
                      fontSize: 24,
                      letterSpacing: 1.4,
                      shadows: [
                        Shadow(
                          color: Color(0xFF00D8FF),
                          blurRadius: 14,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    paused
                        ? 'Game paused while app is inactive'
                        : 'Resuming in $seconds',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final uiStats = widget.gameState.qaUiBuildStats;
    final scaffoldStart = uiStats?.begin(QaUiBuildStage.gameScaffold);
    try {
    final summary = widget.engine.runLifecycle.latestSummary;

    return Scaffold(
      body: LayoutBuilder(
        builder: (context, constraints) {
          final layoutStart = uiStats?.begin(QaUiBuildStage.gameLayout);
          try {
          _lastSize = constraints.biggest;

          final currentWorld = widget.spawner.currentWorld;
          final nextWorld = currentWorld + 1;
          _sceneRepaint?.recordBuild(
            eligible: _scenePaintOnlyEligible,
            world: currentWorld,
            streak: widget.engine.runLifecycle.getSnapshot().streak,
            wallet: widget.engine.wallet.balance,
            muted: widget.engine.isMuted,
          );

          final bgColor = _surge.showNextWorldColor
              ? _backgroundForWorld(nextWorld)
              : _backgroundForWorld(currentWorld);

          return Stack(
            children: [
              IgnorePointer(child: Container(color: bgColor)),
              if (_dangerMode)
                Positioned.fill(
                  child: IgnorePointer(
                    child: Container(
                      color: Colors.black.withOpacity(0.32),
                    ),
                  ),
                ),
              if (_dangerMode)
                Positioned.fill(
                  child: IgnorePointer(
                    child: Builder(
                      builder: (_) {
                        final primaryBeat =
                            pow((sin(_dangerPulseT).clamp(0.0, 1.0)), 2).toDouble();
                        final secondaryBeat =
                            pow((sin(_dangerPulseT * 2.0 + 0.55).clamp(0.0, 1.0)), 4)
                                .toDouble();
                        final beat = (primaryBeat * 0.72) + (secondaryBeat * 0.28);

                        return Container(
                          decoration: BoxDecoration(
                            gradient: RadialGradient(
                              radius: 1.02,
                              colors: [
                                Colors.transparent,
                                const Color(0x55B71C1C).withOpacity(
                                  0.18 + (beat * 0.18),
                                ),
                                const Color(0xFFFF3D3D).withOpacity(
                                  0.42 + (beat * 0.30),
                                ),
                              ],
                              stops: const [0.52, 0.82, 1.0],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              if (_showShieldFlash)
                IgnorePointer(
                  child: Container(
                    color: Colors.amber.withOpacity(0.25),
                  ),
                ),
              GameCanvas(
                currentWorld: currentWorld,
                nextWorld: nextWorld,
                backgroundColor: Colors.transparent,
                pulseColor: _backgroundForWorld(nextWorld),
                surge: _surge,
                balloons: _balloons,
                sceneRepaint: _sceneRepaint,
                particles: _particles,
                scoreBursts: widget.engine.juice.scoreBursts,
                shockwaves: _shockwaves,
                missPopups: _missPopups,
                popShake: _popShake,
                gameState: widget.gameState,
                balloonArtwork: widget.benchmarkSession?.balloonArtwork ??
                    QaBenchmarkBalloonArtwork.control,
                sceneIsolation: widget.benchmarkSession?.sceneIsolation ??
                    QaBenchmarkSceneIsolation.control,
                scoreArtworkCache: widget.benchmarkSession?.scoreArtworkCache,
                onTapDown: _handleTap,
                onLongPress: _handleLongPress,
                showHud: _showHud,
                fps: _fps,
                speedMultiplier:
                    widget.spawner.combinedSpeedMultiplier,
                recentAccuracy: _controller.accuracy01,
                runAccuracy: widget.engine.runLifecycle.getSnapshot().accuracy01,
                recentMisses: _controller.missCount,
                streak: widget.engine.runLifecycle.getSnapshot().streak,
              ),
              _buildLifecyclePauseOverlay(),
              if (_skywardRun != null)
                SkywardObjectiveHud(
                  run: _skywardRun!,
                  leadWarning: _levelUsesLead && _leadController.warningSoon,
                  windWarning: _levelUsesWind && _windController.warningSoon,
                  windGusting: _levelUsesWind && _windController.isGusting,
                  windDirection: _windController.direction,
                  onExit: _exitSkyward,
                ),
              if (_showIntro)
                CarnivalIntroOverlay(
                  onComplete: () {
                    setState(() {
                      _showIntro = false;
                    });
                  },
                ),
              if (_isSkyward && _isRunEnded && _skywardRun != null)
                SkywardResultOverlay(
                  run: _skywardRun!,
                  onReplay: _replay,
                  onMap: _exitSkyward,
                  // The debug HUD is otherwise covered by the end overlay.
                  // Reuse its existing copy/share controls without resetting
                  // the finished Skyward run or changing Endless behavior.
                  onDebugReport: _debugReportEnabled
                      ? widget.onRequestDebug
                      : null,
                  onNext: _skywardRun!.isComplete &&
                          !_skywardRun!.level.unlocksCarnival
                      ? widget.onSkywardNext
                      : null,
                ),
              if (widget.benchmarkSession == null &&
                  !_isSkyward && _isRunEnded && summary != null)
                RunEndOverlay(
                  state: RunEndState.fromSummary(summary),
                  onReplay: _replay,
                  onMainMenu: _returnToMainMenu,
                  onRevive: summary.endReason == EndReason.victory ? null : _revive,
                  placement: _leaderboardPlacement,
                  onViewLeaderboard: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => LeaderboardScreen(engine: widget.engine),
                      ),
                    );
                  },
                  engine: widget.engine,
                ),
              if (widget.benchmarkSession != null && _isRunEnded)
                Positioned.fill(
                  child: ColoredBox(
                    color: const Color(0xE6000000),
                    child: Center(
                      child: Material(
                        color: Colors.transparent,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text(
                              'QA BENCHMARK ENDED',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 24,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              summary?.endReason.name ?? 'ended',
                              style: const TextStyle(color: Colors.white70),
                            ),
                            const SizedBox(height: 20),
                            ElevatedButton(
                              key: const ValueKey('qa-benchmark-finish'),
                              onPressed: _returnToMainMenu,
                              child: const Text('FINISH BENCHMARK'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              if (_reviveFlashActive)
                Positioned.fill(
                  child: IgnorePointer(
                    child: Container(
                      color: Colors.white.withOpacity(0.18),
                    ),
                  ),
                ),
              if ((!_isSkyward || !_isRunEnded) && _debugReportEnabled)
                Positioned(
                  top: 44,
                  left: 16,
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacity(0.35),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: Colors.white.withOpacity(0.10),
                      ),
                    ),
                    child: IconButton(
                      icon: Icon(
                        _showHud ? Icons.bug_report : Icons.bug_report_outlined,
                        color: _showHud ? Colors.amberAccent : Colors.white,
                      ),
                      tooltip: _showHud ? 'Hide debug HUD' : 'Show debug HUD',
                      onPressed: _handleLongPress,
                    ),
                  ),
                ),
              if (widget.benchmarkSession == null &&
                  (!_isSkyward || !_isRunEnded) &&
                  _showHud && (kDebugMode || kEnableQaAutoTap))
                Positioned(
                  top: 104,
                  left: 16,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildDebugHudChip(
                        label: 'AUTO: ${widget.gameState.autoTapEnabled ? 'ON' : 'OFF'}',
                        onTap: _toggleAutoTap,
                        active: widget.gameState.autoTapEnabled,
                      ),
                      const SizedBox(width: 8),
                      _buildDebugHudChip(
                        label: 'MODE: ${widget.gameState.autoTapModeLabel}',
                        onTap: _cycleAutoTapMode,
                        active: widget.gameState.autoTapEnabled,
                      ),
                    ],
                  ),
                ),
              if (!_isSkyward || !_isRunEnded)
                Positioned(
                top: 44,
                right: 16,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.35),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: Colors.white.withOpacity(0.10),
                        ),
                      ),
                      child: IconButton(
                        icon: Icon(
                          widget.benchmarkSession != null || widget.engine.isMuted
                              ? Icons.volume_off
                              : Icons.volume_up,
                          color: Colors.white,
                        ),
                        // Benchmark audio is fixed silent; do not expose a
                        // control that can modify the global player service.
                        tooltip: widget.benchmarkSession != null
                            ? 'Benchmark audio disabled'
                            : null,
                        onPressed: widget.benchmarkSession != null
                            ? null
                            : () async {
                                final muted = await widget.engine.toggleMute();
                                AudioPlayerService.setMuted(muted);
                                if (!mounted) return;
                                setState(() {});
                              },
                      ),
                    ),
                    const SizedBox(width: 8),
                    ScaleTransition(
                      scale: _walletScale,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.35),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: Colors.white.withOpacity(0.10),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.monetization_on,
                              color: Colors.amber,
                              size: 18,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '${widget.engine.wallet.balance}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w800,
                                fontSize: 15,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
          } finally {
            if (layoutStart != null) {
              uiStats!.end(QaUiBuildStage.gameLayout, layoutStart);
            }
          }
        },
      ),
    );
    } finally {
      if (scaffoldStart != null) {
        uiStats!.end(QaUiBuildStage.gameScaffold, scaffoldStart);
      }
    }
  }

  Color _backgroundForWorld(int world) {
    switch (world) {
      case 2:
        return const Color(0xFF2B6CB0);
      case 3:
        return const Color(0xFF5A2BC0);
      case 4:
        return const Color(0xFF0B1220);
      default:
        return const Color(0xFF6EC6FF);
    }
  }
}
