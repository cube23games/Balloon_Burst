import 'dart:async';
import 'dart:convert';
import 'dart:ui' show FrameTiming;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../debug/qa_benchmark_flags.dart';
import '../debug/qa_benchmark_frame_ownership.dart';
import '../debug/flutter_frame_timing_stats.dart';
import '../debug/frame_phase_slow_stats.dart';
import '../debug/frame_gap_stats.dart';
import '../debug/release_motion_stats.dart';
import '../debug/debug_log.dart';
import '../debug/qa_density_workload.dart';
import '../game/balloon_painter.dart';
import '../game/game_state.dart';

enum QaGraphicsProbeMode {
  idle('Static — no recurring requests'),
  scheduled('Static — continuous frame requests'),
  animated('Animated — one moving circle');

  const QaGraphicsProbeMode(this.label);
  final String label;
}

/// Independent fixed-memory timing collector. A callback observation is
/// not evidence of raster submission or physical display presentation.
class QaGraphicsProbeEvidence {
  final ownership = QaBenchmarkFrameOwnership(
      identity: QaBenchmarkFrameIdentity.engineFrameNumber);
  final timings = FlutterFrameTimingStats();
  final phases = FramePhaseSlowStats();
  final gaps = FrameGapStats();
  int callbacks = 0;
  int nonIncreasingTimestamps = 0;
  int? _firstUs;
  int? _lastUs;

  void observe(int timestampUs, int engineFrameNumber) {
    if (ownership.isSealed) return;
    callbacks++;
    ownership.registerFrame(engineFrameNumber);
    final previous = _lastUs;
    if (previous != null && timestampUs <= previous) {
      nonIncreasingTimestamps++;
      return;
    }
    _firstUs ??= timestampUs;
    _lastUs = timestampUs;
    if (previous != null) {
      gaps.record(rawDeltaSeconds: (timestampUs - previous) / 1e6,
          runSeconds: (timestampUs - _firstUs!) / 1e6);
    }
  }

  void accept(FrameTiming timing) {
    if (!ownership.acceptTiming(timing.frameNumber)) return;
    final before = phases.samples;
    phases.record(timing);
    if (phases.samples != before) {
      timings.record(
        buildDuration: timing.buildDuration,
        rasterDuration: timing.rasterDuration,
        vsyncOverhead: timing.vsyncOverhead,
        totalSpan: timing.totalSpan,
      );
    }
  }

  Map<String, Object?> get report => Map.unmodifiable({
    'callbackCount': callbacks,
    'nonIncreasingTimestamps': nonIncreasingTimestamps,
    'callbackSpanMicros':
        _firstUs == null ? 0 : _lastUs! - _firstUs!,
    'callbackGaps': gaps.reportFields,
    'frameOwnership': ownership.reportFields,
    'ownedTimingSampleCount': timings.samples,
    'invalidPhaseOrderCount': phases.invalidPhaseOrder,
    'ownedFlutterFrameTiming': timings.reportFields,
    'ownedFramePhaseSlow': phases.reportFields,
  });
}

/// No GameScreen, TJEngine, gameplay, audio, or storage dependencies.
/// Uses an opaque route and a plain scene, with the menu timer suspended
/// by its launcher. Start only after the operator sees the setup screen.
class QaGraphicsProbeScreen extends StatefulWidget {
  const QaGraphicsProbeScreen({super.key});

  static const duration = Duration(seconds: 10);
  static const drain = Duration(milliseconds: 1500);

  @override
  State<QaGraphicsProbeScreen> createState() => _QaGraphicsProbeScreenState();
}

