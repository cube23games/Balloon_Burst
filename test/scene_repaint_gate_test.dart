import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:balloon_burst/debug/release_motion_stats.dart';
import 'package:balloon_burst/game/balloon_painter.dart';
import 'package:balloon_burst/game/game_state.dart';
import 'package:balloon_burst/screens/game/render/scene_repaint_gate.dart';

class CountingBalloonPainter extends BalloonPainter {
  final VoidCallback onPaint;
  CountingBalloonPainter(Listenable signal, this.onPaint)
      : super([], GameState(), 1, streak: 0, repaint: signal);

  @override
  void paint(Canvas canvas, Size size) {
    onPaint();
    super.paint(canvas, size);
  }
}

void main() {
  test('only matching eligible built state may notify, fallback invalidates', () {
    final gate = SceneRepaintGate();
    var notices = 0;
    gate.addListener(() => notices++);
    void build({bool eligible = true}) => gate.recordBuild(
        eligible: eligible, world: 1, streak: 7, wallet: 100, muted: false);
    bool tick({bool eligible = true, int world = 1, int streak = 7,
        int wallet = 100, bool muted = false}) => gate.tryPaintOnly(
        eligible: eligible, world: world, streak: streak, wallet: wallet,
        muted: muted);
    expect(tick(), isFalse);
    build();
    expect(tick(), isTrue);
    expect(notices, 1);
    for (final mismatch in <bool Function()>[
      () => tick(world: 2), () => tick(streak: 8),
      () => tick(wallet: 99), () => tick(muted: true),
      () => tick(eligible: false),
    ]) {
      build();
      expect(mismatch(), isFalse);
      expect(tick(), isFalse);
    }
    build(eligible: false);
    expect(tick(), isFalse);
    build();
    gate.invalidate();
    expect(tick(), isFalse);
    expect(notices, 1);
    gate.dispose();
  });

  testWidgets('balloon painter receives signal without rebuilding widget',
      (tester) async {
    final gate = SceneRepaintGate();
    var builds = 0;
    var paints = 0;
    await tester.pumpWidget(MaterialApp(home: Center(child: Builder(
      builder: (_) {
        builds++;
        gate.recordBuild(eligible: true, world: 1, streak: 0,
            wallet: 0, muted: false);
        return RepaintBoundary(child: CustomPaint(
            size: const Size(200, 300),
            painter: CountingBalloonPainter(gate, () => paints++)));
      },
    ))));
    final beforeBuilds = builds;
    final beforePaints = paints;
    expect(gate.tryPaintOnly(eligible: true, world: 1, streak: 0,
        wallet: 0, muted: false), isTrue);
    await tester.pump();
    expect(builds, beforeBuilds);
    expect(paints, greaterThan(beforePaints));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(gate.tryPaintOnly(eligible: true, world: 1, streak: 0,
        wallet: 0, muted: false), isFalse);
    gate.dispose();
  });

  test('scene route counters reset with motion evidence', () {
    final stats = ReleaseMotionStats();
    stats.recordSceneRoute(paintOnly: true);
    stats.recordSceneRoute(paintOnly: false);
    expect(stats.scenePaintOnlyTicks, 1);
    expect(stats.sceneFullRebuildTicks, 1);
    stats.reset();
    expect(stats.scenePaintOnlyTicks, 0);
    expect(stats.sceneFullRebuildTicks, 0);
  });

  test('scene repaint opt-in requires release motion flag', () {
    expect(ReleaseMotionFlags.sceneRepaintEnabled,
        const bool.fromEnvironment('TJ45O_SCENE_REPAINT') &&
        const bool.fromEnvironment('TJ45O_RELEASE_MOTION'));
  });
}
