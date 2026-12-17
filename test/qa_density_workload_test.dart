import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:balloon_burst/debug/qa_benchmark_flags.dart';
import 'package:balloon_burst/debug/qa_density_workload.dart';
import 'package:balloon_burst/screens/qa_graphics_probe_screen.dart';

void main() {
  const size = Size(443, 987);

  test('fixed matrix runs forward then reverse without missing workloads', () {
    final sequence = QaDensityWorkload.sequence;
    expect(sequence.length, 16);
    expect(sequence.take(8).map((w) => w.label), [
      '0_separated', '1_separated', '3_separated', '3_overlapping',
      '6_separated', '6_overlapping', '12_separated', '12_overlapping',
    ]);
    expect(sequence.skip(8).map((w) => w.label),
        sequence.take(8).toList().reversed.map((w) => w.label));
  });

  test('equal counts retain identical artwork identity and motion', () {
    for (final count in [3, 6, 12]) {
      final separated = QaDensityWorkload(count).balloons(size, 0);
      final grouped = QaDensityWorkload(count, overlapping: true)
          .balloons(size, 0);
      expect(separated.length, count);
      expect(grouped.map((b) => b.id), separated.map((b) => b.id));
      expect(grouped.map((b) => b.type), separated.map((b) => b.type));
      expect(separated.map((b) => b.id).toSet().length, count);
      expect((separated[1].xOffset - separated[0].xOffset) * size.width / 2,
          closeTo(52, 0.0001));
      expect((grouped[1].xOffset - grouped[0].xOffset) * size.width / 2,
          closeTo(12, 0.0001));
      for (final overlap in [false, true]) {
        final workload = QaDensityWorkload(count, overlapping: overlap);
        final initial = workload.balloons(size, 0);
        final moved = workload.balloons(size, 0.25);
        for (var i = 0; i < count; i++) {
          expect(moved[i].y - initial[i].y, closeTo(30, 0.0001));
          expect(moved[i].xOffset, initial[i].xOffset);
        }
      }
    }
  });

  test('zero and one controls, continuous reversals and viewport bounds', () {
    expect(const QaDensityWorkload(0).balloons(size, 0), isEmpty);
    expect(const QaDensityWorkload(1).balloons(size, 0).single.xOffset, 0);
    expect(QaDensityWorkload.translation(0), -48);
    expect(QaDensityWorkload.translation(0.8), closeTo(48, 0.0001));
    expect(QaDensityWorkload.translation(1.6), closeTo(-48, 0.0001));
    for (final workload in QaDensityWorkload.forward) {
      for (final time in [0.0, 0.8, 1.6]) {
        for (final balloon in workload.balloons(QaDensityWorkload.minimumSize, time)) {
          expect(balloon.y, inInclusiveRange(30, 310));
          expect(balloon.xOffset.abs(), lessThan(0.8));
        }
      }
    }
  });

  testWidgets('explicit QA gate and automatic suite lifecycle', (tester) async {
    const channel = MethodChannel('com.cube23.balloonburst/lifecycle');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel, (_) async => {'observedSurface': 'textureView'});
    await tester.pumpWidget(MaterialApp(home: QaBalloonDensityLab(onReturn: () {})));
    await tester.pumpAndSettle();
    if (!QaBenchmarkFlags.enabled) {
      expect(find.text('QA density lab disabled — RETURN'), findsOneWidget);
      expect(find.byKey(const ValueKey('qa-density-start')), findsNothing);
    } else {
      await tester.tap(find.byKey(const ValueKey('qa-density-start')));
      await tester.pump();
      expect(find.byKey(const ValueKey('qa-density-active')), findsOneWidget);
      for (var i = 0; i < 16; i++) {
        await tester.pump(QaBalloonDensityLab.warmup);
        await tester.pump(QaBalloonDensityLab.duration);
        await tester.pump(QaBalloonDensityLab.drain);
      }
      await tester.pump();
      await tester.pump();
      final report = tester.widget<SelectableText>(
          find.byKey(const ValueKey('qa-density-report-json')));
      final json = jsonDecode(report.data!) as Map<String, dynamic>;
      expect(json['captureReason'], 'complete');
      expect(json['recordedPhases'], 16);
      final phases = json['phases'] as List<dynamic>;
      expect(phases.map((p) => p['workload']),
          QaDensityWorkload.sequence.map((w) => w.label));
      // Fake-clock widget tests validate state progression, not device timing.
    }
    await tester.pumpWidget(const SizedBox.shrink());
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  testWidgets('leaving active density lab cancels pending work', (tester) async {
    if (!QaBenchmarkFlags.enabled) return;
    await tester.pumpWidget(MaterialApp(home: QaBalloonDensityLab(onReturn: () {})));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('qa-density-start')));
    await tester.pump();
    await tester.pump(QaBalloonDensityLab.warmup);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 20));
    expect(tester.takeException(), isNull);
  });

  test('architecture sequence balances all four workloads and three paths', () {
    final phases = QaDensityArchitecturePhase.sequence;
    expect(phases.length, 24);
    String identity(QaDensityArchitecturePhase p) =>
        '${p.workload.label}/${p.path.name}';
    final forward = phases.take(12).map(identity).toList();
    expect(forward.toSet().length, 12);
    expect(phases.skip(12).map(identity), forward.reversed);
    for (final workload in ['0_separated', '1_separated', '6_separated',
        '6_overlapping']) {
      expect(phases.where((p) => p.workload.label == workload).length, 6);
      for (final path in QaDensityRenderPath.values) {
        expect(phases.where((p) => p.workload.label == workload &&
            p.path == path).length, 2);
      }
    }
  });

  testWidgets('architecture suite uses actual distinct paint routes and releases screen flag',
      (tester) async {
    const channel = MethodChannel('com.cube23.balloonburst/lifecycle');
    final awakeCalls = <bool>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'setQaLabKeepScreenOn') {
        awakeCalls.add(call.arguments as bool);
        return true;
      }
      return {'observedSurface': 'textureView'};
    });
    await tester.pumpWidget(MaterialApp(home: QaBalloonDensityLab(
        architecture: true, onReturn: () {})));
    await tester.pumpAndSettle();
    if (!QaBenchmarkFlags.enabled) {
      expect(find.byKey(const ValueKey('qa-density-start')), findsNothing);
      expect(awakeCalls, isEmpty);
    } else {
      await tester.tap(find.byKey(const ValueKey('qa-density-start')));
      await tester.pump();
      await tester.pump();
      expect(awakeCalls, [true]);
      expect(find.byKey(const ValueKey('qa-density-active')), findsOneWidget);
      for (var i = 0; i < 24; i++) {
        await tester.pump(QaBalloonDensityLab.warmup);
        await tester.pump(const Duration(milliseconds: 17));
        await tester.pump(const Duration(milliseconds: 17));
        await tester.pump(QaBalloonDensityLab.duration);
        await tester.pump(QaBalloonDensityLab.drain);
      }
      await tester.pump();
      await tester.pump();
      final report = tester.widget<SelectableText>(
          find.byKey(const ValueKey('qa-density-report-json')));
      final json = jsonDecode(report.data!) as Map<String, dynamic>;
      expect(json['reportType'], 'balloonRepaintArchitectureLab');
      expect(json['captureReason'], 'complete');
      expect(json['recordedPhases'], 24);
      expect(json['screenAwakeConfirmedAtStart'], true);
      final phases = json['phases'] as List<dynamic>;
      final plan = QaDensityArchitecturePhase.sequence;
      for (var i = 0; i < phases.length; i++) {
        final phase = phases[i] as Map<String, dynamic>;
        expect(phase['workload'], plan[i].workload.label);
        expect(phase['renderPath'], plan[i].path.name);
        // Nonempty scenes avoid relying on whether a zero-object layer
        // produces raster work in the fake-clock environment.
        if (plan[i].workload.count == 0) continue;
        switch (plan[i].path) {
          case QaDensityRenderPath.rebuild:
            expect(phase['measuredSceneBuilds'], greaterThan(0));
            expect(phase['measuredArtworkPaints'], greaterThan(0));
            expect(phase['measuredTransformBuilds'], 0);
            break;
          case QaDensityRenderPath.painterSignal:
            expect(phase['measuredSceneBuilds'], 0);
            expect(phase['measuredArtworkPaints'], greaterThan(0));
            expect(phase['measuredTransformBuilds'], 0);
            break;
          case QaDensityRenderPath.retainedTransform:
            expect(phase['measuredSceneBuilds'], 0);
            expect(phase['measuredArtworkPaints'], 0);
            expect(phase['measuredTransformBuilds'], greaterThan(0));
            break;
        }
      }
      expect(awakeCalls, [true, false]);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  testWidgets('architecture cancellation releases QA screen-awake request', (tester) async {
    if (!QaBenchmarkFlags.enabled) return;
    const channel = MethodChannel('com.cube23.balloonburst/lifecycle');
    final awakeCalls = <bool>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'setQaLabKeepScreenOn') {
        awakeCalls.add(call.arguments as bool);
        return true;
      }
      return {'observedSurface': 'textureView'};
    });
    await tester.pumpWidget(MaterialApp(home: QaBalloonDensityLab(
        architecture: true, onReturn: () {})));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('qa-density-start')));
    await tester.pump();
    await tester.pump();
    expect(awakeCalls, [true]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 20));
    expect(awakeCalls, [true, false]);
    expect(tester.takeException(), isNull);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

}
