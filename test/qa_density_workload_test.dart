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

  test('cadence blocks cover every order and keep one render path', () {
    final phases = QaCadencePhasePlan.sequence;
    expect(phases.length, 18);
    expect(phases.map((p) => p.workload.count), [
      0, 1, 6, 0, 6, 1, 6, 0, 1,
      6, 1, 0, 1, 6, 0, 1, 0, 6,
    ]);
    expect(phases.every((p) =>
        p.path == QaDensityRenderPath.painterSignal && !p.workload.overlapping),
        isTrue);
    final blocks = <String>{};
    for (var i = 0; i < phases.length; i += 3) {
      final block = phases.skip(i).take(3).map((p) => p.workload.count);
      expect(block.toSet(), {0, 1, 6});
      blocks.add(block.join(','));
    }
    expect(blocks.length, 6);
    for (final count in [0, 1, 6]) {
      for (var position = 0; position < 3; position++) {
        expect(List.generate(6, (i) => phases[i * 3 + position])
            .where((p) => p.workload.count == count).length, 2);
      }
    }
    for (var i = 1; i < phases.length; i++) {
      expect(phases[i].workload.count,
          isNot(phases[i - 1].workload.count));
    }
  });

  testWidgets('cadence suite marks native intervals and preserves QA gating',
      (tester) async {
    const channel = MethodChannel('com.cube23.balloonburst/lifecycle');
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'setQaLabKeepScreenOn': return true;
        case 'startQaCadenceWindow': return 'enabled';
        case 'markQaCadenceWindow': return true;
        case 'finishQaCadenceWindow':
          return {'status': 'enabled', 'phases': <Object?>[]};
        case 'getQaRenderSurface': return {'observedSurface': 'textureView'};
        default: return null;
      }
    });
    await tester.pumpWidget(MaterialApp(home: QaBalloonDensityLab(
        cadence: true, onReturn: () {})));
    await tester.pumpAndSettle();
    if (!QaBenchmarkFlags.enabled) {
      expect(find.byKey(const ValueKey('qa-density-start')), findsNothing);
      expect(calls, isEmpty);
    } else {
      await tester.tap(find.text('START AUTOMATIC CADENCE LAB'));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey('qa-density-active')), findsOneWidget);
      for (var i = 0; i < 18; i++) {
        await tester.pump(QaBalloonDensityLab.warmup);
        await tester.pump(const Duration(milliseconds: 17));
        await tester.pump(const Duration(milliseconds: 17));
        await tester.pump(QaBalloonDensityLab.duration);
        await tester.pump(QaBalloonDensityLab.drain);
      }
      await tester.pump();
      await tester.pump();
      await tester.pump();
      final report = tester.widget<SelectableText>(
          find.byKey(const ValueKey('qa-density-report-json')));
      final json = jsonDecode(report.data!) as Map<String, dynamic>;
      expect(json['reportType'], 'balloonFrameCadenceLab');
      expect(json['captureReason'], 'complete');
      expect(json['recordedPhases'], 18);
      expect(json['screenAwakeConfirmedAtStart'], true);
      expect(json['nativeWindowStartStatus'], 'enabled');
      expect(json['nativeWindowEvidence']['status'], 'enabled');
      final phases = json['phases'] as List<dynamic>;
      expect(phases.map((p) => p['balloonCount']),
          QaCadencePhasePlan.sequence.map((p) => p.workload.count));
      for (var i = 0; i < phases.length; i++) {
        expect(phases[i]['blockIndex'], i ~/ 3);
        expect(phases[i]['positionInBlock'], i % 3);
        expect(phases[i]['renderPath'], 'painterSignal');
        expect(phases[i]['measuredSceneBuilds'], 0);
        if (phases[i]['balloonCount'] != 0) {
          expect(phases[i]['measuredArtworkPaints'], greaterThan(0));
        }
      }
      final start = calls.singleWhere((c) => c.method == 'startQaCadenceWindow');
      final marks = calls.where((c) => c.method == 'markQaCadenceWindow').toList();
      expect(marks.length, 36);
      for (var i = 0; i < marks.length; i++) {
        expect(marks[i].arguments, {
          'session': start.arguments, 'phase': i ~/ 2, 'open': i.isEven,
        });
      }
      expect(calls.singleWhere((c) => c.method == 'finishQaCadenceWindow').arguments,
          start.arguments);
      expect(calls.where((c) => c.method == 'setQaLabKeepScreenOn')
          .map((c) => c.arguments), [true, false]);
      expect(calls.where((c) => c.method == 'cancelQaCadenceWindow'), isEmpty);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  testWidgets('cadence disposal cancels native session and releases screen flag',
      (tester) async {
    if (!QaBenchmarkFlags.enabled) return;
    const channel = MethodChannel('com.cube23.balloonburst/lifecycle');
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'startQaCadenceWindow' ? 'enabled' : true;
    });
    await tester.pumpWidget(MaterialApp(home: QaBalloonDensityLab(
        cadence: true, onReturn: () {})));
    await tester.pumpAndSettle();
    await tester.tap(find.text('START AUTOMATIC CADENCE LAB'));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    await tester.pump(QaBalloonDensityLab.warmup);
    await tester.pump(const Duration(milliseconds: 17));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 20));
    expect(tester.takeException(), isNull);
    final start = calls.singleWhere((c) => c.method == 'startQaCadenceWindow');
    expect(calls.singleWhere((c) => c.method == 'cancelQaCadenceWindow').arguments,
        start.arguments);
    expect(calls.where((c) => c.method == 'setQaLabKeepScreenOn')
        .map((c) => c.arguments), [true, false]);
    expect(calls.where((c) => c.method == 'finishQaCadenceWindow'), isEmpty);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  testWidgets('missing native observation is explicit, not zero native frames',
      (tester) async {
    if (!QaBenchmarkFlags.enabled) return;
    const channel = MethodChannel('com.cube23.balloonburst/lifecycle');
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'setQaLabKeepScreenOn': return true;
        case 'startQaCadenceWindow': return 'unsupportedSdk';
        case 'finishQaCadenceWindow': return {'status': 'unsupportedSdk'};
        case 'getQaRenderSurface': return {'observedSurface': 'textureView'};
        default: return null;
      }
    });
    await tester.pumpWidget(MaterialApp(home: QaBalloonDensityLab(
        cadence: true, onReturn: () {})));
    await tester.pumpAndSettle();
    await tester.tap(find.text('START AUTOMATIC CADENCE LAB'));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    for (var i = 0; i < 18; i++) {
      await tester.pump(QaBalloonDensityLab.warmup);
      await tester.pump(QaBalloonDensityLab.duration);
      await tester.pump(QaBalloonDensityLab.drain);
    }
    await tester.pump();
    await tester.pump();
    await tester.pump();
    final report = tester.widget<SelectableText>(
        find.byKey(const ValueKey('qa-density-report-json')));
    final json = jsonDecode(report.data!) as Map<String, dynamic>;
    expect(json['captureReason'], 'complete');
    expect(json['recordedPhases'], 18);
    expect(json['nativeWindowStartStatus'], 'unsupportedSdk');
    expect(json['nativeWindowEvidence']['status'], 'unsupportedSdk');
    expect(calls.where((c) => c.method == 'markQaCadenceWindow'), isEmpty);
    expect(calls.where((c) => c.method == 'setQaLabKeepScreenOn')
        .map((c) => c.arguments), [true, false]);
    await tester.pumpWidget(const SizedBox.shrink());
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  testWidgets('cadence missing measurement callback ends with partial report',
      (tester) async {
    if (!QaBenchmarkFlags.enabled) return;
    const channel = MethodChannel('com.cube23.balloonburst/lifecycle');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'setQaLabKeepScreenOn': return true;
        case 'startQaCadenceWindow': return 'enabled';
        case 'finishQaCadenceWindow': return {'status': 'enabled', 'phases': []};
        case 'getQaRenderSurface': return {'observedSurface': 'textureView'};
        default: return true;
      }
    });
    await tester.pumpWidget(MaterialApp(home: QaBalloonDensityLab(
        cadence: true, onReturn: () {})));
    await tester.pumpAndSettle();
    await tester.tap(find.text('START AUTOMATIC CADENCE LAB'));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    // Fake time crosses warmup and the watchdog without delivering a frame.
    await tester.pump(const Duration(seconds: 8));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    final report = tester.widget<SelectableText>(
        find.byKey(const ValueKey('qa-density-report-json')));
    final json = jsonDecode(report.data!) as Map<String, dynamic>;
    expect(json['captureReason'], 'noMeasurementCallback');
    expect(json['recordedPhases'], 1);
    expect(json['phases'][0]['captureReason'], 'noMeasurementCallback');
    expect(json['phases'][0]['evidence']['callbackCount'], 0);
    await tester.pumpWidget(const SizedBox.shrink());
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });


  test('temporal plan holds one workload and six windows per epoch', () {
    final plan = QaTemporalCadencePlan.sequence;
    expect(plan.length, 18);
    expect(plan.every((phase) => phase.workload.count == 1 &&
        !phase.workload.overlapping &&
        phase.path == QaDensityRenderPath.painterSignal), isTrue);
    expect(List.generate(18, QaTemporalCadencePlan.epoch),
        [...List.filled(6, 0), ...List.filled(6, 1), ...List.filled(6, 2)]);
    expect(List.generate(18, (i) => i).where(QaTemporalCadencePlan.endsEpoch),
        [5, 11, 17]);
    expect(QaTemporalCadencePlan.measurement.inSeconds, 15);
    expect(QaTemporalCadencePlan.recovery.inSeconds, 20);
  });

  testWidgets('temporal lab retains painter across observation boundaries and first recovery',
      (tester) async {
    const channel = MethodChannel('com.cube23.balloonburst/lifecycle');
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'setQaLabKeepScreenOn': return true;
        case 'startQaCadenceWindow': return 'enabled';
        case 'markQaCadenceWindow': return true;
        case 'finishQaCadenceWindow': return {'status': 'enabled', 'phases': []};
        case 'getQaRenderSurface': return {'observedSurface': 'textureView'};
        default: return null;
      }
    });
    await tester.pumpWidget(MaterialApp(home: QaBalloonDensityLab(
        temporal: true, onReturn: () {})));
    await tester.pumpAndSettle();
    if (!QaBenchmarkFlags.enabled) {
      expect(find.byKey(const ValueKey('qa-density-start')), findsNothing);
      expect(calls, isEmpty);
    } else {
      await tester.tap(find.text('START AUTOMATIC TEMPORAL LAB'));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      final finder = find.byKey(const ValueKey('qa-temporal-painter'));
      final originalPainter = tester.widget<CustomPaint>(finder).painter;
      final originalElement = tester.element(finder);
      for (var epoch = 0; epoch < 3; epoch++) {
        final painter = tester.widget<CustomPaint>(finder).painter;
        final element = tester.element(finder);
        expect(identical(painter, originalPainter), epoch < 2);
        expect(identical(element, originalElement), epoch < 2);
        await tester.pump(QaTemporalCadencePlan.warmup);
        for (var slot = 0; slot < 6; slot++) {
          await tester.pump(const Duration(milliseconds: 17));
          await tester.pump(QaTemporalCadencePlan.measurement);
          expect(identical(tester.widget<CustomPaint>(finder).painter, painter),
              isTrue);
          expect(identical(tester.element(finder), element), isTrue);
        }
        if (epoch < 2) {
          final expectedMarks = (epoch + 1) * 12;
          expect(calls.where((c) => c.method == 'markQaCadenceWindow').length,
              expectedMarks);
          await tester.pump(const Duration(seconds: 19));
          expect(calls.where((c) => c.method == 'markQaCadenceWindow').length,
              expectedMarks);
          expect(identical(tester.element(finder), element), isTrue);
          await tester.pump(const Duration(seconds: 1));
          await tester.pump();
        }
      }
      await tester.pump(QaTemporalCadencePlan.drain);
      await tester.pump();
      await tester.pump();
      await tester.pump();
      final report = tester.widget<SelectableText>(
          find.byKey(const ValueKey('qa-density-report-json')));
      final json = jsonDecode(report.data!) as Map<String, dynamic>;
      expect(json['reportType'], 'balloonTemporalCadenceLab');
      expect(json['captureReason'], 'complete');
      expect(json['recordedPhases'], 18);
      expect(json['screenAwakeConfirmedAtStart'], true);
      expect(json['recoveryIntervals'].length, 2);
      final phases = json['phases'] as List<dynamic>;
      for (var i = 0; i < phases.length; i++) {
        final phase = phases[i];
        expect(phase['balloonCount'], 1);
        expect(phase['renderPath'], 'painterSignal');
        expect(phase['epochIndex'], i ~/ 6);
        expect(phase['windowInEpoch'], i % 6);
        expect(phase['sceneGeneration'], i < 12 ? 1 : 2);
        expect(phase['intervention'], QaTemporalCadencePlan.intervention(i ~/ 6));
        expect(phase['evidence']['frameOwnership']['registrationSealed'], true);
        expect(phase['evidence']['frameOwnership']['receiptFrozen'], true);
        expect(phase['motionSecondsAtFirstMeasuredCallback'], isA<num>());
        if (i > 0 && i != 12) {
          expect(phase['motionSecondsAtFirstMeasuredCallback'],
              greaterThanOrEqualTo(phases[i - 1]['motionSecondsAtLastCallback']));
        }
      }
      final start = calls.singleWhere((c) => c.method == 'startQaCadenceWindow');
      final marks = calls.where((c) => c.method == 'markQaCadenceWindow').toList();
      expect(marks.length, 36);
      for (var i = 0; i < marks.length; i++) {
        expect(marks[i].arguments, {
          'session': start.arguments, 'phase': i ~/ 2, 'open': i.isEven,
        });
      }
      expect(calls.singleWhere((c) => c.method == 'finishQaCadenceWindow').arguments,
          start.arguments);
      expect(calls.where((c) => c.method == 'setQaLabKeepScreenOn')
          .map((c) => c.arguments), [true, false]);
      expect(calls.where((c) => c.method == 'cancelQaCadenceWindow'), isEmpty);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  testWidgets('temporal disposal cancels receipt drain and native session',
      (tester) async {
    if (!QaBenchmarkFlags.enabled) return;
    const channel = MethodChannel('com.cube23.balloonburst/lifecycle');
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'startQaCadenceWindow' ? 'enabled' : true;
    });
    await tester.pumpWidget(MaterialApp(home: QaBalloonDensityLab(
        temporal: true, onReturn: () {})));
    await tester.pumpAndSettle();
    await tester.tap(find.text('START AUTOMATIC TEMPORAL LAB'));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    await tester.pump(QaTemporalCadencePlan.warmup);
    await tester.pump(const Duration(milliseconds: 17));
    await tester.pump(QaTemporalCadencePlan.measurement);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 25));
    expect(tester.takeException(), isNull);
    final start = calls.singleWhere((c) => c.method == 'startQaCadenceWindow');
    expect(calls.singleWhere((c) => c.method == 'cancelQaCadenceWindow').arguments,
        start.arguments);
    expect(calls.where((c) => c.method == 'finishQaCadenceWindow'), isEmpty);
    expect(calls.where((c) => c.method == 'setQaLabKeepScreenOn')
        .map((c) => c.arguments), [true, false]);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });
}
