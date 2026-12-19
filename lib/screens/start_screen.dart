import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:balloon_burst/audio/audio_warmup.dart';
import 'package:balloon_burst/debug/qa_benchmark_flags.dart';
import 'package:balloon_burst/debug/qa_benchmark_clock.dart';
import 'package:balloon_burst/debug/qa_benchmark_frame_ownership.dart';
import 'package:balloon_burst/debug/auto_tap/auto_tap_controller.dart';
import 'package:balloon_burst/screens/qa_benchmark_screen.dart';
import 'package:balloon_burst/screens/qa_graphics_probe_screen.dart';
import 'package:balloon_burst/audio/audio_player.dart';
import 'package:balloon_burst/tj_engine/engine/tj_engine.dart';
import 'package:balloon_burst/screens/leaderboard_screen.dart';

enum _BenchmarkWorkload {
  passive(null, 'PASSIVE — No input'),
  clean(AutoTapMode.clean, 'CLEAN — Precise taps'),
  human(AutoTapMode.human, 'HUMAN — Seeded variation'),
  fail(AutoTapMode.fail, 'FAIL — Seeded imperfect input');

  const _BenchmarkWorkload(this.mode, this.label);
  final AutoTapMode? mode;
  final String label;
}

enum _BenchmarkDuration {
  openEnded(null, 'Manual stop'),
  tenSeconds(10, '10 logical seconds'),
  twentySeconds(20, '20 logical seconds'),
  thirtySeconds(30, '30 logical seconds'),
  sixtySeconds(60, '60 logical seconds');

  const _BenchmarkDuration(this.seconds, this.label);
  final int? seconds;
  final String label;

  int? get targetSteps {
    final value = seconds;
    return value == null ? null : value * QaBenchmarkClock.stepsPerSecond;
  }
}

class StartScreen extends StatefulWidget {
  final VoidCallback onStart;
  final VoidCallback onSkyward;
  final TJEngine engine;

  const StartScreen({
    super.key,
    required this.onStart,
    required this.onSkyward,
    required this.engine,
  });

  @override
  State<StartScreen> createState() => _StartScreenState();
}

class _StartScreenState extends State<StartScreen> {
  Timer? _tick;
  bool _showPurchaseFlash = false;
  bool _navigationBusy = false;
  bool _graphicsProbeOpen = false;

  @override
  void initState() {
    super.initState();

    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _graphicsProbeOpen) return;
      setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  bool _beginNavigation() {
    if (!mounted || _navigationBusy ||
        ModalRoute.of(context)?.isCurrent != true) return false;
    setState(() => _navigationBusy = true);
    return true;
  }

  void _endNavigation() {
    if (!mounted) return;
    setState(() => _navigationBusy = false);
  }

  Future<void> _handleStart() => _startOrdinaryGame(widget.onStart);

  Future<void> _handleSkyward() => _startOrdinaryGame(widget.onSkyward);

  Future<void> _startOrdinaryGame(VoidCallback start) async {
    if (!_beginNavigation()) return;
    try {
      await AudioWarmup.warmUp();
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      start();
    } finally {
      _endNavigation();
    }
  }