class _QaGraphicsProbeScreenState extends State<QaGraphicsProbeScreen>
    with WidgetsBindingObserver {
  QaGraphicsProbeMode _mode = QaGraphicsProbeMode.idle;
  final _evidence = QaGraphicsProbeEvidence();
  final _wall = Stopwatch();
  Timer? _stopTimer;
  Timer? _drainTimer;
  int? _callbackId;
  bool _started = false;
  bool _measuring = false;
  bool _listening = false;
  bool _closing = false;
  bool _nativeLaunching = false;
  bool _densityOpen = false;
  bool _architectureOpen = false;
  bool _cadenceOpen = false;
  int? _firstFrameUs;
  double _position = 0;
  Map<String, Object?>? _displayStart;
  String? _reportJson;

  @override
  void initState() {
    super.initState();
    if (!QaBenchmarkFlags.enabled) return;
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  Map<String, Object?> _display() {
    final view = View.of(context);
    final display = view.display;
    return {
      'displayId': display.id,
      'reportedRefreshHz': display.refreshRate,
      'devicePixelRatio': view.devicePixelRatio,
      'physicalWidth': view.physicalSize.width,
      'physicalHeight': view.physicalSize.height,
      'displayWidth': display.size.width,
      'displayHeight': display.size.height,
    };
  }

  Future<void> _launchNative() async {
    if (!QaBenchmarkFlags.enabled || _started || _closing || _nativeLaunching ||
        ModalRoute.of(context)?.isCurrent != true ||
        ModalRoute.of(context)?.animation?.status != AnimationStatus.completed) {
      return;
    }
    setState(() => _nativeLaunching = true);
    try {
      await const MethodChannel('com.cube23.balloonburst/lifecycle')
          .invokeMethod<bool>('launchQaNativeGraphics', jsonEncode({
        'commitSha': const String.fromEnvironment('TJ45O_BUILD_COMMIT'),
        'ciRunId': const String.fromEnvironment('TJ45O_BUILD_RUN_ID'),
        'ciRunNumber': const String.fromEnvironment('TJ45O_BUILD_RUN_NUMBER'),
        'ciRunAttempt': const String.fromEnvironment('TJ45O_BUILD_RUN_ATTEMPT'),
        'buildVariant': const String.fromEnvironment('TJ45O_BUILD_VARIANT'),
        'requestedRenderBackend': QaBenchmarkFlags.requestedRenderBackend,
      }));
    } catch (_) {
      if (mounted && !_closing) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Native graphics probe unavailable')));
      }
    } finally {
      if (mounted && !_closing) setState(() => _nativeLaunching = false);
    }
  }

  void _openDensity({bool architecture = false, bool cadence = false}) {
    if (!QaBenchmarkFlags.enabled || _started || _closing || _nativeLaunching ||
        ModalRoute.of(context)?.isCurrent != true ||
        ModalRoute.of(context)?.animation?.status != AnimationStatus.completed) {
      return;
    }
    setState(() {
      _densityOpen = true;
      _architectureOpen = architecture;
      _cadenceOpen = cadence;
    });
  }

  void _start() {
    if (!QaBenchmarkFlags.enabled || _started || _closing || _nativeLaunching ||
        ModalRoute.of(context)?.isCurrent != true ||
        ModalRoute.of(context)?.animation?.status != AnimationStatus.completed) {
      return;
    }
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    _displayStart = _display();
    _started = true;
    _measuring = true;
    WidgetsBinding.instance.addTimingsCallback(_onTimings);
    _listening = true;
    // Start scene replaces the setup UI. The first callback is registered
    // before this frame is built; idle requests no subsequent probe frame.
    setState(() {});
    _schedule();
  }

  void _schedule() {
    if (!_measuring || _closing || _callbackId != null) return;
    _callbackId = SchedulerBinding.instance.scheduleFrameCallback(_onFrame);
  }

  void _onFrame(Duration _) {
    _callbackId = null;
    if (!_measuring || _closing || !mounted) return;
    final scheduler = SchedulerBinding.instance;
    final timestampUs = scheduler.currentSystemFrameTimeStamp.inMicroseconds;
    if (_firstFrameUs == null) {
      _firstFrameUs = timestampUs;
      _wall.start();
      _stopTimer = Timer(QaGraphicsProbeScreen.duration,
          () => _stop('durationReached'));
    }
    _evidence.observe(timestampUs,
        scheduler.platformDispatcher.frameData.frameNumber);
    if (_mode == QaGraphicsProbeMode.animated) {
      final seconds = (timestampUs - _firstFrameUs!) / 1e6;
      setState(() => _position = (seconds % 2) / 2);
    }
    if (_mode != QaGraphicsProbeMode.idle) _schedule();
  }

  void _onTimings(List<FrameTiming> timings) {
    for (final timing in timings) {
      _evidence.accept(timing);
    }
  }

  void _cancelRequests() {
    final id = _callbackId;
    if (id != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(id);
      _callbackId = null;
    }
    _stopTimer?.cancel();
    _stopTimer = null;
    _measuring = false;
    _wall.stop();
  }

  void _removeTimingListener() {
    if (!_listening) return;
    WidgetsBinding.instance.removeTimingsCallback(_onTimings);
    _listening = false;
  }

  void _stop(String reason) {
    if (!_measuring || !mounted || _closing) return;
    _cancelRequests();
    _evidence.ownership.seal();
    final endDisplay = _display();
    final wallUs = _wall.elapsedMicroseconds;
    // No report or drain overlay is painted during receipt collection.
    _drainTimer = Timer(QaGraphicsProbeScreen.drain, () async {
      if (!mounted || _closing) return;
      _evidence.ownership.freeze();
      _removeTimingListener();
      // Inspect after measurement and receipt freeze, never on a frame callback.
      Map<String, Object?> surface = const {'observedSurface': 'unverified'};
      try {
        final snapshot = await const MethodChannel('com.cube23.balloonburst/lifecycle')
            .invokeMapMethod<String, Object?>('getQaRenderSurface')
            .timeout(const Duration(seconds: 2));
        if (snapshot != null) surface = snapshot;
      } catch (_) {
        // Missing platform channel or unavailable view is not runtime evidence.
      }
      if (!mounted || _closing) return;
      final json = const JsonEncoder.withIndent('  ').convert({
        'schemaVersion': 1,
        'reportType': 'independentGraphicsProbe',
        'mode': _mode.name,
        'captureReason': reason,
        'requestedDurationMilliseconds':
            QaGraphicsProbeScreen.duration.inMilliseconds,
        'wallElapsedMicros': wallUs,
        'configuredDrainMilliseconds':
            QaGraphicsProbeScreen.drain.inMilliseconds,
        'displayStart': _displayStart,
        'displayEnd': endDisplay,
        'renderBackend': 'unverified',
        'requestedRenderSurface': QaBenchmarkFlags.requestedRenderSurface,
        'renderSurfaceObservation': surface,
        'requestedRenderBackend': QaBenchmarkFlags.requestedRenderBackend,
        'buildIdentifiers': {
          'commitSha': const String.fromEnvironment('TJ45O_BUILD_COMMIT'),
          'ciRunId': const String.fromEnvironment('TJ45O_BUILD_RUN_ID'),
          'ciRunNumber': const String.fromEnvironment('TJ45O_BUILD_RUN_NUMBER'),
          'ciRunAttempt': const String.fromEnvironment('TJ45O_BUILD_RUN_ATTEMPT'),
          'buildVariant': const String.fromEnvironment('TJ45O_BUILD_VARIANT'),
        },
        'evidence': _evidence.report,
      });
      setState(() => _reportJson = json);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _measuring) {
      _stop('lifecycleInterrupted');
    }
  }

  void _close() {
    if (_closing) return;
    _closing = true;
    _cancelRequests();
    _drainTimer?.cancel();
    _evidence.ownership.freeze();
    _removeTimingListener();
  }

  @override
  void dispose() {
    _close();
    if (QaBenchmarkFlags.enabled) {
      WidgetsBinding.instance.removeObserver(this);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!QaBenchmarkFlags.enabled) {
      return Scaffold(
        body: Center(child: TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('QA graphics probe disabled — RETURN'),
        )),
      );
    }
    if (_densityOpen) return QaBalloonDensityLab(
        architecture: _architectureOpen,
        cadence: _cadenceOpen,
        onReturn: () => setState(() => _densityOpen = false));
    final json = _reportJson;
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _close();
      },
      child: json != null
          ? Scaffold(
              appBar: AppBar(title: const Text('QA GRAPHICS REPORT')),
              body: SafeArea(child: Column(children: [
                Expanded(child: SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: SelectableText(json,
                      key: const ValueKey('qa-graphics-report-json')),
                )),
                Wrap(spacing: 12, children: [
                  ElevatedButton(
                    onPressed: () async {
                      try {
                        await Clipboard.setData(ClipboardData(text: json));
                        if (mounted && !_closing) {
                          ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Report copied')));
                        }
                      } catch (_) {
                        // Selectable report remains available if copying fails.
                      }
                    },
                    child: const Text('COPY JSON'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('RETURN TO MENU'),
                  ),
                ]),
              ])),
            )
          : _started
              ? ColoredBox(
                  key: const ValueKey('qa-graphics-active'),
                  color: const Color(0xFF102238),
                  child: _mode == QaGraphicsProbeMode.animated
                      ? CustomPaint(
                          key: const ValueKey('qa-graphics-circle'),
                          painter: _CirclePainter(_position),
                          child: const SizedBox.expand(),
                        )
                      : const SizedBox.expand(),
                )
              : Scaffold(
                  appBar: AppBar(title: const Text('QA GRAPHICS PROBE')),
                  body: SafeArea(child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      const Text('Independent graphics baseline. No gameplay. '
                          'Each run measures 10 seconds, then collects late timings. '
                          'Use Android Back to cancel.'),
                      const SizedBox(height: 16),
                      DropdownButton<QaGraphicsProbeMode>(
                        key: const ValueKey('qa-graphics-mode'),
                        isExpanded: true,
                        value: _mode,
                        items: [
                          for (final mode in QaGraphicsProbeMode.values)
                            DropdownMenuItem(value: mode, child: Text(mode.label)),
                        ],
                        onChanged: (value) {
                          if (value != null) setState(() => _mode = value);
                        },
                      ),
                      ElevatedButton(
                        key: const ValueKey('qa-graphics-start'),
                        onPressed: _nativeLaunching ? null : _start,
                        child: const Text('START 10-SECOND PROBE'),
                      ),
                      ElevatedButton(
                        key: const ValueKey('qa-density-open'),
                        onPressed: _nativeLaunching ? null : () => _openDensity(),
                        child: const Text('OPEN BALLOON DENSITY LAB'),
                      ),
                      ElevatedButton(
                        key: const ValueKey('qa-architecture-open'),
                        onPressed: _nativeLaunching ? null :
                            () => _openDensity(architecture: true),
                        child: const Text('OPEN REPAINT ARCHITECTURE LAB'),
                      ),
                      ElevatedButton(
                        key: const ValueKey('qa-cadence-open'),
                        onPressed: _nativeLaunching ? null :
                            () => _openDensity(cadence: true),
                        child: const Text('OPEN FRAME CADENCE LAB'),
                      ),
                      ElevatedButton(
                        key: const ValueKey('qa-native-graphics-start'),
                        onPressed: _nativeLaunching ? null : _launchNative,
                        child: const Text('OPEN NATIVE ANDROID PROBE'),
                      ),
                    ],
                  )),
                ),
    );
  }
}

