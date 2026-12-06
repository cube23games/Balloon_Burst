import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../debug/auto_tap/auto_tap_controller.dart';
import '../debug/qa_benchmark_flags.dart';
import '../debug/qa_benchmark_session.dart';
import 'game_screen.dart';

/// Dedicated QA route. It owns its session and never accepts player state.
/// Only launch from a non-gameplay screen: GameScreen owns platform-wide
/// lifecycle and diagnostic hooks for the lifetime of its mounted widget.
class QaBenchmarkScreen extends StatefulWidget {
  final AutoTapMode? autoTapMode;

  const QaBenchmarkScreen({super.key, this.autoTapMode});

  @override
  State<QaBenchmarkScreen> createState() => _QaBenchmarkScreenState();
}

class _QaBenchmarkScreenState extends State<QaBenchmarkScreen> {
  QaBenchmarkSession? _session;
  String? _unavailableReason;
  bool _closing = false;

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
      final session =
          await QaBenchmarkSession.create(autoTapMode: widget.autoTapMode);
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
    if (oldWidget.autoTapMode != widget.autoTapMode) {
      throw StateError('Benchmark mode requires a new route');
    }
  }

  void _beginClosing() {
    _closing = true;
    // Stop immediately, rather than during the outgoing route animation.
    _session?.clock.stop();
  }

  void _finish() {
    if (_closing || ModalRoute.of(context)?.isCurrent != true) return;
    _beginClosing();
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _beginClosing();
    // Flutter unmounts the gameplay subtree before disposing this owner.
    _session?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    final reason = _unavailableReason;
    return PopScope<Object?>(
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) _beginClosing();
      },
      child: session != null
          ? GameScreen(
              engine: session.engine,
              gameState: session.gameState,
              spawner: session.spawner,
              benchmarkSession: session,
              // The benchmark report and debug entry are separate milestones.
              onRequestDebug: () {},
              onMainMenu: _finish,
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
