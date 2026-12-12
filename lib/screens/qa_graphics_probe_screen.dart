import 'dart:async';
import 'dart:convert';
import 'dart:ui' show FrameTiming;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../debug/qa_benchmark_flags.dart';
import '../debug/qa_benchmark_frame_ownership.dart';
import '../debug/flutter_frame_timing_stats.dart';
import '../debug/frame_phase_slow_stats.dart';
import '../debug/frame_gap_stats.dart';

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