class _CirclePainter extends CustomPainter {
  final double position;
  const _CirclePainter(this.position);

  @override
  void paint(Canvas canvas, Size size) {
    final travel = (size.width - 48).clamp(0.0, double.infinity).toDouble();
    canvas.drawCircle(Offset(24 + travel * position, size.height / 2),
        18, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(covariant _CirclePainter oldDelegate) =>
      position != oldDelegate.position;
}


/// Automatic density/overlap suite embedded in the already isolated graphics
/// route. No nested route, gameplay, storage, audio or shared debug log.
/// B20c uses rebuild only; B20d compares paths; B20e balances density order.
/// Warmup and receipt drain are excluded from measured callback intervals.
class QaBalloonDensityLab extends StatefulWidget {
  const QaBalloonDensityLab({super.key, required this.onReturn,
      this.architecture = false, this.cadence = false})
      : assert(!architecture || !cadence);
  final VoidCallback onReturn;
  final bool architecture;
  final bool cadence;

  static const warmup = Duration(seconds: 2);
  static const duration = Duration(seconds: 10);
  static const drain = Duration(milliseconds: 1500);

  @override
  State<QaBalloonDensityLab> createState() => _QaBalloonDensityLabState();
}

class _QaBalloonDensityLabState extends State<QaBalloonDensityLab>
    with WidgetsBindingObserver {
  late final _sequence = widget.cadence
      ? QaCadencePhasePlan.sequence
      : widget.architecture
          ? QaDensityArchitecturePhase.sequence
          : QaDensityWorkload.sequence.map((w) =>
              QaDensityArchitecturePhase(w, QaDensityRenderPath.rebuild)).toList();
  bool get _extended => widget.architecture || widget.cadence;
  static int _nextCadenceSession = 0;
  late final int _cadenceSession = ++_nextCadenceSession;
  bool _nativeRequested = false;
  String _nativeStartStatus = 'notRequested';

  // Only boundaries cross the platform channel; never request native frames.
  Future<void> _startNativeCadence() async {
    _nativeRequested = true;
    try {
      _nativeStartStatus = await _labChannel.invokeMethod<String>(
          'startQaCadenceWindow', _cadenceSession)
          .timeout(const Duration(seconds: 2)) ?? 'unavailable';
    } catch (_) {
      _nativeStartStatus = 'unavailable';
    }
  }

  Future<void> _markNativeCadence(bool open) async {
    if (!_nativeRequested || _nativeStartStatus != 'enabled') return;
    try {
      await _labChannel.invokeMethod<bool>('markQaCadenceWindow', {
        'session': _cadenceSession, 'phase': _index, 'open': open,
      }).timeout(const Duration(seconds: 2));
    } catch (_) {
      // Missing or rejected marks remain visible as absent native windows.
    }
  }

  Future<Map<String, Object?>> _finishNativeCadence() async {
    if (!_nativeRequested) return const {'status': 'notRequested'};
    _nativeRequested = false;
    try {
      return await _labChannel.invokeMapMethod<String, Object?>(
          'finishQaCadenceWindow', _cadenceSession)
          .timeout(const Duration(seconds: 2)) ?? const {'status': 'unavailable'};
    } catch (_) {
      // Ordered cancellation also covers an unacknowledged finish.
      unawaited(_cancelNativeSession());
      return const {'status': 'unavailable'};
    }
  }

  Future<void> _cancelNativeSession() async {
    try {
      await _labChannel.invokeMethod<void>('cancelQaCadenceWindow',
          _cadenceSession).timeout(const Duration(seconds: 2));
    } catch (_) {}
  }

  void _cancelNativeCadence() {
    if (!_nativeRequested) return;
    _nativeRequested = false;
    unawaited(_cancelNativeSession());
  }
  final _motion = ValueNotifier<double>(0);
  bool _arming = false;
  bool _armingCancelled = false;
  bool _screenAwakeRequested = false;
  bool _screenAwakeConfirmed = false;
  int _sceneBuilds = 0;
  int _artworkPaints = 0;
  int _transformBuilds = 0;

  void _recordArtworkPaint() {
    if (_measuring) _artworkPaints++;
  }

  void _recordTransformBuild() {
    if (_measuring) _transformBuilds++;
  }

  static const _labChannel =
      MethodChannel('com.cube23.balloonburst/lifecycle');

  Future<bool> _keepScreenAwake(bool enabled) async {
    try {
      return await _labChannel.invokeMethod<bool>(
          'setQaLabKeepScreenOn', enabled).timeout(const Duration(seconds: 2))
          == true;
    } catch (_) {
      return false;
    }
  }

  void _releaseScreenAwake() {
    if (!_screenAwakeRequested) return;
    _screenAwakeRequested = false;
    unawaited(_keepScreenAwake(false));
  }
  final _results = <Map<String, Object?>>[];
  final _gameState = GameState(debugLog: DebugLog.isolated())
    ..framesSinceStart = 90;
  QaGraphicsProbeEvidence? _evidence;
  ReleaseMotionStats? _paired;
  final _wall = Stopwatch();
  Timer? _timer;
  int? _callbackId;
  int? _originUs;
  int _index = 0;
  double _seconds = 0;
  bool _running = false;
  bool _collect = false;
  bool _measuring = false;
  bool _draining = false;
  bool _listening = false;
  bool _finishing = false;
  bool _disposed = false;
  String? _report;
  Map<String, Object?>? _displayStart;

  @override
  void initState() {
    super.initState();
    if (QaBenchmarkFlags.enabled) {
      WidgetsBinding.instance.addObserver(this);
    }
  }

  Map<String, Object?> _display() {
    final view = View.of(context);
    return {
      'displayId': view.display.id,
      'reportedRefreshHz': view.display.refreshRate,
      'devicePixelRatio': view.devicePixelRatio,
      'physicalWidth': view.physicalSize.width,
      'physicalHeight': view.physicalSize.height,
    };
  }

  Future<void> _start() async {
    if (_arming || !QaBenchmarkFlags.enabled || _running || _finishing || _disposed ||
        _report != null || ModalRoute.of(context)?.isCurrent != true ||
        ModalRoute.of(context)?.animation?.status != AnimationStatus.completed) {
      return;
    }
    final state = WidgetsBinding.instance.lifecycleState;
    if (state != null && state != AppLifecycleState.resumed) return;
    final size = MediaQuery.sizeOf(context);
    if (size.width < QaDensityWorkload.minimumSize.width ||
        size.height < QaDensityWorkload.minimumSize.height) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Viewport too small for density lab')));
      return;
    }
    if (_extended) {
      setState(() {
        _arming = true;
        _armingCancelled = false;
      });
      _screenAwakeRequested = true;
      final awake = await _keepScreenAwake(true);
      if (mounted && !_disposed && !_armingCancelled && widget.cadence) {
        await _startNativeCadence();
      }
      // Disposal/interruption releases the request in channel order. Do not
      // send a second late release that could affect a newly opened lab.
      if (!mounted || _disposed) return;
      _arming = false;
      if (_armingCancelled) {
        setState(() {});
        return;
      }
      _screenAwakeConfirmed = awake;
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle != null && lifecycle != AppLifecycleState.resumed ||
          ModalRoute.of(context)?.isCurrent != true) {
        _releaseScreenAwake();
        _cancelNativeCadence();
        setState(() {});
        return;
      }
    }
    _displayStart = _display();
    _running = true;
    _beginPhase();
  }

