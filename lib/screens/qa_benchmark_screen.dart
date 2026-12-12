import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../debug/auto_tap/auto_tap_controller.dart';
import '../debug/qa_benchmark_flags.dart';
import '../debug/qa_benchmark_frame_ownership.dart';
import '../debug/qa_benchmark_session.dart';
import '../tj_engine/engine/run/models/run_state.dart';
import 'game_screen.dart';

/// Dedicated QA route. It owns its session and never accepts player state.
/// Only launch from a non-gameplay screen: GameScreen owns platform-wide
/// lifecycle and diagnostic hooks for the lifetime of its mounted widget.
class QaBenchmarkScreen extends StatefulWidget {
  final AutoTapMode? autoTapMode;
  final QaBenchmarkBalloonArtwork balloonArtwork;
  final QaBenchmarkSceneIsolation sceneIsolation;
  final QaBenchmarkScoreRenderer scoreRenderer;
  /// Null retains the existing open-ended, manually captured workload.
  final int? targetSteps;

  /// Opt-in during staged integration. The menu will enable this after
  /// the drain lifecycle and report behavior have passed regression tests.
  final bool enableTimingDrain;

  /// Fixed for this route and passed to its newly allocated session.
  /// Keep legacy callers unchanged until the QA menu explicitly opts in.
  final QaBenchmarkFrameIdentity frameIdentity;

  static const Duration timingDrainDuration = Duration(milliseconds: 1500);

  const QaBenchmarkScreen({
    super.key,
    this.autoTapMode,
    this.balloonArtwork = QaBenchmarkBalloonArtwork.control,
    this.sceneIsolation = QaBenchmarkSceneIsolation.control,
    this.scoreRenderer = QaBenchmarkScoreRenderer.original,
    this.targetSteps,
    this.enableTimingDrain = false,
    this.frameIdentity = QaBenchmarkFrameIdentity.schedulerTimestamp,
  });

  @override
  State<QaBenchmarkScreen> createState() => _QaBenchmarkScreenState();
}

class _QaBenchmarkScreenState extends State<QaBenchmarkScreen> {
  QaBenchmarkSession? _session;
  String? _unavailableReason;
  bool _closing = false;
  String? _reportJson;
  bool _copyingReport = false;
  Timer? _drainTimer;

  @override
  void initState() {
    super.initState();
    _openSession();
  }

  Future<void> _openSession() async {
    if (!QaBenchmarkFlags.enabled) {
      _unavailableReason = 'QA benchmark is disabled in this build.';
      return;
    }
    if (widget.autoTapMode != null && !kDebugMode && !kEnableQaAutoTap) {
      _unavailableReason = 'Controlled input is disabled in this build.';
      return;
    }

    try {
      final session = await QaBenchmarkSession.create(
        autoTapMode: widget.autoTapMode,
        balloonArtwork: widget.balloonArtwork,
        sceneIsolation: widget.sceneIsolation,
        scoreRenderer: widget.scoreRenderer,
        targetSteps: widget.targetSteps,
        frameIdentity: widget.frameIdentity,
      );
      // Back navigation or parent removal can win the async creation race.
      // Never mount gameplay or leak a session after that point.
      if (!mounted || _closing) {
        session.dispose();
        return;
      }
      setState(() => _session = session);
    } catch (_) {
      if (!mounted || _closing) return;
      setState(() {
        _unavailableReason = 'Unable to initialize the QA benchmark.';
      });
    }
  }