  Future<void> _handleBenchmark() async {
    if (!QaBenchmarkFlags.enabled || !_beginNavigation()) return;
    try {
      final navigator = Navigator.of(context);
      // Selection belongs to this dialog only. Canceling or reopening
      // never carries an earlier duration into a new benchmark.
      var duration = _BenchmarkDuration.openEnded;
      var artwork = QaBenchmarkBalloonArtwork.control;
      var scene = QaBenchmarkSceneIsolation.control;
      var scoreRenderer = QaBenchmarkScoreRenderer.original;
      final picker = DialogRoute<({
        _BenchmarkWorkload workload,
        _BenchmarkDuration duration,
        QaBenchmarkBalloonArtwork artwork,
        QaBenchmarkSceneIsolation scene,
        QaBenchmarkScoreRenderer scoreRenderer,
      })>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => SimpleDialog(
            title: const Text('QA benchmark workload'),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Balloon artwork (QA only)'),
                    DropdownButton<QaBenchmarkBalloonArtwork>(
                      key: const ValueKey('qa-benchmark-artwork'),
                      isExpanded: true,
                      value: artwork,
                      items: [
                        for (final option in QaBenchmarkBalloonArtwork.values)
                          DropdownMenuItem(
                            value: option,
                            child: Text(option.label),
                          ),
                      ],
                      onChanged: (value) {
                        if (value == null ||
                            ModalRoute.of(dialogContext)?.isCurrent != true) {
                          return;
                        }
                        setDialogState(() => artwork = value);
                      },
                    ),
                    const Text('Scene isolation (QA only)'),
                    DropdownButton<QaBenchmarkSceneIsolation>(
                      key: const ValueKey('qa-benchmark-scene'),
                      isExpanded: true,
                      value: scene,
                      items: [
                        for (final option in QaBenchmarkSceneIsolation.values)
                          DropdownMenuItem(
                            value: option,
                            child: Text(option.label),
                          ),
                      ],
                      onChanged: (value) {
                        if (value == null ||
                            ModalRoute.of(dialogContext)?.isCurrent != true) {
                          return;
                        }
                        setDialogState(() => scene = value);
                      },
                    ),
                    const Text('Score renderer (QA only)'),
                    DropdownButton<QaBenchmarkScoreRenderer>(
                      key: const ValueKey('qa-benchmark-score-renderer'),
                      isExpanded: true,
                      value: scoreRenderer,
                      items: [
                        for (final option in QaBenchmarkScoreRenderer.values)
                          DropdownMenuItem(
                            value: option,
                            child: Text(option.label),
                          ),
                      ],
                      onChanged: (value) {
                        if (value == null ||
                            ModalRoute.of(dialogContext)?.isCurrent != true) {
                          return;
                        }
                        setDialogState(() => scoreRenderer = value);
                      },
                    ),
                    const Text('Logical duration'),
                    DropdownButton<_BenchmarkDuration>(
                      key: const ValueKey('qa-benchmark-duration'),
                      isExpanded: true,
                      value: duration,
                      items: [
                        for (final option in _BenchmarkDuration.values)
                          DropdownMenuItem(
                            value: option,
                            child: Text(option.label),
                          ),
                      ],
                      onChanged: (value) {
                        if (value == null ||
                            ModalRoute.of(dialogContext)?.isCurrent != true) {
                          return;
                        }
                        setDialogState(() => duration = value);
                      },
                    ),
                    const Text(
                      'Bounded runs report automatically at the target '
                      'or earlier game termination.',
                    ),
                  ],
                ),
              ),
              for (final workload in _BenchmarkWorkload.values)
                SimpleDialogOption(
                  key: ValueKey('qa-benchmark-mode-${workload.name}'),
                  onPressed: workload.mode == null ||
                          kDebugMode || kEnableQaAutoTap
                      ? () {
                          if (ModalRoute.of(dialogContext)?.isCurrent != true) {
                            return;
                          }
                          Navigator.of(dialogContext).pop((
                            workload: workload,
                            duration: duration,
                            artwork: artwork,
                            scene: scene,
                            scoreRenderer: scoreRenderer,
                          ));
                        }
                      : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(workload.label),
                  ),
                ),
            ],
          ),
        ),
      );
      final selection = await navigator.push(picker);
      await picker.completed;
      if (selection == null || !mounted ||
          ModalRoute.of(context)?.isCurrent != true) return;
      final workload = selection.workload;
      if (workload.mode != null && !kDebugMode && !kEnableQaAutoTap) return;

      // Do not warm up shared player audio for an isolated QA run.
      final route = MaterialPageRoute<void>(
        builder: (_) => QaBenchmarkScreen(
          autoTapMode: workload.mode,
          targetSteps: selection.duration.targetSteps,
          balloonArtwork: selection.artwork,
          sceneIsolation: selection.scene,
          scoreRenderer: selection.scoreRenderer,
          enableTimingDrain: true,
          frameIdentity: QaBenchmarkFrameIdentity.engineFrameNumber,
        ),
      );
      await navigator.push(route);
      // The pop result arrives before the outgoing animation completes.
      // Keep the menu locked until the route has released its gameplay hooks.
      await route.completed;
    } finally {
      _endNavigation();
    }
  }

  Future<void> _handleGraphicsProbe() async {
    if (!QaBenchmarkFlags.enabled || !_beginNavigation()) return;
    _graphicsProbeOpen = true;
    try {
      final route = MaterialPageRoute<void>(
        builder: (_) => const QaGraphicsProbeScreen(),
      );
      await Navigator.of(context).push(route);
      await route.completed;
    } finally {
      _graphicsProbeOpen = false;
      _endNavigation();
    }
  }

  Future<void> _claimReward() async {
    final reward = await widget.engine.claimDailyRewardAndCredit(
      currentWorldLevel: 1,
    );

    if (reward != null) {
      setState(() {});
    }
  }

  Future<void> _purchaseShield() async {
    final success = await widget.engine.purchaseShield();
    if (!mounted) return;

    if (success) {
      setState(() {
        _showPurchaseFlash = true;
      });

      Future.delayed(const Duration(milliseconds: 400), () {
        if (!mounted) return;
        setState(() {
          _showPurchaseFlash = false;
        });
      });
    }
  }

  String _formatDuration(Duration d) {
    final hours = d.inHours;
    final minutes = d.inMinutes.remainder(60);
    final seconds = d.inSeconds.remainder(60);

    return '${hours.toString().padLeft(2, '0')}:'
        '${minutes.toString().padLeft(2, '0')}:'
        '${seconds.toString().padLeft(2, '0')}';
  }

  ButtonStyle _pillStyle({
    required bool enabled,
    bool primary = false,
    bool tertiary = false,
  }) {
    const primaryBg = Color(0xFF00D8FF);
    const primaryFg = Color(0xFF04121C);

    const baseBg = Color(0xFFF3F1FF);
    const baseFg = Color(0xFF5A4FCF);

    const tertiaryBg = Color(0xFF1A3146);
    const tertiaryFg = Color(0xFFE6F4FF);

    const disabledBg = Color(0xFFDCD7F5);
    const disabledFg = Color(0xFF7A74B8);

    return ElevatedButton.styleFrom(
      shape: const StadiumBorder(),
      padding: EdgeInsets.symmetric(
        horizontal: primary ? 28 : 20,
        vertical: primary ? 15 : 12,
      ),
      backgroundColor: !enabled
          ? disabledBg
          : primary
              ? primaryBg
              : tertiary
                  ? tertiaryBg
                  : baseBg,
      foregroundColor: !enabled
          ? disabledFg
          : primary
              ? primaryFg
              : tertiary
                  ? tertiaryFg
                  : baseFg,
      disabledBackgroundColor: disabledBg,
      disabledForegroundColor: disabledFg,
      elevation: enabled ? (primary ? 8 : tertiary ? 6 : 0) : 0,
      shadowColor: primary
          ? const Color(0xAA00D8FF)
          : tertiary
              ? const Color(0x884E7FA8)
              : const Color(0xAA5A4FCF),
    );
  }

  @override
  Widget build(BuildContext context) {
    final engine = widget.engine;

    final status = engine.dailyReward.getStatus(
      currentWorldLevel: 1,
    );

    final canAfford = engine.wallet.balance >= TJEngine.shieldCost;

    final shieldExists =
        engine.runLifecycle.isShieldActive ||
        engine.runLifecycle.isShieldArmedForNextRun;

    final shieldEnabled = canAfford && !shieldExists;

    String shieldLabel;
    String? helperText;

    if (shieldExists) {
      shieldLabel = '🛡 Shield Armed';
      helperText = 'Absorbs your first escape';
    } else if (canAfford) {
      shieldLabel = '🛡 Add Shield Protection (${TJEngine.shieldCost} Coins)';
      helperText = 'Absorbs your first escape';
    } else {
      shieldLabel = '🛡 Shield (${TJEngine.shieldCost} Coins)';
      helperText = 'Need more coins';
    }

    return Scaffold(
      backgroundColor: const Color(0xFF09111B),
      body: Stack(
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: const BoxDecoration(
                gradient: RadialGradient(
                  center: Alignment(0, -0.65),
                  radius: 1.15,
                  colors: [
                    Color(0xFF163654),
                    Color(0xFF0A1623),
                    Color(0xFF05080D),
                  ],
                ),
              ),
            ),
          ),
          SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                return SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: constraints.maxHeight - 40),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Container(
                              decoration: BoxDecoration(
                                color: Colors.black.withOpacity(0.28),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: Colors.white.withOpacity(0.10),
                                ),
                              ),
                              child: IconButton(
                                onPressed: () async {
                                  final muted = await engine.toggleMute();
                                  AudioPlayerService.setMuted(muted);
                                  if (!mounted) return;
                                  setState(() {});
                                },
                                icon: Icon(
                                  engine.isMuted ? Icons.volume_off : Icons.volume_up,
                                  color: Colors.white70,
                                ),
                              ),
                            ),
                            const Spacer(),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withOpacity(0.28),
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
                                    '${engine.wallet.balance}',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w800,
                                      fontSize: 15,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 34),
                        const Text(
                          'TAPJUNKIE GAMES',
                          style: TextStyle(
                            color: Colors.white60,
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 2.2,
                          ),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'BALLOON BURST',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 34,
                            fontWeight: FontWeight.w900,
                            color: Colors.white,
                            letterSpacing: 1.0,
                            shadows: [
                              Shadow(
                                color: Colors.black,
                                blurRadius: 10,
                                offset: Offset(0, 2),
                              ),
                              Shadow(
                                color: Color(0xFF00D8FF),
                                blurRadius: 22,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),
                        const Text(
                          'Tap fast. Stay sharp. Rise through the sky.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Colors.white70,
                            fontSize: 15,
                            height: 1.3,
                          ),
                        ),
                        const SizedBox(height: 26),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 16,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0D1A28).withOpacity(0.92),
                            borderRadius: BorderRadius.circular(22),
                            border: Border.all(
                              color: Colors.white.withOpacity(0.08),
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withOpacity(0.30),
                                blurRadius: 22,
                                offset: const Offset(0, 12),
                              ),
                            ],
                          ),
                          child: Column(
                            children: [
                              if (status.isAvailable)
                                ElevatedButton(
                                  style: _pillStyle(enabled: true),
                                  onPressed: _claimReward,
                                  child: Text(
                                    'Claim Daily Reward\n'
                                    '${status.computedReward.coins} Coins + '
                                    '${status.computedReward.bonusPoints} Bonus',
                                    textAlign: TextAlign.center,
                                  ),
                                )
                              else
                                Column(
                                  children: [
                                    const Text(
                                      'DAILY REWARD',
                                      style: TextStyle(
                                        color: Colors.white54,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: 1.4,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      _formatDuration(status.timeRemaining),
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 26,
                                        fontWeight: FontWeight.w900,
                                        letterSpacing: 1.0,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    const Text(
                                      'until your next reward',
                                      style: TextStyle(
                                        color: Colors.white60,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ],
                                ),
                              const SizedBox(height: 20),
                              AnimatedContainer(
                                duration: const Duration(milliseconds: 200),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  boxShadow: _showPurchaseFlash
                                      ? [
                                          BoxShadow(
                                            color: Colors.amber.withOpacity(0.55),
                                            blurRadius: 24,
                                            spreadRadius: 4,
                                          ),
                                        ]
                                      : [],
                                ),
                                child: ElevatedButton(
                                  style: _pillStyle(
                                    enabled: shieldEnabled,
                                    tertiary: true,
                                  ),
                                  onPressed: shieldEnabled ? _purchaseShield : null,
                                  child: Text(shieldLabel),
                                ),
                              ),
                              if (helperText != null) ...[
                                const SizedBox(height: 6),
                                Text(
                                  helperText,
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 28),
                        ElevatedButton(
                          style: _pillStyle(enabled: true, primary: true),
                          onPressed: _navigationBusy ? null : _handleSkyward,
                          child: const Text(
                            'SKYWARD JOURNEY',
                            style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18),
                          ),
                        ),
                        const SizedBox(height: 14),
                        ElevatedButton(
                          style: _pillStyle(enabled: true),
                          onPressed: _navigationBusy ? null : _handleStart,
                          child: const Text(
                            'ENDLESS ARCADE',
                            style: TextStyle(
                              fontWeight: FontWeight.w900,
                              fontSize: 18,
                              letterSpacing: 0.6,
                            ),
                          ),
                        ),
                        if (QaBenchmarkFlags.enabled) ...[
                          const SizedBox(height: 14),
                          ElevatedButton(
                            key: const ValueKey('qa-benchmark-entry'),
                            style: _pillStyle(enabled: !_navigationBusy),
                            onPressed: _navigationBusy ? null : _handleBenchmark,
                            child: const Text(
                              'QA BENCHMARK — ENDLESS ARCADE',
                              textAlign: TextAlign.center,
                            ),
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            'Isolated QA run — no player rewards or progress',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.white70, fontSize: 12),
                          ),
                          const SizedBox(height: 8),
                          ElevatedButton(
                            key: const ValueKey('qa-graphics-probe-entry'),
                            style: _pillStyle(enabled: !_navigationBusy),
                            onPressed: _navigationBusy ? null : _handleGraphicsProbe,
                            child: const Text(
                              'QA GRAPHICS PROBE',
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ],
                        const SizedBox(height: 14),
                        TextButton(
                          onPressed: _navigationBusy ? null : () {
                            if (_navigationBusy ||
                                ModalRoute.of(context)?.isCurrent != true) return;
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => LeaderboardScreen(engine: engine),
                              ),
                            );
                          },
                          child: const Text(
                            'VIEW LEADERBOARD',
                            style: TextStyle(
                              color: Colors.cyanAccent,
                              fontWeight: FontWeight.w800,
                              fontSize: 14,
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