  void _beginPhase() {
    if (!_running || _disposed) return;
    _evidence = QaGraphicsProbeEvidence();
    _paired = ReleaseMotionStats();
    _wall.reset();
    _originUs = null;
    _seconds = 0;
    _motion.value = 0;
    _sceneBuilds = _artworkPaints = _transformBuilds = 0;
    _collect = false;
    _measuring = false;
    _draining = false;
    setState(() {});
    _timer = Timer(QaBalloonDensityLab.warmup, () {
      if (!_running || _disposed) return;
      _collect = true;
      // In a cadence investigation, a missing callback is evidence.
      // Do not leave the phone awake indefinitely awaiting measurement.
      if (widget.cadence) {
        _timer = Timer(const Duration(seconds: 5), () {
          if (!_measuring) _interrupt('noMeasurementCallback');
        });
      }
    });
    _schedule();
  }

  void _schedule() {
    if (!_running || _draining || _disposed || _callbackId != null) return;
    _callbackId = SchedulerBinding.instance.scheduleFrameCallback(_onFrame);
  }

  void _onFrame(Duration _) {
    _callbackId = null;
    if (!_running || _draining || _disposed || !mounted) return;
    final scheduler = SchedulerBinding.instance;
    final stamp = scheduler.currentSystemFrameTimeStamp.inMicroseconds;
    _originUs ??= stamp;
    if (_collect && !_measuring) {
      if (widget.cadence) _timer?.cancel();
      _measuring = true;
      if (widget.cadence) unawaited(_markNativeCadence(true));
      _wall.start();
      WidgetsBinding.instance.addTimingsCallback(_onTimings);
      _listening = true;
      _timer = Timer(QaBalloonDensityLab.duration, _endMeasurement);
    }
    if (_measuring) {
      _paired!.observe(stamp);
      _evidence!.observe(stamp,
          scheduler.platformDispatcher.frameData.frameNumber);
    }
    final seconds = (stamp - _originUs!) / 1e6;
    if (_sequence[_index].path == QaDensityRenderPath.rebuild) {
      setState(() => _seconds = seconds);
    } else {
      _motion.value = seconds;
    }
    _schedule();
  }