  @override
  void didUpdateWidget(covariant QaBenchmarkScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.autoTapMode != widget.autoTapMode ||
        oldWidget.balloonArtwork != widget.balloonArtwork ||
        oldWidget.sceneIsolation != widget.sceneIsolation ||
        oldWidget.scoreRenderer != widget.scoreRenderer ||
        oldWidget.targetSteps != widget.targetSteps ||
        oldWidget.enableTimingDrain != widget.enableTimingDrain ||
        oldWidget.frameIdentity != widget.frameIdentity) {
      throw StateError('Benchmark configuration requires a new route');
    }
  }

  void _beginClosing() {
    _closing = true;
    _drainTimer?.cancel();
    _drainTimer = null;
    // Stop immediately, rather than during the outgoing route animation.
    _session?.clock.stop();
    _session?.frameOwnership.freeze();
  }

  void _finish() {
    if (_closing || ModalRoute.of(context)?.isCurrent != true) return;
    _beginClosing();
    Navigator.of(context).pop();
  }

  void _captureReport() {
    final session = _session;
    if (!mounted || _closing || session == null || session.isDisposed ||
        _reportJson != null || _drainTimer != null ||
        ModalRoute.of(context)?.isCurrent != true) return;

    // Stop first. Capture before unmounting the gameplay/diagnostic owners.
    // An operator stop is not a natural game-over or successful benchmark.
    session.clock.stop();
    final ended = session.engine.runLifecycle.state == RunState.ended;
    // Natural terminal gameplay takes precedence if it coincides with the
    // target. Target completion is independent of the clock validity flag.
    final captureReason = ended
        ? 'terminalRun'
        : session.clock.targetReached ? 'targetReached' : 'operatorStopped';
    final report = <String, Object?>{
      ...session.captureEvidence(),
      'captureReason': captureReason,
    };
    // Capture legacy measurements at the original stop boundary. Never
    // re-read them after the drain: UI activity may change paint counters.
    session.frameOwnership.seal();
    if (!widget.enableTimingDrain) {
      session.frameOwnership.freeze();
      final json = const JsonEncoder.withIndent('  ').convert(report);
      setState(() => _reportJson = json);
      return;
    }

    // Keep GameScreen mounted so its existing timing callback can receive
    // outstanding owned frames. Use one fixed receipt window, with no
    // polling, extra simulation steps or completeness guarantee.
    setState(() {
      _drainTimer = Timer(QaBenchmarkScreen.timingDrainDuration, () {
        if (!mounted || _closing || !identical(_session, session) ||
            session.isDisposed || _reportJson != null) return;
        session.frameOwnership.freeze();
        final frozenReport = <String, Object?>{
          ...report,
          'diagnostics': <String, Object?>{
            ...report['diagnostics']! as Map<String, Object?>,
            if (session.frameOwnership.identity ==
                QaBenchmarkFrameIdentity.engineFrameNumber)
              'ownedFrameTiming': session.ownedFrameTimingReport,
            'frameOwnership': <String, Object?>{
              ...session.frameOwnership.reportFields,
              // Preserve the legacy timestamp report shape. Corrected
              // engine-ID reports explicitly declare their key domain.
              // Absence of this field in the legacy format is not proof
              // of engine-number ownership.
              if (session.frameOwnership.identity ==
                  QaBenchmarkFrameIdentity.engineFrameNumber)
                'identityPolicy': session.frameOwnership.identity.name,
              'receiptPolicy': 'fixedWindowAfterStop',
              'configuredDrainMilliseconds':
                  QaBenchmarkScreen.timingDrainDuration.inMilliseconds,
              'legacyTimingScope': 'receiptCutoffAtStop',
            },
          },
        };
        final json = const JsonEncoder.withIndent('  ').convert(frozenReport);
        setState(() {
          _drainTimer = null;
          _reportJson = json;
        });
      });
    });
  }

  void _onBenchmarkCompleted(QaBenchmarkSession session) {
    // The gameplay callback runs after synchronous frame processing.
    // Reject stale notifications, including an outgoing route's callback.
    if (!mounted || _closing || !identical(_session, session) ||
        session.isDisposed || session.clock.targetSteps == null ||
        !session.clock.isStopped) return;
    _captureReport();
  }

  Future<void> _copyReport() async {
    final json = _reportJson;
    if (_closing || _copyingReport || json == null) return;
    setState(() => _copyingReport = true);
    var copied = false;
    try {
      await Clipboard.setData(ClipboardData(text: json));
      copied = true;
    } catch (_) {
      // Keep the captured report available for selection or another attempt.
    } finally {
      if (mounted && !_closing) {
        setState(() => _copyingReport = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(copied
              ? 'Benchmark report copied'
              : 'Unable to copy report — select text or retry'),
        ));
      }
    }
  }

  Widget _buildReport(String json) => Scaffold(
        appBar: AppBar(
          title: const Text('QA BENCHMARK REPORT'),
        ),
        body: SafeArea(
          child: Column(
            children: [
              const Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  'Simulation stopped. Clock validity is not a performance verdict.',
                  textAlign: TextAlign.center,
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: SelectableText(
                    json,
                    key: const ValueKey('qa-benchmark-report-json'),
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(12),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    ElevatedButton(
                      key: const ValueKey('qa-benchmark-copy-report'),
                      onPressed: _copyingReport ? null : _copyReport,
                      child: const Text('COPY JSON'),
                    ),
                    ElevatedButton(
                      key: const ValueKey('qa-benchmark-report-finish'),
                      onPressed: _finish,
                      child: const Text('RETURN TO MENU'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );

  @override
  void dispose() {
    _beginClosing();
    // Flutter unmounts the gameplay subtree before disposing this owner.
    _session?.dispose();
    super.dispose();
  }

  Widget _buildGameplay(QaBenchmarkSession session) {
    final gameplay = GameScreen(
      engine: session.engine,
      gameState: session.gameState,
      spawner: session.spawner,
      benchmarkSession: session,
      onBenchmarkCompleted: () => _onBenchmarkCompleted(session),
      // Report capture does not open the ordinary debug HUD.
      onRequestDebug: () {},
      onMainMenu: _finish,
    );
    // Zero opacity skips child painting without stopping layout, tickers or
    // simulation. The separate QA report controls remain visible.
    if (QaBenchmarkFlags.enabled &&
        session.sceneIsolation == QaBenchmarkSceneIsolation.sceneSuppressed) {
      return Opacity(
        key: const ValueKey('qa-benchmark-scene-suppressed'),
        opacity: 0,
        child: gameplay,
      );
    }
    return gameplay;
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    final reason = _unavailableReason;
    final report = _reportJson;
    return PopScope<Object?>(
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) _beginClosing();
      },
      child: report != null
          ? _buildReport(report)
          : session != null
          ? Stack(
              fit: StackFit.expand,
              children: [
                _buildGameplay(session),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 8,
                  child: SafeArea(
                    top: false,
                    child: Center(
                      child: ElevatedButton(
                        key: const ValueKey('qa-benchmark-stop-report'),
                        onPressed: _drainTimer == null ? _captureReport : null,
                        child: const Text('STOP & REPORT'),
                      ),
                    ),
                  ),
                ),
                // Block gameplay and duplicate report actions during the
                // drain without removing the timing callback owner.
                if (_drainTimer != null)
                  const Positioned.fill(
                    child: AbsorbPointer(
                      child: ColoredBox(
                        color: Color(0xAA000000),
                        child: Center(
                          child: Material(
                            color: Colors.transparent,
                            child: Text(
                              'COLLECTING FRAME TIMINGS…',
                              key: ValueKey('qa-benchmark-timing-drain'),
                              textAlign: TextAlign.center,
                              style: TextStyle(color: Colors.white),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            )
          : Scaffold(
              appBar: AppBar(title: const Text('QA BENCHMARK')),
              body: Center(
                child: reason == null
                    ? const CircularProgressIndicator()
                    : Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(reason, textAlign: TextAlign.center),
                            const SizedBox(height: 16),
                            ElevatedButton(
                              onPressed: _finish,
                              child: const Text('RETURN'),
                            ),
                          ],
                        ),
                      ),
              ),
            ),
    );
  }
}