  void _onTimings(List<FrameTiming> timings) {
    final evidence = _evidence;
    if (evidence == null) return;
    for (final timing in timings) {
      evidence.accept(timing);
    }
  }

  void _cancelRequests() {
    final id = _callbackId;
    if (id != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(id);
      _callbackId = null;
    }
    _timer?.cancel();
    _timer = null;
    _wall.stop();
    _measuring = false;
  }

  void _removeListener() {
    if (!_listening) return;
    WidgetsBinding.instance.removeTimingsCallback(_onTimings);
    _listening = false;
  }

  void _endMeasurement() {
    if (!_running || _disposed || _draining) return;
    if (widget.cadence && _measuring) unawaited(_markNativeCadence(false));
    _cancelRequests();
    _draining = true;
    _evidence!.ownership.seal();
    // Freeze the last visible scene; no inter-phase UI or frame requests.
    _timer = Timer(QaBalloonDensityLab.drain, () {
      if (!_running || _disposed) return;
      _savePhase('durationReached');
      _index++;
      if (_index == _sequence.length) {
        unawaited(_finish('complete'));
      } else {
        _beginPhase();
      }
    });
  }

  void _savePhase(String reason) {
    final evidence = _evidence!;
    final paired = _paired!;
    evidence.ownership.freeze();
    _removeListener();
    final phase = _sequence[_index];
    final workload = phase.workload;
    _results.add({
      'sequenceIndex': _index,
      'workload': workload.label,
      'balloonCount': workload.count,
      'overlapping': workload.overlapping,
      'centerPitchLogicalPx': workload.pitch,
      if (widget.cadence) ...{
        'blockIndex': _index ~/ 3,
        'positionInBlock': _index % 3,
      },
      if (_extended) ...{
        'renderPath': phase.path.name,
        'measuredSceneBuilds': _sceneBuilds,
        'measuredArtworkPaints': _artworkPaints,
        'measuredTransformBuilds': _transformBuilds,
      },
      'captureReason': reason,
      'wallElapsedMicros': _wall.elapsedMicroseconds,
      'pairedCallbackIntervals': {
        'pairs': paired.pairs,
        'invalidPairs': paired.invalidPairs,
        'pairedWallElapsedUs': paired.wallElapsedUs,
        'hitchThresholdUs': ReleaseMotionStats.hitchUs,
        'wallHitches': paired.wallOnly + paired.both,
        'engineHitches': paired.engineOnly + paired.both,
        'wallOnly': paired.wallOnly,
        'engineOnly': paired.engineOnly,
        'both': paired.both,
        'neither': paired.neither,
        'wallAtMost16700': paired.wallAtMost16700,
        'wallOver16700To33333': paired.wallOver16700To33333,
        'wallOver33333To50000': paired.wallOver33333To50000,
        'wallOver50000': paired.wallOver50000,
        'worstWallUs': paired.worstWallUs,
        'worstEngineUs': paired.worstEngineUs,
      },
      'evidence': evidence.report,
    });
    _evidence = null;
    _paired = null;
  }

  void _interrupt(String reason) {
    if (!_running || _disposed || _finishing) return;
    if (widget.cadence && _measuring) unawaited(_markNativeCadence(false));
    _cancelRequests();
    if (_evidence != null) _savePhase(reason);
    unawaited(_finish(reason));
  }

  Future<void> _finish(String reason) async {
    _running = false;
    _finishing = true;
    _releaseScreenAwake();
    _cancelRequests();
    _removeListener();
    final displayEnd = _display();
    final nativeCadence = widget.cadence ? await _finishNativeCadence() : null;
    if (!mounted || _disposed) return;
    Map<String, Object?> surface = const {'observedSurface': 'unverified'};
    try {
      final result = await const MethodChannel('com.cube23.balloonburst/lifecycle')
          .invokeMapMethod<String, Object?>('getQaRenderSurface')
          .timeout(const Duration(seconds: 2));
      if (result != null) surface = result;
    } catch (_) {}
    if (!mounted || _disposed) return;
    final json = const JsonEncoder.withIndent('  ').convert({
      'schemaVersion': 1,
      'reportType': widget.cadence ? 'balloonFrameCadenceLab'
          : widget.architecture
              ? 'balloonRepaintArchitectureLab' : 'balloonDensityOverlapLab',
      'captureReason': reason,
      'plannedPhases': _sequence.length,
      'recordedPhases': _results.length,
      'warmupMilliseconds': QaBalloonDensityLab.warmup.inMilliseconds,
      'measurementMilliseconds': QaBalloonDensityLab.duration.inMilliseconds,
      'drainMilliseconds': QaBalloonDensityLab.drain.inMilliseconds,
      'scope': 'independent graphics route; callbacks and owned Flutter timings, not physical presentation',
      'artwork': 'BalloonPainter control, standard balloons, world 1, streak 0',
      'motion': 'shared vertical triangular translation',
      'speedLogicalPxPerSecond': QaDensityWorkload.speed,
      'amplitudeLogicalPx': QaDensityWorkload.amplitude,
      'renderPath': widget.cadence ? 'painterSignal in every phase'
          : widget.architecture
              ? 'per-phase rebuild, painterSignal or retainedTransform'
              : 'continuous widget rebuild and repaint in every phase',
      if (widget.cadence) ...{
        'screenAwakeConfirmedAtStart': _screenAwakeConfirmed,
        'blockOrder': QaCadencePhasePlan.blocks,
        'nativeWindowStartStatus': _nativeStartStatus,
        'nativeWindowEvidence': nativeCadence,
        'nativeTimingScope': 'host Window FrameMetrics intended-vsync intervals '
            'bounded by native receipt of phase marks; not Flutter frame '
            'identity or physical presentation. No native frame requests.',
      },
      if (widget.architecture) ...{
        'screenAwakeConfirmedAtStart': _screenAwakeConfirmed,
        'retainedArtworkScope': 'fixed group in RepaintBoundary; transform-only updates, static danger strip; raster cache not guaranteed',
        'visualCaveat': 'fractional translation may differ from per-frame highlight rounding',
      },
      'displayStart': _displayStart,
      'displayEnd': displayEnd,
      'requestedRenderSurface': QaBenchmarkFlags.requestedRenderSurface,
      'requestedRenderBackend': QaBenchmarkFlags.requestedRenderBackend,
      'renderSurfaceObservation': surface,
      'renderBackend': 'unverified',
      'buildIdentifiers': {
        'commitSha': const String.fromEnvironment('TJ45O_BUILD_COMMIT'),
        'ciRunId': const String.fromEnvironment('TJ45O_BUILD_RUN_ID'),
        'ciRunNumber': const String.fromEnvironment('TJ45O_BUILD_RUN_NUMBER'),
        'ciRunAttempt': const String.fromEnvironment('TJ45O_BUILD_RUN_ATTEMPT'),
        'buildVariant': const String.fromEnvironment('TJ45O_BUILD_VARIANT'),
      },
      'phases': _results,
    });
    setState(() => _report = json);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _cancelArming();
      _interrupt('lifecycleInterrupted');
    }
  }

  void _cancelArming() {
    if (!_arming) return;
    _armingCancelled = true;
    _releaseScreenAwake();
    _cancelNativeCadence();
  }

  @override
  void didChangeMetrics() {
    _cancelArming();
    _interrupt('displayMetricsChanged');
  }

  @override
  void dispose() {
    _disposed = true;
    _arming = false;
    _running = false;
    _releaseScreenAwake();
    _cancelNativeCadence();
    _cancelRequests();
    _evidence?.ownership.freeze();
    _removeListener();
    _motion.dispose();
    if (QaBenchmarkFlags.enabled) {
      WidgetsBinding.instance.removeObserver(this);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!QaBenchmarkFlags.enabled) {
      return Scaffold(body: Center(child: TextButton(
        onPressed: widget.onReturn,
        child: const Text('QA density lab disabled — RETURN'),
      )));
    }
    final report = _report;
    if (report != null) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.cadence ? 'FRAME CADENCE REPORT'
            : widget.architecture
                ? 'REPAINT ARCHITECTURE REPORT' : 'BALLOON DENSITY REPORT')),
        body: SafeArea(child: Column(children: [
          Expanded(child: SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: SelectableText(report,
                key: const ValueKey('qa-density-report-json')),
          )),
          Wrap(spacing: 12, children: [
            ElevatedButton(
              onPressed: () async {
                try {
                  await Clipboard.setData(ClipboardData(text: report));
                  if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Report copied')));
                } catch (_) {}
              },
              child: const Text('COPY JSON'),
            ),
            TextButton(onPressed: widget.onReturn,
                child: const Text('RETURN TO GRAPHICS PROBE')),
          ]),
        ])),
      );
    }
    if (_running || _finishing) {
      final index = _index.clamp(0, _sequence.length - 1).toInt();
      final phase = _sequence[index];
      if (_measuring) _sceneBuilds++;
      return ColoredBox(
        key: const ValueKey('qa-density-active'),
        color: const Color(0xFF102238),
        child: KeyedSubtree(
          key: ValueKey(index),
          child: phase.path == QaDensityRenderPath.retainedTransform
              ? QaRetainedDensityScene(
                  workload: phase.workload, motion: _motion,
                  gameState: _gameState, onArtworkPaint: _recordArtworkPaint,
                  onTransformBuild: _recordTransformBuild)
              : RepaintBoundary(child: CustomPaint(
                  isComplex: true,
                  willChange: true,
                  painter: _DensityPainter(phase.workload, _seconds, _gameState,
                      motion: phase.path == QaDensityRenderPath.painterSignal
                          ? _motion : null,
                      onPaint: _recordArtworkPaint),
                  child: const SizedBox.expand(),
                )),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: Text(widget.cadence ? 'FRAME CADENCE LAB'
          : widget.architecture
              ? 'REPAINT ARCHITECTURE LAB' : 'BALLOON DENSITY LAB')),
      body: SafeArea(child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (widget.cadence)
            const Text('18 automatic phases: empty, one and six separated '
                'balloons in all six orders. Same painter signal in every phase. '
                '2s warmup, 10s measurement, 1.5s drain. Keep foreground; no taps.')
          else if (widget.architecture)
            const Text('24 automatic phases: empty, one, six separated and six grouped; '
                'rebuild, direct painter signal and retained transform, then reverse. '
                '2s warmup, 10s measurement, 1.5s drain. Keep foreground; no taps.')
          else const Text('16 automatic phases: 0, 1, 3, 6 and 12 balloons; '
              'separated and overlapping, followed by reverse order. '
              'Each phase warms up for 2 seconds, measures 10 seconds, '
              'then drains late timings for 1.5 seconds. No taps needed. '
              'Keep the app in the foreground. Android Back cancels.'),
          const SizedBox(height: 16),
          ElevatedButton(
            key: const ValueKey('qa-density-start'),
            onPressed: _arming ? null : _start,
            child: Text(widget.cadence ? 'START AUTOMATIC CADENCE LAB'
                : widget.architecture
                    ? 'START AUTOMATIC ARCHITECTURE LAB' : 'START AUTOMATIC DENSITY LAB'),
          ),
          TextButton(onPressed: widget.onReturn,
              child: const Text('RETURN TO GRAPHICS PROBE')),
        ],
      )),
    );
  }
}

class _DensityPainter extends CustomPainter {
  final QaDensityWorkload workload;
  final double seconds;
  final GameState gameState;
  final ValueListenable<double>? motion;
  final VoidCallback? onPaint;
  _DensityPainter(this.workload, this.seconds, this.gameState,
      {this.motion, this.onPaint}) : super(repaint: motion);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    // Actual production artwork; no streak glow or special QA painter mode.
    onPaint?.call();
    BalloonPainter(workload.balloons(size, motion?.value ?? seconds), gameState, 1,
        streak: 0).paint(canvas, size);
  }

  @override
  bool shouldRepaint(covariant _DensityPainter oldDelegate) => true;
}


/// Retains the *group* artwork, not one image per balloon. The same
/// production painter is used at t=0; the common danger strip is separately
/// painted in place. No raster-cache hit or physical presentation is assumed.
class QaRetainedDensityScene extends StatelessWidget {
  const QaRetainedDensityScene({super.key, required this.workload,
      required this.motion, required this.gameState, required this.onArtworkPaint,
      required this.onTransformBuild});
  final QaDensityWorkload workload;
  final ValueListenable<double> motion;
  final GameState gameState;
  final VoidCallback onArtworkPaint;
  final VoidCallback onTransformBuild;

  @override
  Widget build(BuildContext context) => ClipRect(child: Stack(
    fit: StackFit.expand,
    children: [
      RepaintBoundary(child: CustomPaint(
        painter: BalloonPainter(const [], gameState, 1, streak: 0),
      )),
      ValueListenableBuilder<double>(
        valueListenable: motion,
        child: RepaintBoundary(child: CustomPaint(
          isComplex: true,
          willChange: false,
          painter: _RetainedDensityPainter(workload, gameState, onArtworkPaint),
          child: const SizedBox.expand(),
        )),
        builder: (_, seconds, artwork) {
          onTransformBuild();
          return Transform.translate(
            offset: Offset(0, QaDensityWorkload.translation(seconds) -
                QaDensityWorkload.translation(0)),
            child: artwork,
          );
        },
      ),
    ],
  ));
}

class _RetainedDensityPainter extends CustomPainter {
  final QaDensityWorkload workload;
  final GameState gameState;
  final VoidCallback onPaint;
  const _RetainedDensityPainter(this.workload, this.gameState, this.onPaint);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    onPaint();
    canvas.save();
    // Six-balloon geometry at the minimum supported viewport never enters
    // the bottom 40px strip, even with knots/strings and full travel.
    canvas.clipRect(Rect.fromLTWH(0, 0, size.width, size.height - 40));
    BalloonPainter(workload.balloons(size, 0), gameState, 1,
        streak: 0).paint(canvas, size);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _RetainedDensityPainter oldDelegate) =>
      oldDelegate.workload != workload || oldDelegate.gameState != gameState;
}
