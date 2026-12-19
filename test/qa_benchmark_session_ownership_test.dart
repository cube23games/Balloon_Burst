import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:balloon_burst/debug/auto_tap/auto_tap_controller.dart';
import 'package:balloon_burst/debug/frame_gap_stats.dart';
import 'package:balloon_burst/game/qa_gradient_balloon_glow.dart';
import 'package:balloon_burst/game/qa_tight_aura_glow.dart';
import 'package:balloon_burst/debug/qa_benchmark_flags.dart';
import 'package:balloon_burst/game/balloon_painter.dart';
import 'package:balloon_burst/debug/qa_benchmark_frame_ownership.dart';
import 'package:balloon_burst/debug/qa_benchmark_session.dart';
import 'package:balloon_burst/game/game_state.dart';
import 'package:balloon_burst/game/end/run_end_overlay.dart';
import 'package:balloon_burst/game/balloon_spawner.dart';
import 'package:balloon_burst/debug/debug_controller.dart';
import 'package:balloon_burst/tj_engine/engine/tj_engine.dart';
import 'package:balloon_burst/audio/audio_player.dart';
import 'package:balloon_burst/screens/game_screen.dart';
import 'package:balloon_burst/screens/qa_benchmark_screen.dart';
import 'package:balloon_burst/screens/qa_graphics_probe_screen.dart';
import 'package:balloon_burst/screens/start_screen.dart';
import 'package:balloon_burst/screens/game/effects/lightning_painter.dart';
import 'package:balloon_burst/screens/game/effects/world_surge_pulse.dart';
import 'package:balloon_burst/screens/game/render/game_canvas.dart';
import 'package:balloon_burst/screens/game/render/score_burst_artwork_cache.dart';
import 'package:balloon_burst/screens/game/intro/carnival_intro_overlay.dart';
import 'package:balloon_burst/gameplay/balloon.dart';
import 'package:balloon_burst/tj_engine/engine/run/models/run_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'frame_phase_slow_stats_test.dart' as timing_fixture;
import 'qa_benchmark_seeded_spawning_test.dart' show replay;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const saved = <String, Object>{
    'tj_wallet_balance_v1': 4720,
    'tj_shield_pending_v1': true,
    'tj_shield_active_v1': false,
    'tj_audio_muted_v1': true,
    'skyward.world1.stars.v1': 'sentinel-stars',
    'unrelated_key': 42,
  };
  final sessions = <QaBenchmarkSession>[];

  setUp(() {
    SharedPreferences.setMockInitialValues(saved);
  });

  tearDown(() {
    for (final session in sessions) {
      session.dispose();
    }
    sessions.clear();
  });

  Future<QaBenchmarkSession> fresh() async {
    final session = await QaBenchmarkSession.create();
    sessions.add(session);
    return session;
  }

  Future<void> expectStorageUnchanged() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect({for (final key in prefs.getKeys()) key: prefs.get(key)}, saved);
  }

  Widget routeHost(GlobalKey<NavigatorState> navigatorKey) => MaterialApp(
        navigatorKey: navigatorKey,
        home: const Scaffold(body: Center(child: Text('QA route test host'))),
      );

  void pushBenchmark(GlobalKey<NavigatorState> navigatorKey,
      {AutoTapMode? mode, int? targetSteps, bool enableTimingDrain = false,
      QaBenchmarkFrameIdentity frameIdentity =
          QaBenchmarkFrameIdentity.schedulerTimestamp}) {
    navigatorKey.currentState!.push<void>(MaterialPageRoute<void>(
      builder: (_) => QaBenchmarkScreen(
          autoTapMode: mode, targetSteps: targetSteps,
          enableTimingDrain: enableTimingDrain, frameIdentity: frameIdentity),
    ));
  }

  Future<void> pumpRouteEntrance(WidgetTester tester) async {
    await tester.pump();
    // Exercise the real route transition without manufacturing a long
    // physical frame or overflowing the fixed-step catch-up budget.
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  final benchmarkEntry = find.byKey(const ValueKey('qa-benchmark-entry'));

  Widget menuHost(TJEngine engine, {
    required VoidCallback onStart,
    required VoidCallback onSkyward,
  }) => MaterialApp(
        home: StartScreen(
          engine: engine,
          onStart: onStart,
          onSkyward: onSkyward,
        ),
      );

  if (!QaBenchmarkFlags.enabled) {
    testWidgets('disabled build hides benchmark entry on actual main menu',
        (tester) async {
      final engine = TJEngine();
      await engine.loadAll();
      await tester.pumpWidget(menuHost(engine,
          onStart: () {}, onSkyward: () {}));
      expect(benchmarkEntry, findsNothing);
      expect(find.byKey(const ValueKey('qa-graphics-probe-entry')), findsNothing);
      expect(find.byKey(const ValueKey('qa-benchmark-duration')), findsNothing);
      expect(find.byKey(const ValueKey('qa-benchmark-scene')), findsNothing);
      expect(find.text('ENDLESS ARCADE'), findsOneWidget);
      expect(find.text('SKYWARD JOURNEY'), findsOneWidget);
      expect(find.byType(GameScreen), findsNothing);
      expect(engine.wallet.balance, 4720);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('disabled benchmark route refuses gameplay and returns safely',
        (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      final audioBefore = AudioPlayerService.diagnosticSummary;
      await tester.pumpWidget(routeHost(navigatorKey));
      pushBenchmark(navigatorKey, mode: AutoTapMode.clean);
      await pumpRouteEntrance(tester);
      expect(find.text('QA benchmark is disabled in this build.'), findsOneWidget);
      expect(find.byType(GameScreen), findsNothing);
      expect(find.byType(GameCanvas), findsNothing);
      await tester.tap(find.text('RETURN'));
      await tester.pumpAndSettle();
      expect(find.text('QA route test host'), findsOneWidget);
      expect(find.byType(QaBenchmarkScreen), findsNothing);
      expect(AudioPlayerService.diagnosticSummary, audioBefore);
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('disabled graphics probe refuses to schedule a workload',
        (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(routeHost(navigator));
      navigator.currentState!.push<void>(MaterialPageRoute<void>(
          builder: (_) => const QaGraphicsProbeScreen()));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('qa-graphics-start')), findsNothing);
      expect(find.byKey(const ValueKey('qa-native-graphics-start')), findsNothing);
      expect(find.text('QA graphics probe disabled — RETURN'), findsOneWidget);
      await tester.tap(find.text('QA graphics probe disabled — RETURN'));
      await tester.pumpAndSettle();
      expect(find.text('QA route test host'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    test('disabled build rejects session creation without storage changes',
        () async {
      await expectLater(
        QaBenchmarkSession.create(),
        throwsA(isA<StateError>().having(
          (error) => error.message,
          'message',
          'QA benchmark is disabled in this build',
        )),
      );
      await expectStorageUnchanged();
    });
  } else {
    Map<String, Object?> section(Map<String, Object?> report, String name) =>
        report[name]! as Map<String, Object?>;

    Map<String, Object?> overloadFields(Map<String, Object?> report) =>
        section(section(report, 'diagnostics'), 'catchUpOverload');

    const emptyOverload = <String, Object?>{
      'unitsPerStep': 1000000,
      'retentionLimit': 16,
      'totalHits': 0,
      'omittedEvents': 0,
      'events': [],
      'peakEvent': null,
    };

    // Compile-time identifiers cannot be changed within a running Dart
    // isolate. The normal enabled suite exercises the missing case.
    // Dedicated CI invocations can select the other explicit fixtures
    // with --dart-define and --plain-name, without faking the reader.
    test('benchmark build provenance matches compile-time fixture', () async {
      const fixture = String.fromEnvironment(
          'TJ45O_TEST_PROVENANCE_CASE', defaultValue: 'missing');
      const commit = '0123456789abcdef0123456789abcdef01234567';
      final expected = switch (fixture) {
        'missing' => <String, Object?>{
          'status': 'unavailable',
          'commitSha': null,
          'ciRunId': null,
          'ciRunNumber': null,
          'ciRunAttempt': null,
          'buildVariant': null,
        },
        'complete' => <String, Object?>{
          'status': 'embedded',
          'commitSha': commit,
          'ciRunId': '9007199254740993',
          'ciRunNumber': '213',
          'ciRunAttempt': '2',
          'buildVariant': 'qa-benchmark',
        },
        'partial' => <String, Object?>{
          'status': 'incomplete',
          'commitSha': commit,
          'ciRunId': null,
          'ciRunNumber': '213',
          'ciRunAttempt': null,
          'buildVariant': 'qa-benchmark',
        },
        'malformed' => <String, Object?>{
          'status': 'incomplete',
          'commitSha': commit,
          'ciRunId': '0123',
          'ciRunNumber': '213',
          'ciRunAttempt': '2',
          'buildVariant': 'qa-benchmark',
        },
        'badCommit' => <String, Object?>{
          'status': 'incomplete',
          'commitSha': 'not-a-commit',
          'ciRunId': '123',
          'ciRunNumber': '213',
          'ciRunAttempt': '2',
          'buildVariant': 'qa-benchmark',
        },
        'wrongVariant' => <String, Object?>{
          'status': 'incomplete',
          'commitSha': commit,
          'ciRunId': '123',
          'ciRunNumber': '213',
          'ciRunAttempt': '2',
          'buildVariant': 'qa',
        },
        _ => throw StateError('Unknown provenance fixture: $fixture'),
      };

      final session = await QaBenchmarkSession.create(targetSteps: 2);
      sessions.add(session);
      final other = await fresh();
      Map<String, Object?> provenance(Map<String, Object?> evidence) =>
          section(section(evidence, 'diagnostics'), 'buildProvenance');
      final before = session.captureEvidence();
      final encoded = jsonEncode(before);
      expect(provenance(before), expected);
      expect(provenance(other.captureEvidence()), expected);
      expect(() => provenance(before)['status'] = 'forged',
          throwsUnsupportedError);

      // Build identity remains unchanged when an overloaded workload
      // reaches its exact endpoint. Neither status certifies the other.
      session.clock.advance(const Duration(milliseconds: 100), (_, __) {});
      final after = session.captureEvidence();
      expect(provenance(after), expected);
      expect(section(after, 'clock')['targetReached'], isTrue);
      expect(section(after, 'clock')['workloadValid'], isFalse);
      expect(jsonDecode(jsonEncode(after)), equals(after));
      expect(jsonEncode(before), encoded);
      session.dispose();
      expect(session.captureEvidence(), equals(after));
      expect(provenance(other.captureEvidence()), expected);
      expect(other.clock.workloadValid, isTrue);
      await expectStorageUnchanged();
    });

    test('overload JSON records fractional timing and zero-delta backlog',
        () async {
      final session = await fresh();
      final initial = session.captureEvidence();
      final initialJson = jsonEncode(initial);
      expect(overloadFields(initial), emptyOverload);
      session.clock.advance(const Duration(microseconds: 16666), (_, __) {});
      session.clock.advance(const Duration(microseconds: 200001), (_, __) {});
      final first = session.captureEvidence();
      final firstJson = jsonEncode(first);
      const event1 = <String, Object?>{
        'hitIndex': 1,
        'completedStepsBefore': 0,
        'activeDeltaMicros': 200001,
        'pendingUnitsBeforeDelta': 999960,
        'pendingUnitsAfterDelta': 13000020,
        'dueSteps': 13,
      };
      expect(overloadFields(first), {
        ...emptyOverload,
        'totalHits': 1,
        'events': [event1],
        'peakEvent': event1,
      });
      session.clock.advance(Duration.zero, (_, __) {});
      session.clock.stop();
      final after = session.captureEvidence();
      const event2 = <String, Object?>{
        'hitIndex': 2,
        'completedStepsBefore': 4,
        'activeDeltaMicros': 0,
        'pendingUnitsBeforeDelta': 9000020,
        'pendingUnitsAfterDelta': 9000020,
        'dueSteps': 9,
      };
      expect(overloadFields(after), {
        ...emptyOverload,
        'totalHits': 2,
        'events': [event1, event2],
        'peakEvent': event1,
      });
      expect(section(after, 'clock')['catchUpLimitHits'], 2);
      expect(section(after, 'clock')['completedSteps'], 8);
      expect(section(after, 'clock')['pendingSteps'], 5);
      expect(section(after, 'clock')['workloadValid'], isFalse);
      expect(jsonDecode(jsonEncode(after)), equals(after));
      expect(jsonEncode(initial), initialJson);
      expect(jsonEncode(first), firstJson);

      final overload = overloadFields(after);
      final events = overload['events']! as List<Map<String, Object?>>;
      final peak = overload['peakEvent']! as Map<String, Object?>;
      expect(() => overload['totalHits'] = 0, throwsUnsupportedError);
      expect(() => events.clear(), throwsUnsupportedError);
      expect(() => events.first['dueSteps'] = 0, throwsUnsupportedError);
      expect(() => peak['dueSteps'] = 0, throwsUnsupportedError);
      session.dispose();
      expect(session.captureEvidence(), equals(after));
      await expectStorageUnchanged();
    });

    test('overload JSON preserves truncated history and independent later peak',
        () async {
      final session = await fresh();
      final other = await fresh();
      for (var i = 0; i < 19; i++) {
        session.clock.advance(const Duration(milliseconds: 100), (_, __) {});
        session.clock.advance(Duration.zero, (_, __) {});
      }
      final before = session.captureEvidence();
      final beforeJson = jsonEncode(before);
      final firstHistory = overloadFields(before);
      expect(firstHistory['totalHits'], 19);
      expect(firstHistory['omittedEvents'], 3);
      session.clock.advance(const Duration(microseconds: 100001), (_, __) {});
      session.clock.advance(Duration.zero, (_, __) {});
      session.clock.stop();
      final report = session.captureEvidence();
      final overload = overloadFields(report);
      final events = overload['events']! as List<Map<String, Object?>>;
      expect(overload['retentionLimit'], 16);
      expect(overload['totalHits'], 20);
      expect(overload['omittedEvents'], 4);
      expect(events.length, 16);
      for (var i = 0; i < events.length; i++) {
        expect(events[i], {
          'hitIndex': i + 1,
          'completedStepsBefore': i * 6,
          'activeDeltaMicros': 100000,
          'pendingUnitsBeforeDelta': 0,
          'pendingUnitsAfterDelta': 6000000,
          'dueSteps': 6,
        });
      }
      expect(overload['peakEvent'], {
        'hitIndex': 20,
        'completedStepsBefore': 114,
        'activeDeltaMicros': 100001,
        'pendingUnitsBeforeDelta': 0,
        'pendingUnitsAfterDelta': 6000060,
        'dueSteps': 6,
      });
      expect(section(report, 'clock')['catchUpLimitHits'], 20);
      expect(section(report, 'clock')['completedSteps'], 120);
      expect(section(report, 'clock')['pendingSteps'], 0);
      expect(section(report, 'clock')['workloadValid'], isFalse);
      expect(jsonDecode(jsonEncode(report)), equals(report));
      expect(overloadFields(other.captureEvidence()), emptyOverload);
      final frozen = jsonEncode(report);
      session.clock.reset();
      expect(overloadFields(session.captureEvidence()), emptyOverload);
      expect(jsonEncode(before), beforeJson);
      expect(jsonEncode(report), frozen);
      expect(overloadFields(other.captureEvidence()), emptyOverload);
      await expectStorageUnchanged();
    });

    test('bounded session rejects invalid target without player side effects',
        () async {
      final audioBefore = AudioPlayerService.diagnosticSummary;
      for (final target in [0, -1]) {
        await expectLater(
          QaBenchmarkSession.create(targetSteps: target),
          throwsArgumentError,
        );
        expect(AudioPlayerService.diagnosticSummary, audioBefore);
        await expectStorageUnchanged();
      }
    });

    test('bounded sessions own independent targets and immutable evidence',
        () async {
      final first = await QaBenchmarkSession.create(
          autoTapMode: AutoTapMode.clean, targetSteps: 2);
      sessions.add(first);
      final second = await QaBenchmarkSession.create(
          autoTapMode: AutoTapMode.human, targetSteps: 7);
      sessions.add(second);
      final open = await fresh();
      expect(first.clock, isNot(same(second.clock)));
      expect(first.clock, isNot(same(open.clock)));
      final initial = first.captureEvidence();
      final initialJson = jsonEncode(initial);
      expect(initial['schemaVersion'], 1);
      expect(section(initial, 'clock')['targetSteps'], 2);
      expect(section(initial, 'clock')['targetReached'], isFalse);
      expect(section(initial, 'clock')['stopped'], isFalse);
      expect(section(open.captureEvidence(), 'clock')
          .containsKey('targetSteps'), isFalse);
      expect(section(open.captureEvidence(), 'clock')
          .containsKey('targetReached'), isFalse);
      first.clock.advance(const Duration(milliseconds: 50), (_, __) {});
      final completed = first.captureEvidence();
      expect(section(completed, 'clock'), {
        'stepsPerSecond': 60,
        'maxStepsPerFrame': 4,
        'completedSteps': 2,
        'logicalElapsedMilliseconds': 33,
        'pendingSteps': 1,
        'catchUpLimitHits': 0,
        'workloadValid': true,
        'stopped': true,
        'targetSteps': 2,
        'targetReached': true,
      });
      expect(jsonDecode(jsonEncode(completed)), equals(completed));
      expect(() => section(completed, 'clock')['targetSteps'] = 99,
          throwsUnsupportedError);
      expect(jsonEncode(initial), initialJson);
      second.clock.advance(const Duration(milliseconds: 50), (_, __) {});
      second.clock.stop();
      final early = section(second.captureEvidence(), 'clock');
      expect(early['targetSteps'], 7);
      expect(early['completedSteps'], 3);
      expect(early['targetReached'], isFalse);
      expect(early['stopped'], isTrue);
      expect(early['workloadValid'], isTrue);
      first.dispose();
      expect(first.captureEvidence(), equals(completed));
      expect(open.clock.completedSteps, 0);
      expect(open.clock.isStopped, isFalse);
      expect(second.clock.completedSteps, 3);
      expect(first.engine.wallet.balance, 0);
      expect(second.engine.wallet.balance, 0);
      await expectStorageUnchanged();
    });

    test('bounded evidence distinguishes overload from callback failure',
        () async {
      final overloaded = await QaBenchmarkSession.create(targetSteps: 2);
      sessions.add(overloaded);
      overloaded.clock.advance(const Duration(milliseconds: 100), (_, __) {});
      final evidence = overloaded.captureEvidence();
      final clock = section(evidence, 'clock');
      expect(clock['targetSteps'], 2);
      expect(clock['targetReached'], isTrue);
      expect(clock['completedSteps'], 2);
      expect(clock['pendingSteps'], 4);
      expect(clock['catchUpLimitHits'], 1);
      expect(clock['workloadValid'], isFalse);
      expect(clock['stopped'], isTrue);
      expect(jsonDecode(jsonEncode(evidence)), equals(evidence));

      final failed = await QaBenchmarkSession.create(targetSteps: 2);
      sessions.add(failed);
      expect(() => failed.clock.advance(const Duration(milliseconds: 50),
          (_, index) {
        if (index == 2) throw StateError('staged endpoint failure');
      }), throwsStateError);
      failed.clock.stop();
      final failedEvidence = failed.captureEvidence();
      final failedClock = section(failedEvidence, 'clock');
      expect(failedClock['targetSteps'], 2);
      expect(failedClock['targetReached'], isFalse);
      expect(failedClock['completedSteps'], 1);
      expect(failedClock['pendingSteps'], 2);
      expect(failedClock['catchUpLimitHits'], 0);
      expect(failedClock['workloadValid'], isFalse);
      expect(failedClock['stopped'], isTrue);
      expect(overloadFields(failedEvidence), emptyOverload);
      expect(jsonDecode(jsonEncode(failedEvidence)), equals(failedEvidence));
      await expectStorageUnchanged();
    });

    test('benchmark evidence serializes all modes and immutable configuration',
        () async {
      final audioBefore = AudioPlayerService.diagnosticSummary;
      for (final mode in <AutoTapMode?>[null, ...AutoTapMode.values]) {
        final session = await QaBenchmarkSession.create(autoTapMode: mode);
        sessions.add(session);
        // Legacy mutable input settings must not mislabel the workload.
        session.gameState.autoTapEnabled = mode == null;
        session.gameState.autoTapModeIndex = mode == AutoTapMode.fail ? 0 : 2;
        final report = session.captureEvidence();
        expect(report.keys.toSet(),
            {'schemaVersion', 'workload', 'clock', 'gameplay', 'diagnostics'});
        expect(report['schemaVersion'], 1);
        expect(section(report, 'workload'), {
          'mode': mode?.name ?? 'passive',
          'spawnSeed': 45001,
          'autoTapSeed': mode == null ? null : 45002,
          'glowRenderer': QaTightAuraGlow.enabled
              ? QaTightAuraGlow.variant
              : QaGradientBalloonGlow.variant,
          'balloonArtwork': 'control',
          'sceneIsolation': 'control',
          'scoreRenderer': 'original',
          'audioPolicy': 'silent',
          'surgeHapticsAllowed': false,
        });
        expect(section(report, 'clock'), {
          'stepsPerSecond': 60,
          'maxStepsPerFrame': 4,
          'completedSteps': 0,
          'logicalElapsedMilliseconds': 0,
          'pendingSteps': 0,
          'catchUpLimitHits': 0,
          'workloadValid': true,
          'stopped': false,
        });
        final diagnostics = section(report, 'diagnostics');
        expect(diagnostics['performanceHitches'], 0);
        expect(diagnostics['requestedRenderBackend'],
            QaBenchmarkFlags.requestedRenderBackend);
        expect(diagnostics['requestedRenderSurface'],
            QaBenchmarkFlags.requestedRenderSurface);
        expect(overloadFields(report), emptyOverload);
        for (final field in [
          'paintCost', 'frameGaps', 'flutterFrameTiming',
          'gameUpdateTiming', 'framePhaseSlow', 'uiBuild', 'frameScheduler',
        ]) {
          expect(diagnostics.containsKey(field), isTrue);
          expect(diagnostics[field], isNull);
        }
        expect(jsonDecode(jsonEncode(report)), equals(report));
        expect(() => report['schemaVersion'] = 2, throwsUnsupportedError);
        for (final name in ['workload', 'clock', 'gameplay', 'diagnostics']) {
          expect(() => section(report, name)['injected'] = true,
              throwsUnsupportedError);
        }
        expect(session.clock.completedSteps, 0);
        expect(session.engine.wallet.balance, 0);
        expect(AudioPlayerService.diagnosticSummary, audioBefore);
        await expectStorageUnchanged();
      }
    });

    test('benchmark evidence preserves invalid clock and diagnostic history',
        () async {
      final session = await fresh();
      final stats = FrameGapStats();
      session.gameState.qaFrameGapStats = stats;
      stats.record(rawDeltaSeconds: 0.05, runSeconds: 2.0);
      session.gameState.perfHitchCount = 1;
      session.spawner.totalPops = 12;
      session.gameState.framesSinceStart = 3;
      session.clock.advance(const Duration(milliseconds: 50), (_, __) {});
      final before = session.captureEvidence();
      final encoded = jsonEncode(before);
      expect(section(before, 'clock')['completedSteps'], 3);
      expect(section(before, 'clock')['workloadValid'], isTrue);
      expect(section(before, 'gameplay')['spawnerTotalPops'], 12);
      expect(section(before, 'diagnostics')['frameGaps'], stats.reportFields);
      expect(section(before, 'diagnostics')['performanceHitches'], 1);

      // Six steps arrive; only four execute, leaving two in backlog.
      session.clock.advance(const Duration(milliseconds: 100), (_, __) {});
      stats.record(rawDeltaSeconds: 0.1, runSeconds: 3.0);
      session.gameState.perfHitchCount = 2;
      session.spawner.totalPops = 13;
      session.gameState.framesSinceStart = 7;
      session.clock.stop();
      final after = session.captureEvidence();
      expect(section(after, 'clock'), {
        'stepsPerSecond': 60,
        'maxStepsPerFrame': 4,
        'completedSteps': 7,
        'logicalElapsedMilliseconds': 116,
        'pendingSteps': 2,
        'catchUpLimitHits': 1,
        'workloadValid': false,
        'stopped': true,
      });
      expect(section(after, 'gameplay')['spawnerTotalPops'], 13);
      expect(section(after, 'gameplay')['gameplayUpdates'], 7);
      expect(section(after, 'diagnostics')['frameGaps'], stats.reportFields);
      expect(section(after, 'diagnostics')['performanceHitches'], 2);
      expect(jsonEncode(before), encoded);
      expect(jsonDecode(jsonEncode(after)), equals(after));
      session.dispose();
      expect(session.captureEvidence(), equals(after));
      expect(jsonEncode(before), encoded);
      await expectStorageUnchanged();
    });

    test('benchmark evidence marks failed callback invalid without cap hit',
        () async {
      final session = await fresh();
      expect(
        () => session.clock.advance(const Duration(milliseconds: 20),
            (_, __) => throw StateError('staged simulation failure')),
        throwsStateError,
      );
      session.clock.stop();
      final report = session.captureEvidence();
      final clock = section(report, 'clock');
      expect(clock['completedSteps'], 0);
      expect(clock['pendingSteps'], 1);
      expect(clock['catchUpLimitHits'], 0);
      expect(clock['workloadValid'], isFalse);
      expect(clock['stopped'], isTrue);
      expect(jsonDecode(jsonEncode(report)), equals(report));
      await expectStorageUnchanged();
    });

    test('enabled session starts fresh with isolated persistence managers',
        () async {
      final session = await fresh();
      expect(session.isDisposed, isFalse);
      expect(session.engine.wallet.balance, 0);
      expect(session.engine.shield.isPending, isFalse);
      expect(session.engine.shield.isActive, isFalse);
      expect(session.engine.isMuted, isFalse);
      expect(session.engine.leaderboard.entries, isEmpty);
      expect(session.engine.wallet.persistenceEnabled, isFalse);
      expect(session.engine.shield.persistenceEnabled, isFalse);
      expect(session.engine.dailyReward.persistenceEnabled, isFalse);
      expect(session.engine.audio.persistenceEnabled, isFalse);
      expect(session.engine.leaderboard.persistenceEnabled, isFalse);
      expect(session.gameState.framesSinceStart, 0);
      expect(session.gameState.debugLogs, isEmpty);
      expect(session.spawner.totalPops, 0);
      expect(session.debug.events, isEmpty);
      expect(session.debug.frame, 0);
      await expectStorageUnchanged();
    });

    test('sessions own distinct components from each other and normal play',
        () async {
      final normalEngine = TJEngine();
      await normalEngine.loadAll();
      final normalState = GameState();
      final normalSpawner = BalloonSpawner();
      final normalDebug = DebugController();
      addTearDown(normalDebug.dispose);
      final first = await fresh();
      final second = await fresh();
      expect(first.engine, isNot(same(second.engine)));
      expect(first.gameState, isNot(same(second.gameState)));
      expect(first.spawner, isNot(same(second.spawner)));
      expect(first.debug, isNot(same(second.debug)));
      expect(first.engine, isNot(same(normalEngine)));
      expect(first.gameState, isNot(same(normalState)));
      expect(first.spawner, isNot(same(normalSpawner)));
      expect(first.debug, isNot(same(normalDebug)));
      final normalLogs = normalState.debugLogs;
      await first.engine.wallet.addCoins(100);
      first.gameState.framesSinceStart = 42;
      first.gameState.log('benchmark only');
      first.spawner.totalPops = 12;
      first.debug.tick(42);
      first.debug.log('qa', 'benchmark only');
      expect(second.engine.wallet.balance, 0);
      expect(second.gameState.framesSinceStart, 0);
      expect(second.gameState.debugLogs, isEmpty);
      expect(second.spawner.totalPops, 0);
      expect(second.debug.events, isEmpty);
      expect(second.debug.frame, 0);
      expect(normalEngine.wallet.balance, 4720);
      expect(normalState.debugLogs, normalLogs);
      expect(normalSpawner.totalPops, 0);
      expect(normalDebug.events, isEmpty);
      await expectStorageUnchanged();
    });

    test('session seed reproduces spawn traces without touching player storage',
        () async {
      final first = await fresh();
      final second = await fresh();
      final normalSpawner = BalloonSpawner();
      expect(QaBenchmarkSession.spawnSeed, 45001);
      expect(first.spawner.benchmarkSeed, 45001);
      expect(second.spawner.benchmarkSeed, 45001);
      expect(first.spawner, isNot(same(second.spawner)));
      expect(normalSpawner.benchmarkSeed, isNull);

      final a = replay(first.spawner, progress: true);
      expect(second.spawner.totalPops, 0);
      final b = replay(second.spawner, progress: true);
      expect(a.events, equals(b.events));
      expect(a.thresholds, equals(b.thresholds));
      expect(a.events.map((event) => event[1]).toSet(),
          equals({1, 2, 3, 4}));
      await expectStorageUnchanged();

      first.dispose();
      second.dispose();
      final reopened = await fresh();
      expect(reopened.spawner.benchmarkSeed, 45001);
      expect(reopened.spawner.totalPops, 0);
      final c = replay(reopened.spawner, progress: true);
      expect(c.events, equals(a.events));
      expect(c.thresholds, equals(a.thresholds));
      expect(normalSpawner.totalPops, 0);
      expect(normalSpawner.benchmarkSeed, isNull);
      reopened.dispose();
      await expectStorageUnchanged();
    });

    void expectFreshClock(QaBenchmarkSession session) {
      expect(session.clock.completedSteps, 0);
      expect(session.clock.pendingSteps, 0);
      expect(session.clock.elapsedMilliseconds, 0);
      expect(session.clock.catchUpLimitHits, 0);
      expect(session.clock.workloadValid, isTrue);
    }

    test('session identity policies remain isolated across stop and disposal', () async {
      final legacy = await fresh();
      final numbered = await QaBenchmarkSession.create(
        targetSteps: 2,
        frameIdentity: QaBenchmarkFrameIdentity.engineFrameNumber,
      );
      sessions.add(numbered);
      final a = legacy.frameOwnership;
      final b = numbered.frameOwnership;
      expect(a.identity, QaBenchmarkFrameIdentity.schedulerTimestamp);
      expect(b.identity, QaBenchmarkFrameIdentity.engineFrameNumber);
      expect(a, isNot(same(b)));
      final empty = b.reportFields;
      final legacySnapshot = legacy.captureEvidence();
      expect(a.registerObservedFrame(
          schedulerTimestampUs: 100000, engineFrameNumber: 41), isTrue);
      expect(b.registerObservedFrame(
          schedulerTimestampUs: 100000, engineFrameNumber: 43), isTrue);
      expect(b.registerObservedFrame(
          schedulerTimestampUs: 116667, engineFrameNumber: 47), isTrue);
      final aBefore = a.reportFields;
      expect(b.acceptObservedTiming(
          vsyncStartUs: 100000, engineFrameNumber: 41), isFalse);
      expect(b.acceptObservedTiming(
          vsyncStartUs: 99999, engineFrameNumber: 43), isTrue);
      expect(a.reportFields, equals(aBefore));
      numbered.clock.advance(const Duration(milliseconds: 50), (_, __) {});
      expect(numbered.clock.targetReached, isTrue);
      expect(b.isFrozen, isFalse);
      b.seal();
      expect(b.acceptObservedTiming(
          vsyncStartUs: 100000, engineFrameNumber: 47), isTrue);
      expect(b.reportFields['matchedAfterSeal'], 1);
      numbered.dispose();
      final frozen = b.reportFields;
      expect(b.identity, QaBenchmarkFrameIdentity.engineFrameNumber);
      expect(frozen['allRegisteredMatched'], isTrue);
      expect(frozen['receiptFrozen'], isTrue);
      expect(b.acceptObservedTiming(
          vsyncStartUs: 116667, engineFrameNumber: 47), isFalse);
      expect(b.reportFields, equals(frozen));
      expect(a.reportFields, equals(aBefore));
      expect(a.acceptObservedTiming(
          vsyncStartUs: 100000, engineFrameNumber: -1), isTrue);
      expect(a.isSealed, isFalse);
      expect(legacy.clock.isStopped, isFalse);
      expect(legacy.captureEvidence(), equals(legacySnapshot));
      final reopened = await QaBenchmarkSession.create(
          frameIdentity: QaBenchmarkFrameIdentity.engineFrameNumber);
      sessions.add(reopened);
      final c = reopened.frameOwnership;
      expect(c, isNot(same(b)));
      expect(c.identity, QaBenchmarkFrameIdentity.engineFrameNumber);
      expect(c.reportFields, equals(empty));
      expect(c.acceptObservedTiming(
          vsyncStartUs: 100000, engineFrameNumber: 47), isFalse);
      expect(c.registerObservedFrame(
          schedulerTimestampUs: 150001, engineFrameNumber: 51), isTrue);
      expect(c.acceptObservedTiming(
          vsyncStartUs: 133334, engineFrameNumber: 51), isTrue);
      expect(b.reportFields, equals(frozen));
      expect(reopened.clock.isStopped, isFalse);
      await expectStorageUnchanged();
    });

    test('benchmark sessions own independent frame timing trackers', () async {
      final first = await QaBenchmarkSession.create(
          autoTapMode: AutoTapMode.clean, targetSteps: 2);
      sessions.add(first);
      final second = await fresh();
      final a = first.frameOwnership;
      final b = second.frameOwnership;
      expect(a, isNot(same(b)));
      final empty = a.reportFields;
      expect(b.reportFields, equals(empty));
      expect(a.isSealed, isFalse);
      expect(a.isFrozen, isFalse);
      expect(a.pendingCount, 0);

      // Distinct synthetic timestamps represent separate gameplay frames.
      expect(a.registerFrame(100000), isTrue);
      expect(a.registerFrame(116667), isTrue);
      expect(b.reportFields, equals(empty));
      expect(b.registerFrame(200000), isTrue);
      expect(b.acceptTiming(100000), isFalse);
      expect(a.acceptTiming(200000), isFalse);
      expect(a.acceptTiming(100000), isTrue);
      expect(a.pendingCount, 1);
      expect(b.pendingCount, 1);

      // Simulation completion alone does not freeze timing receipt.
      first.clock.advance(const Duration(milliseconds: 50), (_, __) {});
      expect(first.clock.targetReached, isTrue);
      expect(a.isFrozen, isFalse);
      a.seal();
      expect(a.acceptTiming(116667), isTrue);
      expect(a.reportFields['matchedAfterSeal'], 1);
      expect(a.reportFields['allRegisteredMatched'], isTrue);
      expect(b.isSealed, isFalse);
      expect(b.acceptTiming(200000), isTrue);
      expect(b.reportFields['matchedAfterSeal'], 0);
      expect(second.clock.completedSteps, 0);
      expect(second.clock.isStopped, isFalse);
      expect(empty['registeredFrames'], 0);
      await expectStorageUnchanged();
    });

    test('benchmark disposal freezes frame ownership and fresh reopen stays clean',
        () async {
      final first = await fresh();
      final other = await fresh();
      final tracker = first.frameOwnership;
      final initial = tracker.reportFields;
      expect(tracker.registerFrame(100000), isTrue);
      expect(tracker.registerFrame(116667), isTrue);
      expect(tracker.registerFrame(133334), isTrue);
      expect(tracker.acceptTiming(100000), isTrue);
      tracker.seal();
      expect(tracker.acceptTiming(116667), isTrue);
      expect(other.frameOwnership.registerFrame(200000), isTrue);
      final otherBefore = other.frameOwnership.reportFields;
      final before = tracker.reportFields;

      first.dispose();
      final frozen = tracker.reportFields;
      expect(first.isDisposed, isTrue);
      expect(first.clock.isStopped, isTrue);
      expect(tracker.isSealed, isTrue);
      expect(tracker.isFrozen, isTrue);
      expect(frozen, equals({
        ...before,
        'receiptFrozen': true,
      }));
      expect(frozen['pendingFrames'], 1);
      expect(frozen['matchedFrames'], 2);
      expect(frozen['matchedAfterSeal'], 1);
      expect(frozen['allRegisteredMatched'], isFalse);
      expect(tracker.acceptTiming(133334), isFalse);
      expect(tracker.acceptTiming(999999), isFalse);
      expect(tracker.registerFrame(150001), isFalse);
      first.dispose();
      expect(tracker.reportFields, equals(frozen));
      expect(before['receiptFrozen'], isFalse);
      expect(() => frozen['pendingFrames'] = 0, throwsUnsupportedError);

      final reopened = await fresh();
      expect(reopened.frameOwnership, isNot(same(tracker)));
      expect(reopened.frameOwnership, isNot(same(other.frameOwnership)));
      expect(reopened.frameOwnership.reportFields, equals(initial));
      expect(reopened.frameOwnership.acceptTiming(133334), isFalse);
      expect(reopened.frameOwnership.registerFrame(300000), isTrue);
      expect(reopened.frameOwnership.acceptTiming(300000), isTrue);
      expect(reopened.frameOwnership.reportFields['matchedFrames'], 1);
      expect(other.frameOwnership.reportFields, equals(otherBefore));
      expect(other.frameOwnership.acceptTiming(200000), isTrue);
      expect(other.frameOwnership.isFrozen, isFalse);
      expect(other.clock.isStopped, isFalse);
      expect(tracker.reportFields, equals(frozen));
      await expectStorageUnchanged();
    });

    test('fresh sessions own distinct clocks with zero timing state', () async {
      final first = await fresh();
      final second = await fresh();
      expect(first.clock, isNot(same(second.clock)));
      expectFreshClock(first);
      expectFreshClock(second);
      expect(first.clock.advance(const Duration(microseconds: 16666),
          (_, __) => fail('unexpected step')), 0);
      expect(second.clock.advance(const Duration(microseconds: 1),
          (_, __) => fail('shared fractional time')), 0);
      expect(first.clock.advance(const Duration(microseconds: 1),
          (_, index) => expect(index, 1)), 1);
      expect(first.clock.completedSteps, 1);
      expectFreshClock(second);
      await expectStorageUnchanged();
    });

    test('session clock advancement overload and reset remain isolated',
        () async {
      final first = await fresh();
      final second = await fresh();
      expect(first.clock.advance(const Duration(milliseconds: 200),
          (_, __) {}), 4);
      expect(first.clock.pendingSteps, 8);
      expect(first.clock.catchUpLimitHits, 1);
      expect(first.clock.workloadValid, isFalse);
      expectFreshClock(second);
      final indices = <int>[];
      expect(second.clock.advance(const Duration(milliseconds: 50),
          (_, index) => indices.add(index)), 3);
      expect(indices, [1, 2, 3]);
      expect(second.clock.elapsedMilliseconds, 50);
      expect(second.clock.workloadValid, isTrue);
      expect(first.clock.pendingSteps, 8);
      expect(first.clock.completedSteps, 4);
      first.clock.reset();
      expectFreshClock(first);
      expect(second.clock.completedSteps, 3);
      expect(second.clock.elapsedMilliseconds, 50);
      expect(second.clock.pendingSteps, 0);
      expect(second.clock.catchUpLimitHits, 0);
      expect(second.clock.workloadValid, isTrue);
      await expectStorageUnchanged();
    });

    test('a failed simulation callback cannot invalidate another session',
        () async {
      final first = await fresh();
      final second = await fresh();
      final failure = StateError('synthetic session callback failure');
      expect(
        () => first.clock.advance(const Duration(milliseconds: 50),
            (_, index) {
          if (index == 2) throw failure;
        }),
        throwsA(same(failure)),
      );
      expect(first.clock.completedSteps, 1);
      expect(first.clock.pendingSteps, 2);
      expect(first.clock.workloadValid, isFalse);
      expect(() => first.clock.advance(Duration.zero, (_, __) {}),
          throwsStateError);
      expectFreshClock(second);
      expect(second.clock.advance(const Duration(milliseconds: 50),
          (_, __) {}), 3);
      expect(second.clock.workloadValid, isTrue);
      expect(first.clock.workloadValid, isFalse);
      expect(first.clock.completedSteps, 1);
      await expectStorageUnchanged();
    });

    test('closing and reopening sessions preserves independent clock boundaries',
        () async {
      final first = await fresh();
      final second = await fresh();
      first.clock.advance(const Duration(microseconds: 200001), (_, __) {});
      second.clock.advance(const Duration(milliseconds: 60), (_, __) {});
      expect(first.clock.workloadValid, isFalse);
      expect(first.clock.pendingSteps, 8);
      expect(second.clock.completedSteps, 3);
      first.dispose();
      expect(first.isDisposed, isTrue);
      expect(second.isDisposed, isFalse);
      expect(second.clock.advance(const Duration(milliseconds: 7),
          (_, index) => expect(index, 4)), 1);
      expect(second.clock.completedSteps, 4);
      expect(second.clock.workloadValid, isTrue);
      final reopened = await fresh();
      expect(reopened.clock, isNot(same(first.clock)));
      expect(reopened.clock, isNot(same(second.clock)));
      expectFreshClock(reopened);
      expect(reopened.clock.advance(const Duration(microseconds: 16666),
          (_, __) => fail('inherited fractional time')), 0);
      expect(reopened.clock.advance(const Duration(microseconds: 1),
          (_, index) => expect(index, 1)), 1);
      expect(reopened.clock.completedSteps, 1);
      expect(second.clock.completedSteps, 4);
      expect(second.clock.workloadValid, isTrue);
      reopened.dispose();
      expect(second.clock.advance(const Duration(milliseconds: 17),
          (_, index) => expect(index, 5)), 1);
      expect(second.clock.completedSteps, 5);
      await expectStorageUnchanged();
    });

    test('disposing a session releases its notifier and is idempotent',
        () async {
      final session = await fresh();
      var notifications = 0;
      session.debug.addListener(() => notifications++);
      session.debug.log('qa', 'before disposal');
      expect(notifications, 1);
      session.dispose();
      expect(session.isDisposed, isTrue);
      expect(() => session.debug.addListener(() {}), throwsFlutterError);
      expect(session.dispose, returnsNormally);
      await expectStorageUnchanged();
    });

    test('disposing one session leaves another usable and fresh reopen clean',
        () async {
      final first = await fresh();
      final second = await fresh();
      await first.engine.wallet.addCoins(100);
      first.gameState.log('old evidence');
      first.spawner.totalPops = 12;
      first.debug.log('qa', 'old evidence');
      first.dispose();
      expect(second.isDisposed, isFalse);
      var notifications = 0;
      second.debug.addListener(() => notifications++);
      second.debug.log('qa', 'still alive');
      expect(notifications, 1);
      await second.engine.wallet.addCoins(25);
      final reopened = await fresh();
      expect(reopened.isDisposed, isFalse);
      expect(reopened.engine.wallet.balance, 0);
      expect(reopened.gameState.debugLogs, isEmpty);
      expect(reopened.spawner.totalPops, 0);
      expect(reopened.debug.events, isEmpty);
      expect(second.engine.wallet.balance, 25);
      expect(second.debug.events.single.message, 'still alive');
      await expectStorageUnchanged();
    });

    test('disposing a fresh session stops its clock without adding time',
        () async {
      final session = await fresh();
      expect(session.clock.isStopped, isFalse);
      session.dispose();
      session.dispose();
      expect(session.isDisposed, isTrue);
      expect(session.clock.isStopped, isTrue);
      expect(session.clock.advance(const Duration(seconds: 1),
          (_, __) => fail('disposed session executed a step')), 0);
      expectFreshClock(session);
      await expectStorageUnchanged();
    });

    test('disposal preserves timing evidence and catch-up invalidity', () async {
      final session = await fresh();
      final clock = session.clock;
      expect(clock.advance(const Duration(milliseconds: 200), (_, __) {}), 4);
      session.dispose();
      expect(clock.isStopped, isTrue);
      for (final delta in [Duration.zero, const Duration(seconds: 1)]) {
        expect(clock.advance(delta, (_, __) => fail('disposed clock advanced')),
            0);
      }
      session.dispose();
      expect(clock.completedSteps, 4);
      expect(clock.elapsedMilliseconds, 66);
      expect(clock.pendingSteps, 8);
      expect(clock.catchUpLimitHits, 1);
      expect(clock.workloadValid, isFalse);
      await expectStorageUnchanged();
    });

    test('disposal during a step counts that step and stops the batch',
        () async {
      final session = await fresh();
      final clock = session.clock;
      final indices = <int>[];
      expect(
        clock.advance(const Duration(microseconds: 66667), (_, index) {
          indices.add(index);
          if (index == 2) session.dispose();
        }),
        2,
      );
      expect(indices, [1, 2]);
      expect(session.isDisposed, isTrue);
      expect(clock.isStopped, isTrue);
      expect(clock.completedSteps, 2);
      expect(clock.elapsedMilliseconds, 33);
      expect(clock.pendingSteps, 2);
      expect(clock.workloadValid, isTrue);
      expect(clock.advance(Duration.zero, (_, __) => fail('unexpected step')),
          0);
      await expectStorageUnchanged();
    });

    test('disposal preserves a failed step and its non-retry contract', () async {
      final session = await fresh();
      final clock = session.clock;
      final failure = StateError('synthetic disposal failure');
      expect(
        () => clock.advance(const Duration(milliseconds: 50), (_, index) {
          if (index == 2) {
            session.dispose();
            throw failure;
          }
        }),
        throwsA(same(failure)),
      );
      expect(session.isDisposed, isTrue);
      expect(clock.isStopped, isTrue);
      expect(clock.completedSteps, 1);
      expect(clock.pendingSteps, 2);
      expect(clock.elapsedMilliseconds, 16);
      expect(clock.workloadValid, isFalse);
      expect(() => clock.advance(Duration.zero, (_, __) {}), throwsStateError);
      await expectStorageUnchanged();
    });

    test('disposing a session does not stop another or a fresh replacement',
        () async {
      final first = await fresh();
      final second = await fresh();
      first.clock.advance(const Duration(milliseconds: 50), (_, __) {});
      second.clock.advance(const Duration(microseconds: 16666), (_, __) {});
      first.dispose();
      expect(first.clock.isStopped, isTrue);
      expect(first.clock.completedSteps, 3);
      expect(second.clock.isStopped, isFalse);
      expect(second.clock.advance(const Duration(microseconds: 1),
          (_, index) => expect(index, 1)), 1);
      final reopened = await fresh();
      expect(reopened.clock.isStopped, isFalse);
      expectFreshClock(reopened);
      expect(reopened.clock.advance(const Duration(microseconds: 16666),
          (_, __) => fail('inherited fractional time')), 0);
      expect(reopened.clock.advance(const Duration(microseconds: 1),
          (_, index) => expect(index, 1)), 1);
      expect(first.clock.completedSteps, 3);
      expect(first.clock.isStopped, isTrue);
      expect(second.clock.completedSteps, 1);
      expect(second.clock.isStopped, isFalse);
      await expectStorageUnchanged();
    });

    // Mount the real gameplay widget without enabling benchmark navigation.
    Widget benchmarkGame(
      QaBenchmarkSession session, {
      bool enabled = true,
      VoidCallback? onMainMenu,
    }) {
      return MaterialApp(
        home: TickerMode(
          enabled: enabled,
          child: GameScreen(
            key: const ValueKey('mounted-benchmark-game'),
            engine: session.engine,
            gameState: session.gameState,
            spawner: session.spawner,
            benchmarkSession: session,
            onRequestDebug: () {},
            onMainMenu: onMainMenu ?? () {},
          ),
        ),
      );
    }

    void expectMountedSteps(QaBenchmarkSession session, int steps) {
      expect(session.clock.completedSteps, steps);
      expect(session.clock.elapsedMilliseconds, steps * 1000 ~/ 60);
      expect(session.engine.difficulty.elapsed, closeTo(steps / 60, 1e-9));
      expect(session.gameState.framesSinceStart, steps);
      expect(session.clock.pendingSteps, 0);
      expect(session.clock.catchUpLimitHits, 0);
      expect(session.clock.workloadValid, isTrue);
      expect(session.gameState.autoTapEnabled, isFalse);
    }

    test('owned timing aggregation admits only valid matched frames', () async {
      final session = await QaBenchmarkSession.create(
        frameIdentity: QaBenchmarkFrameIdentity.engineFrameNumber,
      );
      sessions.add(session);
      final tracker = session.frameOwnership;
      for (final id in [41, 43, 47, 49]) {
        expect(tracker.registerObservedFrame(
            schedulerTimestampUs: id, engineFrameNumber: id), isTrue);
      }
      final first = timing_fixture.frame(
          number: 41, wait: 1000, build: 2000, queue: 1000, raster: 18000);
      final foreign = timing_fixture.frame(
          number: 42, wait: 1000, build: 2000, queue: 1000, raster: 90000);
      final invalid = timing_fixture.frame(
          number: 43, wait: 1000, build: 2000, queue: -1, raster: 18000);
      final late = timing_fixture.frame(
          number: 47, wait: 1000, build: 4000, queue: 1000, raster: 22000);
      expect(session.acceptFrameTiming(first), isTrue);
      expect(session.acceptFrameTiming(first), isFalse);
      expect(session.acceptFrameTiming(foreign), isFalse);
      expect(session.acceptFrameTiming(invalid), isTrue);
      final beforeSeal = session.ownedFrameTimingReport;
      expect(beforeSeal['sampleCount'], 1);
      expect(beforeSeal['receiptFrozen'], isFalse);
      tracker.seal();
      expect(session.acceptFrameTiming(late), isTrue);
      expect(session.acceptFrameTiming(late), isFalse);
      tracker.freeze();
      final frozen = session.ownedFrameTimingReport;
      expect(frozen['scope'], 'matchedEngineFrames');
      expect(frozen['receiptFrozen'], isTrue);
      expect(frozen['matchedTimingReceipts'], 3);
      expect(frozen['sampleCount'], 2);
      expect(frozen['invalidPhaseOrderCount'], 1);
      expect(frozen['flutterFrameTiming'],
          contains('qaFlutterTimingAverageRasterMs: 20.00'));
      expect(frozen['flutterFrameTiming'],
          contains('qaFlutterTimingAverageBuildMs: 3.00'));
      expect(frozen['framePhaseSlow'],
          contains('qaFramePhaseSampleCount: 2'));
      expect(tracker.pendingCount, 1);
      expect(tracker.reportFields['matchedAfterSeal'], 1);
      final tooLate = timing_fixture.frame(
          number: 49, wait: 1000, build: 2000, queue: 1000, raster: 50000);
      expect(session.acceptFrameTiming(tooLate), isFalse);
      expect(session.ownedFrameTimingReport, equals(frozen));
      expect(beforeSeal['sampleCount'], 1);
      session.dispose();
      expect(session.acceptFrameTiming(first), isFalse);
      expect(session.ownedFrameTimingReport, equals(frozen));
      final freshSession = await QaBenchmarkSession.create(
        frameIdentity: QaBenchmarkFrameIdentity.engineFrameNumber,
      );
      sessions.add(freshSession);
      expect(freshSession.ownedFrameTimingReport['sampleCount'], 0);
      expect(freshSession.ownedFrameTimingReport['receiptFrozen'], isFalse);
      await expectStorageUnchanged();
    });

    testWidgets('mounted engine identity receipt rejects timestamp-only matches',
        (tester) async {
      final session = await QaBenchmarkSession.create(
        targetSteps: 3,
        frameIdentity: QaBenchmarkFrameIdentity.engineFrameNumber,
      );
      sessions.add(session);
      final tracker = session.frameOwnership;
      await tester.pumpWidget(benchmarkGame(session));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expectMountedSteps(session, 1);
      expect(tracker.identity, QaBenchmarkFrameIdentity.engineFrameNumber);

      // Automated widget pumps do not expose a writable engine frameData.
      // Seed two explicit fixture IDs in the real session-owned tracker.
      // This exercises GameScreen's actual receipt callback, not native
      // engine frame registration or proof of device timestamp agreement.
      final currentId = tester.platformDispatcher.frameData.frameNumber;
      final firstId = currentId + 1000000;
      final finalId = firstId + 2;
      expect(tracker.registerObservedFrame(
          schedulerTimestampUs: firstId, engineFrameNumber: firstId), isTrue);
      expect(tracker.registerObservedFrame(
          schedulerTimestampUs: finalId, engineFrameNumber: finalId), isTrue);
      final reportTimings = tester.platformDispatcher.onReportTimings!;
      final stats = session.gameState.qaFlutterFrameTimingStats!;
      final samplesBefore = stats.samples;
      final before = tracker.reportFields;
      final correct = timing_fixture.frame(
          number: firstId, wait: 1000, build: 2000, queue: 1000,
          raster: 18000, start: firstId + 100);
      final foreign = timing_fixture.frame(
          number: firstId + 1, wait: 1000, build: 2000, queue: 1000,
          raster: 18000, start: firstId);
      final unavailable = timing_fixture.frame(
          number: -1, wait: 1000, build: 2000, queue: 1000,
          raster: 18000, start: finalId);
      reportTimings([foreign, unavailable, correct, correct]);
      expect(tracker.reportFields['matchedFrames'],
          (before['matchedFrames'] as int) + 1);
      expect(tracker.reportFields['unmatchedTimings'],
          (before['unmatchedTimings'] as int) + 3);
      expect(stats.samples, samplesBefore + 4);
      expect(session.ownedFrameTimingReport['sampleCount'],
          tracker.reportFields['matchedFrames']);
      await tester.pump(const Duration(milliseconds: 40));
      expect(session.clock.completedSteps, 3);
      expect(session.clock.targetReached, isTrue);
      expect(tracker.isSealed, isTrue);
      expect(tracker.isFrozen, isFalse);
      final beforeLate = tracker.reportFields;
      final samplesAtStop = stats.samples;
      final late = timing_fixture.frame(
          number: finalId, wait: 1000, build: 2000, queue: 1000,
          raster: 18000, start: finalId + 100);
      reportTimings([late]);
      expect(tracker.reportFields['matchedFrames'],
          (beforeLate['matchedFrames'] as int) + 1);
      expect(tracker.reportFields['matchedAfterSeal'],
          (beforeLate['matchedAfterSeal'] as int) + 1);
      expect(stats.samples, samplesAtStop);
      expect(session.ownedFrameTimingReport['sampleCount'],
          tracker.reportFields['matchedFrames']);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tracker.isFrozen, isTrue);
      final frozen = tracker.reportFields;
      final frozenOwned = session.ownedFrameTimingReport;
      reportTimings([late, foreign]);
      expect(session.ownedFrameTimingReport, equals(frozenOwned));
      expect(tracker.reportFields, equals(frozen));
      expect(session.clock.completedSteps, 3);
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('mounted frame ownership matches receipt through final gameplay frame',
        (tester) async {
      final session = await QaBenchmarkSession.create(targetSteps: 3);
      sessions.add(session);
      final tracker = session.frameOwnership;
      await tester.pumpWidget(benchmarkGame(session));
      await tester.pump();
      expectMountedSteps(session, 0);
      final before = tracker.reportFields;
      await tester.pump(const Duration(milliseconds: 20));
      expectMountedSteps(session, 1);
      final firstStamp =
          tester.binding.currentSystemFrameTimeStamp.inMicroseconds;
      expect(tracker.reportFields['registeredFrames'],
          (before['registeredFrames'] as int) + 1);
      final reportTimings = tester.platformDispatcher.onReportTimings!;
      final stats = session.gameState.qaFlutterFrameTimingStats!;
      final samplesBefore = stats.samples;
      final receiptBefore = tracker.reportFields;
      final first = timing_fixture.frame(
          number: 1, wait: 1000, build: 2000, queue: 1000,
          raster: 18000, start: firstStamp);
      final unrelated = timing_fixture.frame(
          number: 2, wait: 1000, build: 2000, queue: 1000,
          raster: 18000, start: firstStamp + 1);
      reportTimings([first, unrelated, first]);
      expect(tracker.reportFields['matchedFrames'],
          (receiptBefore['matchedFrames'] as int) + 1);
      expect(tracker.reportFields['unmatchedTimings'],
          (receiptBefore['unmatchedTimings'] as int) + 2);
      // Ownership is parallel instrumentation, not a legacy timing filter.
      expect(stats.samples, samplesBefore + 3);

      final beforeFinal = tracker.reportFields;
      await tester.pump(const Duration(milliseconds: 40));
      expect(session.clock.completedSteps, 3);
      expect(session.clock.targetReached, isTrue);
      expect(session.clock.isStopped, isTrue);
      expect(tracker.isSealed, isTrue);
      expect(tracker.isFrozen, isFalse);
      expect(tracker.reportFields['registeredFrames'],
          (beforeFinal['registeredFrames'] as int) + 1);
      final finalStamp =
          tester.binding.currentSystemFrameTimeStamp.inMicroseconds;
      final finalTiming = timing_fixture.frame(
          number: 3, wait: 1000, build: 2000, queue: 1000,
          raster: 18000, start: finalStamp);
      final beforeLate = tracker.reportFields;
      final samplesAtStop = stats.samples;
      reportTimings([finalTiming]);
      expect(tracker.reportFields['matchedFrames'],
          (beforeLate['matchedFrames'] as int) + 1);
      expect(tracker.reportFields['matchedAfterSeal'],
          (beforeLate['matchedAfterSeal'] as int) + 1);
      expect(stats.samples, samplesAtStop);
      final registrations = tracker.reportFields['registeredFrames'];
      await tester.pump(const Duration(milliseconds: 50));
      expect(tracker.reportFields['registeredFrames'], registrations);
      expect(session.clock.completedSteps, 3);

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tracker.isFrozen, isTrue);
      final frozen = tracker.reportFields;
      reportTimings([finalTiming, unrelated]);
      expect(tracker.reportFields, equals(frozen));
      expect(stats.samples, samplesAtStop);
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('mounted frame ownership excludes muted and paused registration',
        (tester) async {
      final session = await fresh();
      final tracker = session.frameOwnership;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      Future<void> nativeLifecycle(String method) async {
        await messenger.handlePlatformMessage(
          'com.cube23.balloonburst/lifecycle',
          const StandardMethodCodec().encodeMethodCall(MethodCall(method)),
          (_) {},
        );
      }

      await tester.pumpWidget(benchmarkGame(session, enabled: false));
      await tester.pump(const Duration(seconds: 4));
      expectMountedSteps(session, 0);
      expect(tracker.reportFields['registeredFrames'], 0);
      await tester.pumpWidget(benchmarkGame(session));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expectMountedSteps(session, 3);
      final activeStamp =
          tester.binding.currentSystemFrameTimeStamp.inMicroseconds;
      final activeCount = tracker.reportFields['registeredFrames'] as int;
      expect(activeCount, greaterThan(0));

      await nativeLifecycle('nativePause');
      await tester.pump(const Duration(seconds: 3));
      expectMountedSteps(session, 3);
      expect(tracker.reportFields['registeredFrames'], activeCount);
      expect(tracker.isSealed, isFalse);
      final beforeReceipt = tracker.reportFields;
      final stats = session.gameState.qaFlutterFrameTimingStats!;
      final samples = stats.samples;
      tester.platformDispatcher.onReportTimings!([
        timing_fixture.frame(
            number: 1, wait: 1000, build: 2000, queue: 1000,
            raster: 18000, start: activeStamp),
      ]);
      expect(tracker.reportFields['matchedFrames'],
          (beforeReceipt['matchedFrames'] as int) + 1);
      expect(tracker.reportFields['matchedAfterSeal'], 0);
      expect(stats.samples, samples);

      await nativeLifecycle('nativeResumeSilent');
      await tester.pump();
      expectMountedSteps(session, 3);
      await tester.pump(const Duration(milliseconds: 50));
      expectMountedSteps(session, 6);
      expect(tracker.reportFields['registeredFrames'], greaterThan(activeCount));
      expect(tracker.isSealed, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tracker.isFrozen, isTrue);
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    for (final pausedAtStop in [false, true]) {
      testWidgets(
          'operator stop freezes active diagnostics and admits late owned timings '
          '(paused=$pausedAtStop)', (tester) async {
        final session = await fresh();
        final tracker = session.frameOwnership;
        final audioBefore = AudioPlayerService.diagnosticSummary;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        Future<void> nativeLifecycle(String method) async {
          await messenger.handlePlatformMessage(
            'com.cube23.balloonburst/lifecycle',
            const StandardMethodCodec().encodeMethodCall(MethodCall(method)),
            (_) {},
          );
        }

        await tester.pumpWidget(benchmarkGame(session));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        final firstStamp =
            tester.binding.currentSystemFrameTimeStamp.inMicroseconds;
        await tester.pump(const Duration(milliseconds: 30));
        final secondStamp =
            tester.binding.currentSystemFrameTimeStamp.inMicroseconds;
        expectMountedSteps(session, 3);
        final stats = session.gameState.qaFlutterFrameTimingStats!;
        final gaps = session.gameState.qaFrameGapStats!;
        final reportTimings = tester.platformDispatcher.onReportTimings!;
        final observer = tester.state(find.byType(GameScreen))
            as WidgetsBindingObserver;
        if (pausedAtStop) {
          await nativeLifecycle('nativePause');
          await tester.pump(const Duration(milliseconds: 20));
          expectMountedSteps(session, 3);
        }

        final before = session.captureEvidence();
        final ownershipBefore = tracker.reportFields;
        final gapsBefore = gaps.reportFields;
        final timingsBefore = stats.reportFields;
        final samplesBefore = stats.samples;
        expect(tracker.isSealed, isFalse);
        expect(tracker.isFrozen, isFalse);
        session.clock.stop();
        final stopped = session.captureEvidence();
        expect(stopped, equals({
          ...before,
          'clock': {...section(before, 'clock'), 'stopped': true},
        }));

        // Receipt can arrive before another ticker callback sees the stop.
        final lateFirst = timing_fixture.frame(
            number: 1, wait: 1000, build: 2000, queue: 1000,
            raster: 18000, start: firstStamp);
        reportTimings([lateFirst]);
        expect(tracker.isSealed, isTrue);
        expect(tracker.isFrozen, isFalse);
        expect(tracker.reportFields['matchedFrames'],
            (ownershipBefore['matchedFrames'] as int) + 1);
        expect(tracker.reportFields['matchedAfterSeal'],
            (ownershipBefore['matchedAfterSeal'] as int) + 1);
        expect(stats.samples, samplesBefore);

        // Neither native nor Flutter lifecycle transitions may resume
        // a stopped workload, even when the stop occurred during pause.
        await nativeLifecycle('nativeResume');
        await nativeLifecycle('nativeResumeSilent');
        await nativeLifecycle('nativePause');
        observer.didChangeAppLifecycleState(AppLifecycleState.paused);
        observer.didChangeAppLifecycleState(AppLifecycleState.resumed);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(seconds: 2));
        expectMountedSteps(session, 3);
        expect(session.clock.isStopped, isTrue);
        expect(session.engine.runLifecycle.state, RunState.running);
        expect(tracker.reportFields['registeredFrames'],
            ownershipBefore['registeredFrames']);
        expect(gaps.reportFields, gapsBefore);
        expect(stats.reportFields, timingsBefore);
        expect(session.captureEvidence(), equals(stopped));

        final lateSecond = timing_fixture.frame(
            number: 2, wait: 1000, build: 2000, queue: 1000,
            raster: 18000, start: secondStamp);
        final unrelated = timing_fixture.frame(
            number: 3, wait: 1000, build: 2000, queue: 1000,
            raster: 18000, start: secondStamp + 1);
        reportTimings([lateSecond, unrelated, lateFirst]);
        expect(tracker.reportFields['matchedFrames'],
            (ownershipBefore['matchedFrames'] as int) + 2);
        expect(tracker.reportFields['matchedAfterSeal'],
            (ownershipBefore['matchedAfterSeal'] as int) + 2);
        expect(tracker.reportFields['unmatchedTimings'],
            (ownershipBefore['unmatchedTimings'] as int) + 2);
        expect(tracker.pendingCount,
            (ownershipBefore['pendingFrames'] as int) - 2);
        expect(stats.reportFields, timingsBefore);
        expect(session.captureEvidence(), equals(stopped));

        await tester.pumpWidget(const SizedBox.shrink());
        expect(tracker.isFrozen, isTrue);
        final frozen = tracker.reportFields;
        reportTimings([lateSecond, unrelated]);
        expect(tracker.reportFields, equals(frozen));
        expect(session.captureEvidence(), equals(stopped));
        expect(AudioPlayerService.diagnosticSummary, audioBefore);
        expect(tester.takeException(), isNull);
        await expectStorageUnchanged();
      });
    }

    testWidgets('mounted bounded gameplay stops at exact endpoint across schedules',
        (tester) async {
      const target = 181;
      final audioBefore = AudioPlayerService.diagnosticSummary;
      for (final mode in <AutoTapMode?>[null, AutoTapMode.clean]) {
        Map<String, Object?>? referenceGameplay;
        for (final interval in [20, 50]) {
          final session = await QaBenchmarkSession.create(
              autoTapMode: mode, targetSteps: target);
          sessions.add(session);
          await tester.pumpWidget(benchmarkGame(session));
          await tester.pump();
          expectMountedSteps(session, 0);
          var frames = 0;
          while (!session.clock.isStopped && frames < 200) {
            await tester.pump(Duration(milliseconds: interval));
            frames++;
          }
          expect(session.clock.targetReached, isTrue);
          expect(session.clock.isStopped, isTrue);
          expect(session.clock.completedSteps, target);
          expect(session.clock.elapsedMilliseconds, target * 1000 ~/ 60);
          expect(session.clock.workloadValid, isTrue);
          expect(session.clock.catchUpLimitHits, 0);
          expect(session.gameState.framesSinceStart, target);
          expect(session.engine.difficulty.elapsed, closeTo(target / 60, 1e-9));
          expect(session.engine.runLifecycle.state, RunState.running);
          final evidence = session.captureEvidence();
          final clock = section(evidence, 'clock');
          final gameplay = section(evidence, 'gameplay');
          expect(clock['targetSteps'], target);
          expect(clock['targetReached'], isTrue);
          expect(gameplay['gameplayUpdates'], target);
          expect(gameplay['endReason'], isNull);
          if (referenceGameplay == null) {
            referenceGameplay = gameplay;
          } else {
            expect(gameplay, equals(referenceGameplay));
          }
          // Extra physical pumps must not advance completed gameplay.
          await tester.pump(const Duration(milliseconds: 50));
          await tester.pump(const Duration(milliseconds: 50));
          expect(section(session.captureEvidence(), 'clock'), equals(clock));
          expect(section(session.captureEvidence(), 'gameplay'), equals(gameplay));
          expect(session.engine.wallet.balance, 0);
          expect(session.engine.lastRunReward, isNull);
          expect(session.engine.leaderboard.entries, isEmpty);
          await tester.pumpWidget(const SizedBox.shrink());
          expect(session.clock.completedSteps, target);
          expect(session.clock.targetReached, isTrue);
          expect(tester.takeException(), isNull);
          expect(AudioPlayerService.diagnosticSummary, audioBefore);
          await expectStorageUnchanged();
        }
      }
    });

    testWidgets('main menu workload cancellation rejects duplicate launches',
        (tester) async {
      final engine = TJEngine();
      await engine.loadAll();
      final audioBefore = AudioPlayerService.diagnosticSummary;
      var ordinaryStarts = 0;
      await tester.pumpWidget(menuHost(engine,
          onStart: () => ordinaryStarts++,
          onSkyward: () => ordinaryStarts++));
      final ordinary = find.widgetWithText(ElevatedButton, 'ENDLESS ARCADE');
      final skyward = find.widgetWithText(ElevatedButton, 'SKYWARD JOURNEY');
      final staleStart = tester.widget<ElevatedButton>(ordinary).onPressed!;
      final staleSkyward = tester.widget<ElevatedButton>(skyward).onPressed!;
      await tester.ensureVisible(benchmarkEntry);
      await tester.pump();
      final launch = tester.widget<ElevatedButton>(benchmarkEntry).onPressed!;

      // Invoke the captured handlers in the same frame, before the disabled
      // buttons have rebuilt. The synchronous guard must reject stale taps.
      launch();
      launch();
      staleStart();
      staleSkyward();
      await tester.pumpAndSettle();
      expect(find.byType(SimpleDialog), findsOneWidget);
      expect(find.text('QA benchmark workload'), findsOneWidget);
      for (final mode in ['passive', 'clean', 'human', 'fail']) {
        expect(find.byKey(ValueKey('qa-benchmark-mode-$mode')), findsOneWidget);
      }
      expect(find.byType(GameScreen), findsNothing);
      expect(ordinaryStarts, 0);
      await tester.binding.handlePopRoute();
      // Cancellation's reverse transition must also retain the lock.
      launch();
      staleStart();
      staleSkyward();
      await tester.pumpAndSettle();
      expect(find.byType(SimpleDialog), findsNothing);
      expect(find.byType(QaBenchmarkScreen), findsNothing);
      expect(tester.widget<ElevatedButton>(benchmarkEntry).onPressed, isNotNull);
      expect(tester.widget<ElevatedButton>(ordinary).onPressed, isNotNull);
      expect(tester.widget<ElevatedButton>(skyward).onPressed, isNotNull);
      expect(ordinaryStarts, 0);
      expect(AudioPlayerService.diagnosticSummary, audioBefore);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('main menu launches every workload and unlocks after disposal',
        (tester) async {
      final engine = TJEngine();
      await engine.loadAll();
      final audioBefore = AudioPlayerService.diagnosticSummary;
      var ordinaryStarts = 0;
      await tester.pumpWidget(menuHost(engine,
          onStart: () => ordinaryStarts++,
          onSkyward: () => ordinaryStarts++));
      final ordinary = find.widgetWithText(ElevatedButton, 'ENDLESS ARCADE');
      final staleStart = tester.widget<ElevatedButton>(ordinary).onPressed!;
      final staleSkyward = tester.widget<ElevatedButton>(
          find.widgetWithText(ElevatedButton, 'SKYWARD JOURNEY')).onPressed!;
      final opened = <QaBenchmarkSession>[];

      for (final mode in <AutoTapMode?>[null, ...AutoTapMode.values]) {
        await tester.ensureVisible(benchmarkEntry);
        await tester.pump();
        final launch = tester.widget<ElevatedButton>(benchmarkEntry).onPressed!;
        await tester.tap(benchmarkEntry);
        await tester.pumpAndSettle();
        final option = find.byKey(ValueKey(
            'qa-benchmark-mode-${mode?.name ?? 'passive'}'));
        expect(option, findsOneWidget);
        // The QA configuration picker is scrollable as options are added.
        await tester.ensureVisible(option);
        await tester.pumpAndSettle();
        expect(option.hitTestable(), findsOneWidget);
        await tester.tap(option);
        // Keep physical frame partitions below the catch-up limit while the
        // picker closes and the benchmark route opens.
        await pumpRouteEntrance(tester);
        await pumpRouteEntrance(tester);
        expect(find.byType(QaBenchmarkScreen), findsOneWidget);
        expect(find.byType(GameScreen), findsOneWidget);
        final game = tester.widget<GameScreen>(find.byType(GameScreen));
        final session = game.benchmarkSession!;
        expect(session.autoTapMode, mode);
        expect(session.clock.targetSteps, isNull);
        final route = tester.widget<QaBenchmarkScreen>(
            find.byType(QaBenchmarkScreen));
        expect(route.enableTimingDrain, isTrue);
        expect(route.frameIdentity, QaBenchmarkFrameIdentity.engineFrameNumber);
        expect(session.frameOwnership.identity, route.frameIdentity);
        expect(session.engine, isNot(same(engine)));
        expect(session.clock.completedSteps, greaterThan(0));
        expect(session.clock.workloadValid, isTrue);
        expect(session.clock.isStopped, isFalse);
        expect(session.isDisposed, isFalse);
        for (final previous in opened) {
          expect(previous.isDisposed, isTrue);
          expect(session, isNot(same(previous)));
          expect(session.clock, isNot(same(previous.clock)));
        }
        opened.add(session);
        launch();
        staleStart();
        staleSkyward();
        expect(ordinaryStarts, 0);

        final steps = session.clock.completedSteps;
        await tester.binding.handlePopRoute();
        expect(session.clock.isStopped, isTrue);
        // The route has popped, but the outgoing gameplay subtree still
        // exists. Neither a stale QA tap nor ordinary launch may enter it.
        launch();
        staleStart();
        staleSkyward();
        await tester.pump(const Duration(milliseconds: 20));
        launch();
        staleStart();
        staleSkyward();
        expect(session.clock.completedSteps, steps);
        expect(ordinaryStarts, 0);
        await tester.pumpAndSettle();
        expect(session.isDisposed, isTrue);
        expect(find.byType(QaBenchmarkScreen), findsNothing);
        expect(find.byType(GameScreen), findsNothing);
        expect(find.byType(SimpleDialog), findsNothing);
        expect(tester.widget<ElevatedButton>(benchmarkEntry).onPressed,
            isNotNull);
        expect(tester.widget<ElevatedButton>(ordinary).onPressed, isNotNull);
        expect(session.clock.completedSteps, steps);
        expect(session.engine.wallet.balance, 0);
        expect(engine.wallet.balance, 4720);
        expect(AudioPlayerService.diagnosticSummary, audioBefore);
        await expectStorageUnchanged();
      }
      expect(opened.length, 4);
      expect(ordinaryStarts, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });

    testWidgets('balloon artwork selection is isolated and reaches the painter',
        (tester) async {
      final engine = TJEngine();
      await engine.loadAll();
      await tester.pumpWidget(menuHost(engine,
          onStart: () {}, onSkyward: () {}));
      final selector = find.byKey(const ValueKey('qa-benchmark-artwork'));
      Map<String, Object?>? baseline;
      for (final artwork in QaBenchmarkBalloonArtwork.values) {
        await tester.ensureVisible(benchmarkEntry);
        await tester.tap(benchmarkEntry);
        await tester.pumpAndSettle();
        expect(tester.widget<DropdownButton>(selector).value,
            QaBenchmarkBalloonArtwork.control);
        if (artwork != QaBenchmarkBalloonArtwork.control) {
          await tester.tap(selector);
          await tester.pumpAndSettle();
          await tester.tap(find.text(artwork.label).last);
          await tester.pumpAndSettle();
        }
        final passive = find.byKey(const ValueKey('qa-benchmark-mode-passive'));
        await tester.ensureVisible(passive);
        await tester.tap(passive);
        await pumpRouteEntrance(tester);
        await pumpRouteEntrance(tester);
        final route = tester.widget<QaBenchmarkScreen>(
            find.byType(QaBenchmarkScreen));
        final session = tester.widget<GameScreen>(find.byType(GameScreen))
            .benchmarkSession!;
        expect(route.balloonArtwork, artwork);
        expect(session.balloonArtwork, artwork);
        final finder = find.byType(GameCanvas);
        final canvas = tester.widget<GameCanvas>(finder);
        expect(canvas.balloonArtwork, artwork);
        final painterFinder = find.descendant(
          of: finder,
          matching: find.byWidgetPredicate(
            (widget) => widget is CustomPaint &&
                widget.painter is BalloonPainter,
          ),
        );
        expect(painterFinder, findsOneWidget);
        final painter =
            tester.widget<CustomPaint>(painterFinder).painter! as BalloonPainter;
        expect(painter.balloonArtwork, artwork);
        for (var i = 0; i < 200 && session.clock.completedSteps < 180; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(session.clock.completedSteps, greaterThanOrEqualTo(180));
        expect(session.clock.workloadValid, isTrue);
        final report = session.captureEvidence();
        expect(section(report, 'workload')['balloonArtwork'], artwork.name);
        final live = tester.widget<GameCanvas>(finder).balloons;
        expect(live, isNotEmpty);
        final evidence = <String, Object?>{
          'gameplay': section(report, 'gameplay'),
          'steps': session.clock.completedSteps,
          'balloons': [
            for (final b in live)
              [b.id, b.type.name, b.xOffset, b.y, b.age, b.isPopped],
          ],
        };
        if (baseline == null) {
          baseline = evidence;
        } else {
          expect(evidence, equals(baseline));
        }
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(session.isDisposed, isTrue);
        await expectStorageUnchanged();
      }
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });

    test('graphics probe evidence rejects foreign, duplicate and late timings',
        () {
      final probe = QaGraphicsProbeEvidence();
      probe.observe(1000000, 10);
      probe.observe(1016667, 11);
      probe.observe(1066667, 12);
      ui.FrameTiming frame(int id, {int queue = 1000}) =>
          timing_fixture.frame(number: id, wait: 1000, build: 2000,
              queue: queue, raster: 30000);
      probe.accept(frame(99));
      probe.accept(frame(10));
      probe.accept(frame(10));
      probe.accept(frame(11, queue: -1));
      probe.ownership.seal();
      probe.observe(1083334, 13);
      probe.accept(frame(12));
      probe.ownership.freeze();
      final snapshot = probe.report;
      probe.accept(frame(13));
      expect(probe.report, equals(snapshot));
      expect(probe.callbacks, 3);
      expect(probe.gaps.samples, 2);
      expect(probe.gaps.totalHitches, 1);
      expect(probe.timings.samples, 2);
      expect(probe.timings.averageRasterMs, 30);
      expect(probe.phases.invalidPhaseOrder, 1);
      expect(probe.ownership.reportFields['matchedFrames'], 3);
      expect(probe.ownership.reportFields['unmatchedTimings'], 2);
      expect(probe.ownership.reportFields['matchedAfterSeal'], 1);
      expect(probe.ownership.reportFields['allRegisteredMatched'], isTrue);
    });

    test('callback-only graphics evidence never registers engine frames', () {
      final probe = QaGraphicsProbeEvidence();
      probe.observe(1000000, -1, registerTiming: false);
      probe.observe(1033333, -1, registerTiming: false);
      probe.ownership.seal();
      probe.ownership.freeze();
      expect(probe.callbacks, 2);
      expect(probe.gaps.samples, 1);
      expect(probe.ownership.reportFields['registeredFrames'], 0);
      expect(probe.ownership.reportFields['invalidRegistrations'], 0);
      expect(probe.timings.samples, 0);
    });

    testWidgets('cadence parity excludes warmup and gates owned timings', (tester) async {
      const channel = MethodChannel('com.cube23.balloonburst/lifecycle');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final awake = <bool>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'setQaLabKeepScreenOn') {
          awake.add(call.arguments as bool);
          return true;
        }
        if (call.method == 'getQaRenderSurface') {
          return <String, Object>{'observedSurface': 'textureView'};
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(routeHost(navigator));
      for (final instrumented in [false, true]) {
        navigator.currentState!.push<void>(MaterialPageRoute<void>(
            builder: (_) => const QaGraphicsProbeScreen()));
        await tester.pumpAndSettle();
        final start = find.byKey(ValueKey(instrumented
            ? 'qa-parity-instrumented' : 'qa-parity-minimal'));
        await tester.ensureVisible(start);
        await tester.pump();
        await tester.tap(start);
        await tester.pump();
        await tester.pump();
        expect(find.byKey(const ValueKey('qa-graphics-active')), findsOneWidget);
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(milliseconds: 20));
        await tester.pump(const Duration(milliseconds: 20));
        final report = find.byKey(const ValueKey('qa-graphics-report-json'));
        await tester.pump(const Duration(seconds: 89));
        expect(report, findsNothing);
        await tester.pump(const Duration(seconds: 2));
        await tester.pump(QaGraphicsProbeScreen.drain);
        await tester.pump();
        await tester.pump();
        expect(report, findsOneWidget);
        final json = jsonDecode(tester.widget<SelectableText>(report).data!)
            as Map<String, dynamic>;
        expect(json['reportType'], 'cadenceParityLab');
        expect(json['captureReason'], 'durationReached');
        expect(json['requestedDurationMilliseconds'], 90000);
        expect(json['warmupMilliseconds'], 2000);
        expect(json['instrumentation'], instrumented ? 'frameTimings' : 'callbackOnly');
        expect(json['screenAwakeConfirmedAtStart'], true);
        expect(json['physicalPresentationVerified'], false);
        expect(json['evidence']['callbackCount'], greaterThan(1));
        expect(json['evidence']['frameOwnership']['receiptFrozen'], true);
        if (!instrumented) {
          expect(json['evidence']['frameOwnership']['registeredFrames'], 0);
          expect(json['evidence']['ownedTimingSampleCount'], 0);
        }
        expect(json['measuredPaintCount'], greaterThan(0));
        await tester.tap(find.text('RETURN TO MENU'));
        await tester.pumpAndSettle();
      }
      expect(awake, [true, false, true, false]);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('presentation trace marks only measurement boundaries', (tester) async {
      const channel = MethodChannel('com.cube23.balloonburst/lifecycle');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final marks = <Map<String, Object?>>[];
      final awake = <bool>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'setQaLabKeepScreenOn') {
          awake.add(call.arguments as bool);
          return true;
        }
        if (call.method == 'getQaRenderSurface') {
          return <String, Object>{'observedSurface': 'textureView'};
        }
        if (call.method == 'traceQaParityBoundary') {
          final args = Map<String, Object?>.from(call.arguments as Map);
          marks.add(args);
          return <String, Object>{
            'status': 'disabled',
            'name': 'TJ45B20h_flutter_${args['token']}_${args['boundary']}',
          };
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(routeHost(navigator));
      navigator.currentState!.push<void>(MaterialPageRoute<void>(
          builder: (_) => const QaGraphicsProbeScreen()));
      await tester.pumpAndSettle();
      final start = find.byKey(const ValueKey('qa-parity-trace'));
      // Scroll explicitly so lazy ListView construction is not an assumption.
      await tester.scrollUntilVisible(start, 150);
      await tester.tap(start);
      await tester.pump();
      await tester.pump();
      expect(marks, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(marks, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 20));
      expect(marks.map((m) => m['boundary']), ['start']);
      await tester.pump(const Duration(seconds: 10));
      expect(marks.length, 1);
      await tester.pump(const Duration(seconds: 11));
      await tester.pump(QaGraphicsProbeScreen.drain);
      await tester.pump();
      await tester.pump();
      expect(marks.map((m) => m['boundary']), ['start', 'stop']);
      expect(marks.first['token'], marks.last['token']);
      final report = find.byKey(const ValueKey('qa-graphics-report-json'));
      final json = jsonDecode(tester.widget<SelectableText>(report).data!)
          as Map<String, dynamic>;
      expect(json['captureReason'], 'durationReached');
      expect(json['reportType'], 'cadencePresentationTraceLab');
      expect(json['requestedDurationMilliseconds'], 20000);
      expect(json['traceRunToken'], marks.first['token']);
      expect(json['traceStart']['status'], 'disabled');
      expect(json['traceStop']['status'], 'disabled');
      expect(json['traceStart']['roundTripUs'], isA<int>());
      expect(json['physicalPresentationVerified'], false);
      expect(json['evidence']['frameOwnership']['registeredFrames'], 0);
      expect(awake, [true, false]);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('native graphics launch is single-flight and does not start Flutter probe',
        (tester) async {
      const channel = MethodChannel('com.cube23.balloonburst/lifecycle');
      final pending = Completer<bool>();
      var launches = 0;
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'launchQaNativeGraphics');
        final args = jsonDecode(call.arguments as String) as Map<String, dynamic>;
        expect(args['requestedRenderBackend'], QaBenchmarkFlags.requestedRenderBackend);
        launches++;
        return pending.future;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(routeHost(navigator));
      navigator.currentState!.push<void>(MaterialPageRoute<void>(
          builder: (_) => const QaGraphicsProbeScreen()));
      await tester.pumpAndSettle();
      final native = find.byKey(const ValueKey('qa-native-graphics-start'));
      final flutter = find.byKey(const ValueKey('qa-graphics-start'));
      await tester.ensureVisible(native);
      await tester.pump();
      final launch = tester.widget<ElevatedButton>(native).onPressed!;
      launch();
      launch();
      await tester.pump();
      expect(launches, 1);
      expect(tester.widget<ElevatedButton>(native).onPressed, isNull);
      expect(tester.widget<ElevatedButton>(flutter).onPressed, isNull);
      expect(find.byKey(const ValueKey('qa-graphics-active')), findsNothing);
      pending.complete(true);
      await tester.pumpAndSettle();
      expect(tester.widget<ElevatedButton>(native).onPressed, isNotNull);
      expect(tester.widget<ElevatedButton>(flutter).onPressed, isNotNull);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('independent graphics probe measures three modes without gameplay',
        (tester) async {
      const surfaceChannel = MethodChannel('com.cube23.balloonburst/lifecycle');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var surfaceQueries = 0;
      messenger.setMockMethodCallHandler(surfaceChannel, (call) async {
        if (call.method != 'getQaRenderSurface') return null;
        surfaceQueries++;
        return <String, Object>{'observedSurface': 'textureView',
          'matchingViewCount': 1, 'scope': 'attachedViewAfterDrain',
          'manifestTextureRequested': true};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(surfaceChannel, null));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final engine = TJEngine();
      await engine.loadAll();
      final audioBefore = AudioPlayerService.diagnosticSummary;
      var ordinaryStarts = 0;
      await tester.pumpWidget(menuHost(engine,
          onStart: () => ordinaryStarts++,
          onSkyward: () => ordinaryStarts++));
      final entry = find.byKey(const ValueKey('qa-graphics-probe-entry'));
      final selector = find.byKey(const ValueKey('qa-graphics-mode'));
      final start = find.byKey(const ValueKey('qa-graphics-start'));
      final active = find.byKey(const ValueKey('qa-graphics-active'));
      final reportFinder = find.byKey(const ValueKey('qa-graphics-report-json'));
      for (final mode in QaGraphicsProbeMode.values) {
        await tester.ensureVisible(entry);
        await tester.pump();
        final launch = tester.widget<ElevatedButton>(entry).onPressed!;
        launch();
        launch();
        await tester.pumpAndSettle();
        expect(find.byType(QaGraphicsProbeScreen), findsOneWidget);
        expect(tester.widget<DropdownButton>(selector).value,
            QaGraphicsProbeMode.idle);
        if (mode != QaGraphicsProbeMode.idle) {
          await tester.tap(selector);
          await tester.pumpAndSettle();
          await tester.tap(find.text(mode.label).last);
          await tester.pumpAndSettle();
        }
        await tester.tap(start);
        await tester.pump();
        expect(active, findsOneWidget);
        expect(find.byType(GameScreen), findsNothing);
        expect(find.byType(GameCanvas), findsNothing);
        expect(find.byKey(const ValueKey('qa-graphics-circle')),
            mode == QaGraphicsProbeMode.animated
                ? findsOneWidget : findsNothing);
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        await tester.pump(const Duration(seconds: 10));
        expect(reportFinder, findsNothing);
        await tester.pump(QaGraphicsProbeScreen.drain);
        await tester.pump();
        expect(reportFinder, findsOneWidget);
        final json = jsonDecode(
            tester.widget<SelectableText>(reportFinder).data!)
            as Map<String, dynamic>;
        expect(json['reportType'], 'independentGraphicsProbe');
        expect(json['mode'], mode.name);
        expect(json['captureReason'], 'durationReached');
        expect(json['renderBackend'], 'unverified');
        expect(json['requestedRenderBackend'],
            QaBenchmarkFlags.requestedRenderBackend);
        expect(json['requestedRenderSurface'], QaBenchmarkFlags.requestedRenderSurface);
        expect(json['renderSurfaceObservation']['observedSurface'], 'textureView');
        expect(json['renderSurfaceObservation']['scope'], 'attachedViewAfterDrain');
        expect(surfaceQueries, mode.index + 1);
        final evidence = json['evidence'] as Map<String, dynamic>;
        expect(evidence['callbackCount'],
            mode == QaGraphicsProbeMode.idle ? 1 : greaterThan(1));
        expect(evidence['frameOwnership']['receiptFrozen'], isTrue);
        await tester.tap(find.text('RETURN TO MENU'));
        await tester.pumpAndSettle();
        expect(find.byType(QaGraphicsProbeScreen), findsNothing);
        expect(tester.widget<ElevatedButton>(entry).onPressed, isNotNull);
        expect(ordinaryStarts, 0);
        expect(engine.wallet.balance, 4720);
        expect(AudioPlayerService.diagnosticSummary, audioBefore);
        await expectStorageUnchanged();
      }
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });

    testWidgets('graphics probe cancellation and lifecycle interruption stop requests',
        (tester) async {
      const surfaceChannel = MethodChannel('com.cube23.balloonburst/lifecycle');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var surfaceQueries = 0;
      messenger.setMockMethodCallHandler(surfaceChannel, (call) async {
        if (call.method != 'getQaRenderSurface') return null;
        surfaceQueries++;
        // An interrupted run must still export when native identification fails.
        throw PlatformException(code: 'surface-unavailable');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(surfaceChannel, null));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(routeHost(navigator));
      for (final interrupted in [false, true]) {
        navigator.currentState!.push<void>(MaterialPageRoute<void>(
            builder: (_) => const QaGraphicsProbeScreen()));
        await tester.pumpAndSettle();
        final selector = find.byKey(const ValueKey('qa-graphics-mode'));
        await tester.tap(selector);
        await tester.pumpAndSettle();
        await tester.tap(find.text(QaGraphicsProbeMode.animated.label).last);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('qa-graphics-start')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        if (interrupted) {
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await tester.pump(QaGraphicsProbeScreen.drain);
          await tester.pumpAndSettle();
          final report = find.byKey(const ValueKey('qa-graphics-report-json'));
          expect(report, findsOneWidget);
          final json = jsonDecode(tester.widget<SelectableText>(report).data!)
              as Map<String, dynamic>;
          expect(json['captureReason'], 'lifecycleInterrupted');
          expect(json['renderSurfaceObservation']['observedSurface'], 'unverified');
          expect(json['evidence']['frameOwnership']['receiptFrozen'], isTrue);
        }
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 12));
        expect(find.byType(QaGraphicsProbeScreen), findsNothing);
        expect(find.text('QA route test host'), findsOneWidget);
        expect(surfaceQueries, interrupted ? 1 : 0);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('cached score renderer owns resources per benchmark session',
        (tester) async {
      final engine = TJEngine();
      await engine.loadAll();
      await tester.pumpWidget(menuHost(engine,
          onStart: () {}, onSkyward: () {}));
      final selector = find.byKey(
          const ValueKey('qa-benchmark-score-renderer'));
      Map<String, Object?>? baseline;
      for (final renderer in QaBenchmarkScoreRenderer.values) {
        await tester.ensureVisible(benchmarkEntry);
        await tester.tap(benchmarkEntry);
        await tester.pumpAndSettle();
        await tester.ensureVisible(selector);
        expect(tester.widget<DropdownButton>(selector).value,
            QaBenchmarkScoreRenderer.original);
        if (renderer == QaBenchmarkScoreRenderer.cached) {
          await tester.tap(selector);
          await tester.pumpAndSettle();
          await tester.tap(find.text(renderer.label).last);
          await tester.pumpAndSettle();
        }
        final clean = find.byKey(const ValueKey('qa-benchmark-mode-clean'));
        await tester.ensureVisible(clean);
        await tester.tap(clean);
        await pumpRouteEntrance(tester);
        await pumpRouteEntrance(tester);
        final route = tester.widget<QaBenchmarkScreen>(
            find.byType(QaBenchmarkScreen));
        final session = tester.widget<GameScreen>(find.byType(GameScreen))
            .benchmarkSession!;
        expect(route.scoreRenderer, renderer);
        expect(session.scoreRenderer, renderer);
        final cache = session.scoreArtworkCache;
        expect(cache != null, renderer == QaBenchmarkScoreRenderer.cached);
        final finder = find.byType(GameCanvas);
        expect(tester.widget<GameCanvas>(finder).scoreArtworkCache, same(cache));
        for (var i = 0; i < 600 && session.clock.completedSteps < 600; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(session.clock.completedSteps, greaterThanOrEqualTo(600));
        expect(session.clock.workloadValid, isTrue);
        final report = session.captureEvidence();
        expect(section(report, 'workload')['scoreRenderer'], renderer.name);
        final evidence = <String, Object?>{
          'gameplay': section(report, 'gameplay'),
          'steps': session.clock.completedSteps,
        };
        if (baseline == null) {
          baseline = evidence;
        } else {
          expect(evidence, equals(baseline));
          final stats = cache!.report;
          expect(stats['requests'], greaterThan(0));
          expect(stats['hits'], greaterThan(0));
          expect(stats['fallbacks'], 0);
        }
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(session.isDisposed, isTrue);
        if (cache != null) {
          expect(cache.report['disposed'], isTrue);
          expect(cache.report['entries'], 0);
          expect(cache.report['estimatedBytes'], 0);
        }
        await expectStorageUnchanged();
      }
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });

    testWidgets('score texture cache reuses style, bounds storage and disposes',
        (tester) async {
      final cache = ScoreBurstArtworkCache();
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      bool draw(String text, {double dpr = 1, Color color = Colors.white}) =>
          cache.paint(canvas, text: text, color: color,
            shadows: const [Shadow(color: Colors.black, blurRadius: 6)],
            isPerfect: false, devicePixelRatio: dpr,
            left: 30, top: 40, scale: 1, fade: 0.6);
      try {
        expect(draw('+1'), isTrue);
        expect(draw('+1'), isTrue);
        expect(cache.report['hits'], 1);
        expect(draw('+1', color: Colors.amber), isTrue);
        expect(draw('+1', dpr: 2), isTrue);
        expect(cache.report['misses'], 3);
        for (var i = 0; i < 25; i++) {
          expect(draw('+$i'), isTrue);
        }
        expect(cache.report['entries'],
            lessThanOrEqualTo(ScoreBurstArtworkCache.maxEntries));
        expect(cache.report['estimatedBytes'],
            lessThanOrEqualTo(ScoreBurstArtworkCache.maxEstimatedBytes));
        expect(cache.report['evictions'], greaterThan(0));
        expect(draw('+1', dpr: 0), isFalse);
        expect(cache.report['fallbacks'], 1);
      } finally {
        recorder.endRecording().dispose();
        cache.dispose();
      }
      expect(cache.report['entries'], 0);
      expect(cache.report['estimatedBytes'], 0);
      expect(draw('+1'), isFalse);
      cache.dispose();
    });

    testWidgets('score texture matches opaque art and fades to transparency',
        (tester) async {
      await tester.runAsync(() async {
        final cache = ScoreBurstArtworkCache();
        const color = Color(0xFFFFF9C4);
        const shadows = [
          Shadow(color: Colors.black, blurRadius: 6, offset: Offset(0, 2)),
          Shadow(color: Colors.amber, blurRadius: 10),
        ];
        Future<List<int>> render({
          required bool cached, required bool perfect, required double fade,
        }) async {
          final text = perfect ? 'PERFECT!' : '+1';
          final recorder = ui.PictureRecorder();
          final canvas = Canvas(recorder);
          if (cached) {
            expect(cache.paint(canvas, text: text, color: color,
                shadows: shadows, isPerfect: perfect, devicePixelRatio: 1,
                left: 70, top: 55, scale: 1, fade: fade), isTrue);
          } else {
            final painter = TextPainter(
              text: TextSpan(text: text, style: TextStyle(
                color: color,
                fontSize: perfect ? 24 : 18,
                fontWeight: FontWeight.w900,
                letterSpacing: perfect ? 1.1 : 0.0,
                shadows: shadows,
              )),
              textDirection: TextDirection.ltr,
            )..layout();
            try {
              painter.paint(canvas, const Offset(70, 55));
            } finally {
              painter.dispose();
            }
          }
          final picture = recorder.endRecording();
          try {
            final image = await picture.toImage(400, 180);
            try {
              final data = (await image.toByteData(
                  format: ui.ImageByteFormat.rawRgba))!;
              return data.buffer.asUint8List(
                  data.offsetInBytes, data.lengthInBytes);
            } finally {
              image.dispose();
            }
          } finally {
            picture.dispose();
          }
        }
        try {
          for (final perfect in [false, true]) {
            final original = await render(
                cached: false, perfect: perfect, fade: 1);
            final cached = await render(
                cached: true, perfect: perfect, fade: 1);
            var visible = 0;
            var difference = 0;
            for (var i = 0; i < original.length; i += 4) {
              if (original[i + 3] == 0 && cached[i + 3] == 0) continue;
              visible++;
              for (var c = 0; c < 4; c++) {
                difference += (original[i + c] - cached[i + c]).abs();
              }
            }
            expect(visible, greaterThan(0));
            // Texture sampling can round alpha and color differently.
            expect(difference / (4 * visible), lessThan(12));
            final transparent = await render(
                cached: true, perfect: perfect, fade: 0);
            for (var i = 3; i < transparent.length; i += 4) {
              expect(transparent[i], 0);
            }
          }
        } finally {
          cache.dispose();
        }
      });
    });

    testWidgets('scene isolation preserves clean gameplay and gates visual layers',
        (tester) async {
      final engine = TJEngine();
      await engine.loadAll();
      final audioBefore = AudioPlayerService.diagnosticSummary;
      await tester.pumpWidget(menuHost(engine,
          onStart: () {}, onSkyward: () {}));
      final selector = find.byKey(const ValueKey('qa-benchmark-scene'));
      final finder = find.byType(GameCanvas);
      final hidden = find.byKey(
          const ValueKey('qa-benchmark-scene-suppressed'));
      final particles = find.byKey(const ValueKey('qa-benchmark-particles'));
      final shocks = find.byKey(const ValueKey('qa-benchmark-shockwaves'));
      final scores = find.byKey(const ValueKey('qa-benchmark-score-bursts'));
      final combo = find.byKey(const ValueKey('qa-benchmark-combo-glow'));
      Map<String, Object?>? baseline;
      for (final scene in QaBenchmarkSceneIsolation.values) {
        await tester.ensureVisible(benchmarkEntry);
        await tester.tap(benchmarkEntry);
        await tester.pumpAndSettle();
        await tester.ensureVisible(selector);
        expect(tester.widget<DropdownButton>(selector).value,
            QaBenchmarkSceneIsolation.control);
        if (scene != QaBenchmarkSceneIsolation.control) {
          await tester.tap(selector);
          await tester.pumpAndSettle();
          await tester.tap(find.text(scene.label).last);
          await tester.pumpAndSettle();
        }
        final clean = find.byKey(const ValueKey('qa-benchmark-mode-clean'));
        await tester.ensureVisible(clean);
        await tester.tap(clean);
        await pumpRouteEntrance(tester);
        await pumpRouteEntrance(tester);
        final route = tester.widget<QaBenchmarkScreen>(
            find.byType(QaBenchmarkScreen));
        final session = tester.widget<GameScreen>(find.byType(GameScreen))
            .benchmarkSession!;
        expect(route.sceneIsolation, scene);
        expect(session.sceneIsolation, scene);
        expect(tester.widget<GameCanvas>(finder).sceneIsolation, scene);
        expect(session.balloonArtwork, QaBenchmarkBalloonArtwork.control);
        expect(hidden, scene == QaBenchmarkSceneIsolation.sceneSuppressed
            ? findsOneWidget : findsNothing);
        if (scene == QaBenchmarkSceneIsolation.sceneSuppressed) {
          expect(tester.widget<Opacity>(hidden).opacity, 0);
          expect(find.descendant(of: hidden, matching: finder), findsOneWidget);
        }
        expect(find.byKey(const ValueKey('qa-benchmark-stop-report')),
            findsOneWidget);
        var sawParticles = false;
        var sawShocks = false;
        var sawScores = false;
        var sawCombo = false;
        for (var i = 0; i < 600 && session.clock.completedSteps < 600; i++) {
          await tester.pump(const Duration(milliseconds: 20));
          final canvas = tester.widget<GameCanvas>(finder);
          if (canvas.particles.isNotEmpty) {
            sawParticles = true;
            expect(particles, scene.suppressPopOverlays
                ? findsNothing : findsOneWidget);
          }
          if (canvas.shockwaves.isNotEmpty) {
            sawShocks = true;
            expect(shocks, scene.suppressPopOverlays
                ? findsNothing : findsOneWidget);
          }
          if (canvas.scoreBursts.isNotEmpty) {
            sawScores = true;
            expect(scores, scene.suppressScoreBursts
                ? findsNothing : findsOneWidget);
          }
          if (canvas.streak >= 10) {
            sawCombo = true;
            expect(combo, scene.suppressComboGlow
                ? findsNothing : findsOneWidget);
          }
        }
        expect(sawParticles && sawShocks && sawScores && sawCombo, isTrue);
        expect(session.clock.completedSteps, greaterThanOrEqualTo(600));
        expect(session.clock.workloadValid, isTrue);
        final report = session.captureEvidence();
        expect(section(report, 'workload')['sceneIsolation'], scene.name);
        final live = tester.widget<GameCanvas>(finder).balloons;
        final evidence = <String, Object?>{
          'gameplay': section(report, 'gameplay'),
          'steps': session.clock.completedSteps,
          'balloons': [
            for (final b in live)
              [b.id, b.type.name, b.xOffset, b.y, b.age, b.isPopped],
          ],
        };
        if (baseline == null) {
          baseline = evidence;
        } else {
          expect(evidence, equals(baseline));
        }
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(session.isDisposed, isTrue);
        expect(engine.wallet.balance, 4720);
        expect(AudioPlayerService.diagnosticSummary, audioBefore);
        await expectStorageUnchanged();
      }
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });

    testWidgets('main menu duration presets launch exact isolated session targets',
        (tester) async {
      final engine = TJEngine();
      await engine.loadAll();
      final audioBefore = AudioPlayerService.diagnosticSummary;
      var ordinaryStarts = 0;
      await tester.pumpWidget(menuHost(engine,
          onStart: () => ordinaryStarts++,
          onSkyward: () => ordinaryStarts++));
      final duration = find.byKey(const ValueKey('qa-benchmark-duration'));
      final ordinary = find.widgetWithText(ElevatedButton, 'ENDLESS ARCADE');
      final staleStart = tester.widget<ElevatedButton>(ordinary).onPressed!;
      final staleSkyward = tester.widget<ElevatedButton>(
          find.widgetWithText(ElevatedButton, 'SKYWARD JOURNEY')).onPressed!;
      final opened = <QaBenchmarkSession>[];
      final cases = <(String, int?, AutoTapMode?)>[
        ('10 logical seconds', 600, null),
        ('20 logical seconds', 1200, AutoTapMode.clean),
        ('30 logical seconds', 1800, AutoTapMode.human),
        ('60 logical seconds', 3600, AutoTapMode.fail),
        ('Manual stop', null, AutoTapMode.clean),
      ];
      for (final (label, target, mode) in cases) {
        await tester.ensureVisible(benchmarkEntry);
        await tester.pump();
        final launch = tester.widget<ElevatedButton>(benchmarkEntry).onPressed!;
        await tester.tap(benchmarkEntry);
        await tester.pumpAndSettle();
        expect(find.byType(SimpleDialog), findsOneWidget);
        expect(duration, findsOneWidget);
        final dropdown = tester.widget<DropdownButton>(duration);
        final manual = dropdown.items!.first.value;
        expect(dropdown.value, manual);
        expect(dropdown.items!.length, 5);

        // Exercise the actual dropdown route, not just its change handler.
        // Explicitly switch back to manual in the final experiment.
        if (target == null) {
          await tester.tap(duration);
          await tester.pumpAndSettle();
          await tester.tap(find.text('10 logical seconds').last);
          await tester.pumpAndSettle();
          expect(tester.widget<DropdownButton>(duration).value, isNot(manual));
        }
        await tester.tap(duration);
        await tester.pumpAndSettle();
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
        final selected = tester.widget<DropdownButton>(duration);
        final expected = selected.items!.singleWhere(
            (item) => (item.child as Text).data == label).value;
        expect(selected.value, expected);
        launch();
        staleStart();
        staleSkyward();
        expect(ordinaryStarts, 0);
        expect(find.byType(GameScreen), findsNothing);

        final option = find.byKey(ValueKey(
            'qa-benchmark-mode-${mode?.name ?? 'passive'}'));
        await tester.ensureVisible(option);
        await tester.tap(option);
        await pumpRouteEntrance(tester);
        await pumpRouteEntrance(tester);
        final route = tester.widget<QaBenchmarkScreen>(
            find.byType(QaBenchmarkScreen));
        final session = tester.widget<GameScreen>(find.byType(GameScreen))
            .benchmarkSession!;
        expect(route.targetSteps, target);
        expect(route.enableTimingDrain, isTrue);
        expect(route.frameIdentity, QaBenchmarkFrameIdentity.engineFrameNumber);
        expect(session.frameOwnership.identity, route.frameIdentity);
        expect(session.autoTapMode, mode);
        expect(session.clock.targetSteps, target);
        expect(session.clock.targetReached, isFalse);
        expect(session.clock.isStopped, isFalse);
        expect(session.clock.workloadValid, isTrue);
        expect(session.clock.completedSteps, greaterThan(0));
        expect(session.engine, isNot(same(engine)));
        final clock = section(session.captureEvidence(), 'clock');
        expect(clock.containsKey('targetSteps'), target != null);
        expect(clock['targetSteps'], target);
        for (final previous in opened) {
          expect(previous.isDisposed, isTrue);
          expect(session.clock, isNot(same(previous.clock)));
        }
        opened.add(session);
        final steps = session.clock.completedSteps;
        await tester.binding.handlePopRoute();
        expect(session.clock.isStopped, isTrue);
        launch();
        staleStart();
        staleSkyward();
        await tester.pumpAndSettle();
        expect(session.clock.completedSteps, steps);
        expect(session.isDisposed, isTrue);
        expect(find.byType(QaBenchmarkScreen), findsNothing);
        expect(find.byType(SimpleDialog), findsNothing);
        expect(tester.widget<ElevatedButton>(benchmarkEntry).onPressed,
            isNotNull);
        expect(tester.widget<ElevatedButton>(ordinary).onPressed, isNotNull);
        expect(engine.wallet.balance, 4720);
        expect(session.engine.wallet.balance, 0);
        expect(AudioPlayerService.diagnosticSummary, audioBefore);
        await expectStorageUnchanged();
      }
      expect(opened.length, 5);
      expect(ordinaryStarts, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });

    testWidgets('main menu duration cancellation resets selection and unlocks',
        (tester) async {
      final engine = TJEngine();
      await engine.loadAll();
      final audioBefore = AudioPlayerService.diagnosticSummary;
      var ordinaryStarts = 0;
      await tester.pumpWidget(menuHost(engine,
          onStart: () => ordinaryStarts++,
          onSkyward: () => ordinaryStarts++));
      final duration = find.byKey(const ValueKey('qa-benchmark-duration'));
      await tester.ensureVisible(benchmarkEntry);
      await tester.pump();
      final launch = tester.widget<ElevatedButton>(benchmarkEntry).onPressed!;
      final staleStart = tester.widget<ElevatedButton>(
          find.widgetWithText(ElevatedButton, 'ENDLESS ARCADE')).onPressed!;
      await tester.tap(benchmarkEntry);
      await tester.pumpAndSettle();
      final manual = tester.widget<DropdownButton>(duration).value;
      // Back closes the dropdown only; the workload dialog stays locked.
      await tester.tap(duration);
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      launch();
      staleStart();
      await tester.pumpAndSettle();
      expect(find.byType(SimpleDialog), findsOneWidget);
      expect(tester.widget<DropdownButton>(duration).value, manual);
      expect(find.byType(GameScreen), findsNothing);

      await tester.tap(duration);
      await tester.pumpAndSettle();
      await tester.tap(find.text('30 logical seconds').last);
      await tester.pumpAndSettle();
      expect(tester.widget<DropdownButton>(duration).value, isNot(manual));
      await tester.binding.handlePopRoute();
      launch();
      staleStart();
      await tester.pumpAndSettle();
      expect(find.byType(SimpleDialog), findsNothing);
      expect(find.byType(QaBenchmarkScreen), findsNothing);
      expect(tester.widget<ElevatedButton>(benchmarkEntry).onPressed,
          isNotNull);

      await tester.tap(benchmarkEntry);
      await tester.pumpAndSettle();
      expect(tester.widget<DropdownButton>(duration).value, manual);
      final clean = find.byKey(const ValueKey('qa-benchmark-mode-clean'));
      await tester.ensureVisible(clean);
      await tester.tap(clean);
      await pumpRouteEntrance(tester);
      await pumpRouteEntrance(tester);
      final session = tester.widget<GameScreen>(find.byType(GameScreen))
          .benchmarkSession!;
      expect(session.clock.targetSteps, isNull);
      expect(session.autoTapMode, AutoTapMode.clean);
      final route = tester.widget<QaBenchmarkScreen>(
          find.byType(QaBenchmarkScreen));
      expect(route.enableTimingDrain, isTrue);
      expect(route.frameIdentity, QaBenchmarkFrameIdentity.engineFrameNumber);
      expect(session.frameOwnership.identity, route.frameIdentity);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(session.isDisposed, isTrue);
      expect(ordinaryStarts, 0);
      expect(engine.wallet.balance, 4720);
      expect(AudioPlayerService.diagnosticSummary, audioBefore);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('main menu benchmark drains timing receipts before reporting and unlocks safely',
        (tester) async {
      final engine = TJEngine();
      await engine.loadAll();
      final audioBefore = AudioPlayerService.diagnosticSummary;
      var ordinaryStarts = 0;
      await tester.pumpWidget(menuHost(engine,
          onStart: () => ordinaryStarts++,
          onSkyward: () => ordinaryStarts++));
      final ordinary = find.widgetWithText(ElevatedButton, 'ENDLESS ARCADE');
      final staleStart = tester.widget<ElevatedButton>(ordinary).onPressed!;
      final staleSkyward = tester.widget<ElevatedButton>(
          find.widgetWithText(ElevatedButton, 'SKYWARD JOURNEY')).onPressed!;
      await tester.ensureVisible(benchmarkEntry);
      await tester.pump();
      final launch = tester.widget<ElevatedButton>(benchmarkEntry).onPressed!;
      await tester.tap(benchmarkEntry);
      await tester.pumpAndSettle();
      final option = find.byKey(const ValueKey('qa-benchmark-mode-passive'));
      await tester.ensureVisible(option);
      await tester.tap(option);
      await pumpRouteEntrance(tester);
      await pumpRouteEntrance(tester);
      final route = tester.widget<QaBenchmarkScreen>(
          find.byType(QaBenchmarkScreen));
      expect(route.enableTimingDrain, isTrue);
      final session = tester.widget<GameScreen>(find.byType(GameScreen))
          .benchmarkSession!;
      final tracker = session.frameOwnership;
      expect(route.frameIdentity, QaBenchmarkFrameIdentity.engineFrameNumber);
      expect(tracker.identity, QaBenchmarkFrameIdentity.engineFrameNumber);
      expect(session.clock.targetSteps, isNull);
      expect(session.clock.isStopped, isFalse);
      expect(session.clock.workloadValid, isTrue);
      await tester.pump(const Duration(milliseconds: 20));
      final stamp = tester.binding.currentSystemFrameTimeStamp.inMicroseconds;
      // Engine-number mode requires an explicit fixture ID because widget
      // tests cannot write the dispatcher's native frameData. The actual QA
      // menu must not fall back to the legacy timestamp policy.
      final id = tester.platformDispatcher.frameData.frameNumber + 1000000;
      expect(tracker.registerObservedFrame(
          schedulerTimestampUs: stamp, engineFrameNumber: id), isTrue);
      final timing = timing_fixture.frame(
          number: id, wait: 1000, build: 2000, queue: 1000,
          raster: 18000, start: stamp + 1);
      final foreign = timing_fixture.frame(
          number: id + 1, wait: 1000, build: 2000, queue: 1000,
          raster: 18000, start: stamp);
      final reportTimings = tester.platformDispatcher.onReportTimings!;
      final stop = find.byKey(const ValueKey('qa-benchmark-stop-report'));
      final drain = find.byKey(const ValueKey('qa-benchmark-timing-drain'));
      final finder = find.byKey(const ValueKey('qa-benchmark-report-json'));
      final staleStop = tester.widget<ElevatedButton>(stop).onPressed!;
      final before = session.captureEvidence();
      final steps = session.clock.completedSteps;
      final matchedBefore = tracker.reportFields['matchedAfterSeal'] as int;
      final unmatchedBefore = tracker.reportFields['unmatchedTimings'] as int;
      await tester.tap(stop);
      expect(session.clock.isStopped, isTrue);
      expect(tracker.isSealed, isTrue);
      await tester.pump();
      expect(drain, findsOneWidget);
      expect(finder, findsNothing);
      expect(find.byType(GameScreen), findsOneWidget);
      launch();
      staleStart();
      staleSkyward();
      staleStop();
      reportTimings([foreign, timing, timing]);
      expect(tracker.reportFields['matchedAfterSeal'], matchedBefore + 1);
      expect(tracker.reportFields['unmatchedTimings'], unmatchedBefore + 2);
      await tester.pump(const Duration(milliseconds: 1499));
      expect(drain, findsOneWidget);
      expect(finder, findsNothing);
      expect(session.clock.completedSteps, steps);
      expect(ordinaryStarts, 0);
      expect(find.byType(SimpleDialog), findsNothing);
      await tester.pump(const Duration(milliseconds: 1));
      expect(drain, findsNothing);
      expect(find.byType(GameScreen), findsNothing);
      expect(tracker.isFrozen, isTrue);
      final frozen = tracker.reportFields;
      final json = tester.widget<SelectableText>(finder).data!;
      expect(jsonDecode(json), equals({
        ...before,
        'clock': {...section(before, 'clock'), 'stopped': true},
        'captureReason': 'operatorStopped',
        'diagnostics': {
          ...section(before, 'diagnostics'),
          'ownedFrameTiming': session.ownedFrameTimingReport,
          'frameOwnership': {
            ...frozen,
            'identityPolicy': 'engineFrameNumber',
            'receiptPolicy': 'fixedWindowAfterStop',
            'configuredDrainMilliseconds': 1500,
            'legacyTimingScope': 'receiptCutoffAtStop',
          },
        },
      }));
      launch();
      staleStart();
      staleSkyward();
      staleStop();
      await tester.pump();
      expect(tester.widget<SelectableText>(finder).data, json);
      expect(ordinaryStarts, 0);
      expect(find.byType(SimpleDialog), findsNothing);

      await tester.tap(find.byKey(const ValueKey('qa-benchmark-report-finish')));
      await tester.pumpAndSettle();
      expect(session.isDisposed, isTrue);
      expect(session.clock.completedSteps, steps);
      expect(tracker.reportFields, equals(frozen));
      expect(find.byType(QaBenchmarkScreen), findsNothing);
      expect(tester.widget<ElevatedButton>(benchmarkEntry).onPressed, isNotNull);
      expect(tester.widget<ElevatedButton>(ordinary).onPressed, isNotNull);
      expect(engine.wallet.balance, 4720);
      expect(session.engine.wallet.balance, 0);
      expect(AudioPlayerService.diagnosticSummary, audioBefore);
      expect(ordinaryStarts, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('benchmark route back stops immediately and re-entry is fresh',
        (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      final normalEngine = TJEngine();
      await normalEngine.loadAll();
      final audioBefore = AudioPlayerService.diagnosticSummary;
      await tester.pumpWidget(routeHost(navigatorKey));
      pushBenchmark(navigatorKey, mode: AutoTapMode.clean);
      await pumpRouteEntrance(tester);

      final game = tester.widget<GameScreen>(find.byType(GameScreen));
      final first = game.benchmarkSession!;
      expect(first.autoTapMode, AutoTapMode.clean);
      expect(game.engine, same(first.engine));
      expect(game.gameState, same(first.gameState));
      expect(game.spawner, same(first.spawner));
      expect(first.engine, isNot(same(normalEngine)));
      expect(first.clock.completedSteps, greaterThan(0));
      expect(first.clock.workloadValid, isTrue);
      expect(first.clock.isStopped, isFalse);
      expect(first.isDisposed, isFalse);
      await first.engine.wallet.addCoins(25);
      first.spawner.totalPops = 12;
      first.gameState.log('first route only');
      first.debug.log('qa', 'first route only');

      final steps = first.clock.completedSteps;
      // Request system back while gameplay is running, not after results.
      await tester.binding.handlePopRoute();
      expect(first.clock.isStopped, isTrue);
      await tester.pump(const Duration(milliseconds: 20));
      expect(first.clock.completedSteps, steps);
      await tester.pumpAndSettle();
      expect(find.byType(QaBenchmarkScreen), findsNothing);
      expect(find.text('QA route test host'), findsOneWidget);
      expect(first.isDisposed, isTrue);
      expect(first.clock.completedSteps, steps);

      pushBenchmark(navigatorKey, mode: AutoTapMode.human);
      await pumpRouteEntrance(tester);
      final second = tester.widget<GameScreen>(find.byType(GameScreen))
          .benchmarkSession!;
      expect(second, isNot(same(first)));
      expect(second.engine, isNot(same(first.engine)));
      expect(second.gameState, isNot(same(first.gameState)));
      expect(second.spawner, isNot(same(first.spawner)));
      expect(second.clock, isNot(same(first.clock)));
      expect(second.debug, isNot(same(first.debug)));
      expect(second.autoTapMode, AutoTapMode.human);
      expect(second.engine.wallet.balance, 0);
      expect(second.spawner.totalPops, 0);
      expect(second.debug.events, isEmpty);
      expect(second.clock.workloadValid, isTrue);
      expect(second.clock.isStopped, isFalse);
      expect(first.clock.completedSteps, steps);
      expect(first.isDisposed, isTrue);
      expect(normalEngine.wallet.balance, 4720);
      expect(AudioPlayerService.diagnosticSummary, audioBefore);
      await tester.binding.handlePopRoute();
      expect(second.clock.isStopped, isTrue);
      await tester.pumpAndSettle();
      expect(second.isDisposed, isTrue);
      expect(find.text('QA route test host'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('benchmark route finish preserves terminal evidence and disposes',
        (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      final audioBefore = AudioPlayerService.diagnosticSummary;
      await tester.pumpWidget(routeHost(navigatorKey));
      pushBenchmark(navigatorKey);
      await pumpRouteEntrance(tester);
      final session = tester.widget<GameScreen>(find.byType(GameScreen))
          .benchmarkSession!;
      expect(session.autoTapMode, isNull);
      expect(session.clock.workloadValid, isTrue);
      session.spawner.totalPops = 500;
      await tester.pump(const Duration(milliseconds: 20));
      expect(session.clock.isStopped, isTrue);
      final summary = session.engine.runLifecycle.latestSummary;
      expect(summary?.endReason, EndReason.victory);
      final steps = session.clock.completedSteps;
      expect(find.byType(RunEndOverlay), findsNothing);
      final finish = find.byKey(const ValueKey('qa-benchmark-finish'));
      expect(finish, findsOneWidget);
      await tester.tap(finish);
      await tester.pumpAndSettle();
      expect(find.text('QA route test host'), findsOneWidget);
      expect(find.byType(QaBenchmarkScreen), findsNothing);
      expect(session.isDisposed, isTrue);
      expect(session.clock.isStopped, isTrue);
      expect(session.clock.completedSteps, steps);
      expect(session.engine.runLifecycle.latestSummary, same(summary));
      expect(session.engine.wallet.balance, 0);
      expect(session.engine.lastRunReward, isNull);
      expect(session.engine.leaderboard.entries, isEmpty);
      expect(AudioPlayerService.diagnosticSummary, audioBefore);
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('bounded route automatically captures exact target and rejects stale callbacks',
        (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      final audioBefore = AudioPlayerService.diagnosticSummary;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final copied = <String>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await tester.pumpWidget(routeHost(navigatorKey));
      pushBenchmark(navigatorKey, mode: AutoTapMode.clean, targetSteps: 181);
      await pumpRouteEntrance(tester);
      final game = tester.widget<GameScreen>(find.byType(GameScreen));
      final session = game.benchmarkSession!;
      final staleCompletion = game.onBenchmarkCompleted!;
      final stop = find.byKey(const ValueKey('qa-benchmark-stop-report'));
      final staleStop = tester.widget<ElevatedButton>(stop).onPressed!;
      final reportFinder = find.byKey(const ValueKey('qa-benchmark-report-json'));
      expect(session.clock.isStopped, isFalse);
      staleCompletion();
      await tester.pump();
      expect(reportFinder, findsNothing);
      for (var i = 0; i < 100 && !session.clock.isStopped; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(session.clock.completedSteps, 181);
      expect(session.clock.targetReached, isTrue);
      expect(session.clock.workloadValid, isTrue);
      expect(session.clock.isStopped, isTrue);
      await tester.pump();
      expect(find.byType(GameScreen), findsNothing);
      expect(find.text('QA BENCHMARK REPORT'), findsOneWidget);
      final json = tester.widget<SelectableText>(reportFinder).data!;
      final report = jsonDecode(json) as Map<String, dynamic>;
      expect(report, equals({
        ...session.captureEvidence(),
        'captureReason': 'targetReached',
      }));
      expect(section(section(report, 'diagnostics'), 'buildProvenance'),
          section(section(session.captureEvidence(), 'diagnostics'),
              'buildProvenance'));
      expect(section(report, 'gameplay')['gameplayUpdates'], 181);
      expect(section(report, 'gameplay')['runState'], 'running');
      expect(section(report, 'gameplay')['endReason'], isNull);
      expect(session.isDisposed, isFalse);
      staleCompletion();
      staleStop();
      await tester.pump(const Duration(seconds: 5));
      expect(tester.widget<SelectableText>(reportFinder).data, json);
      expect(session.clock.completedSteps, 181);
      await tester.tap(find.byKey(const ValueKey('qa-benchmark-copy-report')));
      await tester.pump();
      expect(copied, [json]);
      await tester.tap(find.byKey(const ValueKey('qa-benchmark-report-finish')));
      await tester.pumpAndSettle();
      expect(session.isDisposed, isTrue);
      expect(find.text('QA route test host'), findsOneWidget);
      staleCompletion();
      staleStop();
      await tester.pump();
      expect(reportFinder, findsNothing);
      expect(session.engine.wallet.balance, 0);
      expect(session.engine.lastRunReward, isNull);
      expect(session.engine.leaderboard.entries, isEmpty);
      expect(AudioPlayerService.diagnosticSummary, audioBefore);
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('bounded route manual stop preserves incomplete target',
        (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(routeHost(navigatorKey));
      pushBenchmark(navigatorKey, mode: AutoTapMode.clean, targetSteps: 600);
      await pumpRouteEntrance(tester);
      final game = tester.widget<GameScreen>(find.byType(GameScreen));
      final session = game.benchmarkSession!;
      final steps = session.clock.completedSteps;
      expect(steps, greaterThan(0));
      expect(steps, lessThan(600));
      final before = session.captureEvidence();
      await tester.tap(find.byKey(const ValueKey('qa-benchmark-stop-report')));
      expect(session.clock.isStopped, isTrue);
      game.onBenchmarkCompleted!();
      await tester.pump();
      final finder = find.byKey(const ValueKey('qa-benchmark-report-json'));
      final json = tester.widget<SelectableText>(finder).data!;
      expect(jsonDecode(json), equals({
        ...before,
        'clock': {...section(before, 'clock'), 'stopped': true},
        'captureReason': 'operatorStopped',
      }));
      expect(session.clock.targetReached, isFalse);
      await tester.pump(const Duration(seconds: 5));
      expect(session.clock.completedSteps, steps);
      expect(tester.widget<SelectableText>(finder).data, json);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(session.isDisposed, isTrue);
      expect(find.text('QA route test host'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    for (final coincident in [false, true]) {
      testWidgets(
          'bounded route automatic terminal report preserves reason (coincident=$coincident)',
          (tester) async {
        final navigatorKey = GlobalKey<NavigatorState>();
        final target = coincident ? 61 : 600;
        await tester.pumpWidget(routeHost(navigatorKey));
        pushBenchmark(navigatorKey, targetSteps: target);
        await pumpRouteEntrance(tester);
        final session = tester.widget<GameScreen>(find.byType(GameScreen))
            .benchmarkSession!;
        if (coincident) {
          for (var i = 0; i < 80 && session.clock.completedSteps < target - 1; i++) {
            await tester.pump(const Duration(microseconds: 16667));
          }
          expect(session.clock.completedSteps, target - 1);
        }
        final before = session.clock.completedSteps;
        session.spawner.totalPops = 500;
        await tester.pump(const Duration(milliseconds: 20));
        expect(session.clock.isStopped, isTrue);
        expect(session.clock.completedSteps, before + 1);
        expect(session.clock.targetReached, coincident);
        expect(session.engine.runLifecycle.latestSummary?.endReason,
            EndReason.victory);
        await tester.pump();
        final finder = find.byKey(const ValueKey('qa-benchmark-report-json'));
        expect(find.byType(GameScreen), findsNothing);
        final json = tester.widget<SelectableText>(finder).data!;
        final report = jsonDecode(json) as Map<String, dynamic>;
        expect(report, equals({
          ...session.captureEvidence(),
          'captureReason': 'terminalRun',
        }));
        expect(section(report, 'clock')['targetReached'], coincident);
        expect(section(report, 'gameplay')['endReason'], 'victory');
        await tester.pump(const Duration(seconds: 5));
        expect(tester.widget<SelectableText>(finder).data, json);
        expect(session.clock.completedSteps, before + 1);
        await tester.tap(find.byKey(const ValueKey('qa-benchmark-report-finish')));
        await tester.pumpAndSettle();
        expect(session.isDisposed, isTrue);
        expect(session.engine.lastRunReward, isNull);
        expect(session.engine.wallet.balance, 0);
        expect(tester.takeException(), isNull);
        await expectStorageUnchanged();
      });
    }

    testWidgets('bounded route automatic target report preserves overload invalidity',
        (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(routeHost(navigatorKey));
      pushBenchmark(navigatorKey, mode: AutoTapMode.clean, targetSteps: 61);
      await pumpRouteEntrance(tester);
      final session = tester.widget<GameScreen>(find.byType(GameScreen))
          .benchmarkSession!;
      for (var i = 0; i < 80 && session.clock.completedSteps < 57; i++) {
        await tester.pump(const Duration(microseconds: 16667));
      }
      expect(session.clock.completedSteps, 57);
      expect(session.clock.workloadValid, isTrue);
      await tester.pump(const Duration(milliseconds: 100));
      expect(session.clock.completedSteps, 61);
      expect(session.clock.targetReached, isTrue);
      expect(session.clock.catchUpLimitHits, 1);
      expect(session.clock.pendingSteps, 2);
      expect(session.clock.workloadValid, isFalse);
      await tester.pump();
      final finder = find.byKey(const ValueKey('qa-benchmark-report-json'));
      final json = tester.widget<SelectableText>(finder).data!;
      final report = jsonDecode(json) as Map<String, dynamic>;
      expect(report, equals({
        ...session.captureEvidence(),
        'captureReason': 'targetReached',
      }));
      expect(section(report, 'clock')['workloadValid'], isFalse);
      expect(section(report, 'clock')['targetReached'], isTrue);
      expect(section(report, 'clock')['pendingSteps'], 2);
      final overload = overloadFields(report);
      expect(overload['totalHits'], 1);
      expect(overload['omittedEvents'], 0);
      final event = (overload['events']! as List).single as Map;
      expect(event['hitIndex'], 1);
      expect(event['completedStepsBefore'], 57);
      expect(event['activeDeltaMicros'], 100000);
      expect(event['dueSteps'], 6);
      expect(event['pendingUnitsAfterDelta'],
          (event['pendingUnitsBeforeDelta'] as int) + 6000000);
      expect(overload['peakEvent'], equals(event));
      await tester.pump(const Duration(seconds: 5));
      expect(tester.widget<SelectableText>(finder).data, json);
      expect(session.clock.completedSteps, 61);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(session.isDisposed, isTrue);
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    for (final automatic in [false, true]) {
      testWidgets('engine identity route exports frozen labeled JSON (automatic=$automatic)',
          (tester) async {
        final navigatorKey = GlobalKey<NavigatorState>();
        final audioBefore = AudioPlayerService.diagnosticSummary;
        await tester.pumpWidget(routeHost(navigatorKey));
        pushBenchmark(
          navigatorKey,
          targetSteps: automatic ? 61 : null,
          enableTimingDrain: true,
          frameIdentity: QaBenchmarkFrameIdentity.engineFrameNumber,
        );
        await pumpRouteEntrance(tester);
        final route = tester.widget<QaBenchmarkScreen>(
            find.byType(QaBenchmarkScreen));
        final game = tester.widget<GameScreen>(find.byType(GameScreen));
        final session = game.benchmarkSession!;
        final tracker = session.frameOwnership;
        expect(route.frameIdentity, QaBenchmarkFrameIdentity.engineFrameNumber);
        expect(tracker.identity, route.frameIdentity);
        expect(session.clock.isStopped, isFalse);
        expect(session.clock.workloadValid, isTrue);

        // The test dispatcher exposes read-only frameData. Seed fixture
        // IDs to exercise the mounted receipt and report path without
        // claiming native engine-issued registration has been verified.
        final firstId =
            tester.platformDispatcher.frameData.frameNumber + 1000000;
        final lateId = firstId + 2;
        final missingId = firstId + 4;
        for (final id in [firstId, lateId, missingId]) {
          expect(tracker.registerObservedFrame(
              schedulerTimestampUs: id, engineFrameNumber: id), isTrue);
        }
        final callback = tester.platformDispatcher.onReportTimings!;
        final stats = session.gameState.qaFlutterFrameTimingStats!;
        final before = tracker.reportFields;
        final samplesBefore = stats.samples;
        final first = timing_fixture.frame(
            number: firstId, wait: 1000, build: 2000, queue: 1000,
            raster: 18000, start: firstId + 100);
        final foreign = timing_fixture.frame(
            number: firstId + 1, wait: 1000, build: 2000, queue: 1000,
            raster: 18000, start: lateId);
        final unavailable = timing_fixture.frame(
            number: -1, wait: 1000, build: 2000, queue: 1000,
            raster: 18000, start: missingId);
        final late = timing_fixture.frame(
            number: lateId, wait: 1000, build: 2000, queue: 1000,
            raster: 18000, start: lateId + 100);
        callback([first, foreign, unavailable, first]);
        expect(tracker.reportFields['matchedFrames'],
            (before['matchedFrames'] as int) + 1);
        expect(tracker.reportFields['unmatchedTimings'],
            (before['unmatchedTimings'] as int) + 3);
        expect(stats.samples, samplesBefore + 4);

        if (automatic) {
          for (var i = 0; i < 100 && !session.clock.isStopped; i++) {
            await tester.pump(const Duration(milliseconds: 20));
          }
          expect(session.clock.completedSteps, 61);
          expect(session.clock.targetReached, isTrue);
        } else {
          await tester.tap(
              find.byKey(const ValueKey('qa-benchmark-stop-report')));
        }
        expect(session.clock.isStopped, isTrue);
        expect(session.clock.workloadValid, isTrue);
        final steps = session.clock.completedSteps;
        final snapshot = session.captureEvidence();
        final beforeLate = tracker.reportFields;
        final samplesAtStop = stats.samples;
        final drain = find.byKey(const ValueKey('qa-benchmark-timing-drain'));
        final finder = find.byKey(const ValueKey('qa-benchmark-report-json'));
        await tester.pump();
        expect(drain, findsOneWidget);
        expect(finder, findsNothing);
        expect(tracker.isSealed, isTrue);
        expect(tracker.isFrozen, isFalse);

        await tester.pump(const Duration(milliseconds: 1499));
        expect(drain, findsOneWidget);
        expect(finder, findsNothing);
        callback([foreign, late, late, unavailable]);
        expect(tracker.reportFields['matchedFrames'],
            (beforeLate['matchedFrames'] as int) + 1);
        expect(tracker.reportFields['matchedAfterSeal'],
            (beforeLate['matchedAfterSeal'] as int) + 1);
        expect(tracker.reportFields['unmatchedTimings'],
            (beforeLate['unmatchedTimings'] as int) + 3);
        expect(stats.samples, samplesAtStop);
        expect(session.clock.completedSteps, steps);
        expect(session.captureEvidence(), equals(snapshot));
        await tester.pump(const Duration(milliseconds: 1));
        expect(drain, findsNothing);
        expect(find.byType(GameScreen), findsNothing);
        expect(tracker.isFrozen, isTrue);
        final frozen = tracker.reportFields;
        expect(frozen['pendingFrames'], greaterThanOrEqualTo(1));
        expect(frozen['allRegisteredMatched'], isFalse);
        final json = tester.widget<SelectableText>(finder).data!;
        expect(jsonDecode(json), equals({
          ...snapshot,
          'captureReason': automatic ? 'targetReached' : 'operatorStopped',
          'diagnostics': {
            ...section(snapshot, 'diagnostics'),
            'ownedFrameTiming': session.ownedFrameTimingReport,
            'frameOwnership': {
              ...frozen,
              'identityPolicy': 'engineFrameNumber',
              'receiptPolicy': 'fixedWindowAfterStop',
              'configuredDrainMilliseconds': 1500,
              'legacyTimingScope': 'receiptCutoffAtStop',
            },
          },
        }));
        callback([late, timing_fixture.frame(
            number: missingId, wait: 1000, build: 2000, queue: 1000,
            raster: 18000, start: missingId + 100)]);
        await tester.pump(const Duration(seconds: 2));
        expect(tracker.reportFields, equals(frozen));
        expect(tester.widget<SelectableText>(finder).data, json);
        expect(session.clock.completedSteps, steps);
        await tester.tap(
            find.byKey(const ValueKey('qa-benchmark-report-finish')));
        await tester.pumpAndSettle();
        expect(session.isDisposed, isTrue);
        expect(tracker.reportFields, equals(frozen));
        expect(find.text('QA route test host'), findsOneWidget);
        expect(AudioPlayerService.diagnosticSummary, audioBefore);
        expect(tester.takeException(), isNull);
        await expectStorageUnchanged();
      });
    }

    testWidgets('timing drain preserves stop snapshot and freezes late ownership JSON',
        (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      final audioBefore = AudioPlayerService.diagnosticSummary;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final copied = <String>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await tester.pumpWidget(routeHost(navigatorKey));
      pushBenchmark(navigatorKey, enableTimingDrain: true);
      await pumpRouteEntrance(tester);
      final game = tester.widget<GameScreen>(find.byType(GameScreen));
      final session = game.benchmarkSession!;
      final tracker = session.frameOwnership;
      await tester.pump(const Duration(milliseconds: 20));
      final stamp = tester.binding.currentSystemFrameTimeStamp.inMicroseconds;
      final reportTimings = tester.platformDispatcher.onReportTimings!;
      final late = timing_fixture.frame(
          number: 1, wait: 1000, build: 2000, queue: 1000,
          raster: 18000, start: stamp);
      final foreign = timing_fixture.frame(
          number: 2, wait: 1000, build: 2000, queue: 1000,
          raster: 18000, start: stamp + 1);
      final stop = find.byKey(const ValueKey('qa-benchmark-stop-report'));
      final drain = find.byKey(const ValueKey('qa-benchmark-timing-drain'));
      final finder = find.byKey(const ValueKey('qa-benchmark-report-json'));
      final staleStop = tester.widget<ElevatedButton>(stop).onPressed!;
      final ownershipBefore = tracker.reportFields;
      expect(tracker.pendingCount, greaterThan(1));
      staleStop();
      final snapshot = session.captureEvidence();
      final steps = session.clock.completedSteps;
      expect(session.clock.isStopped, isTrue);
      expect(tracker.isSealed, isTrue);
      expect(tracker.isFrozen, isFalse);
      staleStop();
      await tester.pump();
      expect(drain, findsOneWidget);
      expect(find.byType(GameScreen), findsOneWidget);
      expect(finder, findsNothing);
      expect(tester.widget<ElevatedButton>(stop).onPressed, isNull);

      await tester.pump(const Duration(milliseconds: 1499));
      expect(drain, findsOneWidget);
      expect(finder, findsNothing);
      expect(session.clock.completedSteps, steps);
      expect(session.captureEvidence(), equals(snapshot));
      reportTimings([late, foreign, late]);
      expect(tracker.reportFields['matchedFrames'],
          (ownershipBefore['matchedFrames'] as int) + 1);
      expect(tracker.reportFields['matchedAfterSeal'],
          (ownershipBefore['matchedAfterSeal'] as int) + 1);
      expect(tracker.reportFields['unmatchedTimings'],
          (ownershipBefore['unmatchedTimings'] as int) + 2);
      expect(session.captureEvidence(), equals(snapshot));
      // Deliberately mutate the isolated legacy collector after stop to
      // prove the exported report uses the original snapshot, not a re-read.
      session.gameState.qaFrameGapStats!.record(
          rawDeltaSeconds: 0.2, runSeconds: 1.0);
      expect(session.captureEvidence(), isNot(equals(snapshot)));
      staleStop();
      await tester.pump(const Duration(milliseconds: 1));
      expect(drain, findsNothing);
      expect(find.byType(GameScreen), findsNothing);
      expect(finder, findsOneWidget);
      expect(tracker.isFrozen, isTrue);
      final frozen = tracker.reportFields;
      expect(frozen['pendingFrames'], greaterThan(0));
      expect(frozen['allRegisteredMatched'], isFalse);
      final json = tester.widget<SelectableText>(finder).data!;
      expect(jsonDecode(json), equals({
        ...snapshot,
        'captureReason': 'operatorStopped',
        'diagnostics': {
          ...section(snapshot, 'diagnostics'),
          'frameOwnership': {
            ...frozen,
            'receiptPolicy': 'fixedWindowAfterStop',
            'configuredDrainMilliseconds': 1500,
            'legacyTimingScope': 'receiptCutoffAtStop',
          },
        },
      }));
      reportTimings([foreign, late]);
      staleStop();
      await tester.pump(const Duration(seconds: 2));
      expect(tracker.reportFields, equals(frozen));
      expect(tester.widget<SelectableText>(finder).data, json);
      expect(session.clock.completedSteps, steps);
      await tester.tap(find.byKey(const ValueKey('qa-benchmark-copy-report')));
      await tester.pump();
      expect(copied, [json]);
      await tester.tap(find.byKey(const ValueKey('qa-benchmark-report-finish')));
      await tester.pumpAndSettle();
      expect(session.isDisposed, isTrue);
      expect(tracker.reportFields, equals(frozen));
      expect(find.text('QA route test host'), findsOneWidget);
      expect(AudioPlayerService.diagnosticSummary, audioBefore);
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    for (final terminal in [false, true]) {
      testWidgets('automatic timing drain preserves capture reason (terminal=$terminal)',
          (tester) async {
        final navigatorKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(routeHost(navigatorKey));
        pushBenchmark(navigatorKey, targetSteps: 61, enableTimingDrain: true);
        await pumpRouteEntrance(tester);
        final game = tester.widget<GameScreen>(find.byType(GameScreen));
        final session = game.benchmarkSession!;
        final tracker = session.frameOwnership;
        final staleCompletion = game.onBenchmarkCompleted!;
        final drain = find.byKey(const ValueKey('qa-benchmark-timing-drain'));
        final finder = find.byKey(const ValueKey('qa-benchmark-report-json'));
        expect(session.clock.isStopped, isFalse);
        staleCompletion();
        await tester.pump();
        expect(drain, findsNothing);
        if (terminal) session.spawner.totalPops = 500;
        for (var i = 0; i < 100 && !session.clock.isStopped; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(session.clock.isStopped, isTrue);
        expect(session.clock.targetReached, !terminal);
        expect(session.clock.workloadValid, isTrue);
        if (!terminal) expect(session.clock.completedSteps, 61);
        final steps = session.clock.completedSteps;
        final snapshot = session.captureEvidence();
        final finalStamp =
            tester.binding.currentSystemFrameTimeStamp.inMicroseconds;
        final before = tracker.reportFields;
        final callback = tester.platformDispatcher.onReportTimings!;
        final finalTiming = timing_fixture.frame(
            number: 1, wait: 1000, build: 2000, queue: 1000,
            raster: 18000, start: finalStamp);
        await tester.pump();
        expect(drain, findsOneWidget);
        expect(finder, findsNothing);
        expect(tracker.isSealed, isTrue);
        expect(tracker.isFrozen, isFalse);
        staleCompletion();
        callback([finalTiming]);
        expect(tracker.reportFields['matchedAfterSeal'],
            (before['matchedAfterSeal'] as int) + 1);
        await tester.pump(const Duration(milliseconds: 1499));
        expect(drain, findsOneWidget);
        expect(finder, findsNothing);
        expect(session.clock.completedSteps, steps);
        staleCompletion();
        await tester.pump(const Duration(milliseconds: 1));
        expect(drain, findsNothing);
        expect(find.byType(GameScreen), findsNothing);
        expect(tracker.isFrozen, isTrue);
        final frozen = tracker.reportFields;
        final json = tester.widget<SelectableText>(finder).data!;
        expect(jsonDecode(json), equals({
          ...snapshot,
          'captureReason': terminal ? 'terminalRun' : 'targetReached',
          'diagnostics': {
            ...section(snapshot, 'diagnostics'),
            'frameOwnership': {
              ...frozen,
              'receiptPolicy': 'fixedWindowAfterStop',
              'configuredDrainMilliseconds': 1500,
              'legacyTimingScope': 'receiptCutoffAtStop',
            },
          },
        }));
        staleCompletion();
        callback([finalTiming]);
        await tester.pump(const Duration(seconds: 2));
        expect(tracker.reportFields, equals(frozen));
        expect(tester.widget<SelectableText>(finder).data, json);
        expect(session.clock.completedSteps, steps);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(session.isDisposed, isTrue);
        expect(tester.takeException(), isNull);
        await expectStorageUnchanged();
      });
    }

    testWidgets('leaving timing drain cancels cutoff and protects fresh route',
        (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(routeHost(navigatorKey));
      pushBenchmark(navigatorKey, enableTimingDrain: true);
      await pumpRouteEntrance(tester);
      final firstGame = tester.widget<GameScreen>(find.byType(GameScreen));
      final first = firstGame.benchmarkSession!;
      final staleCompletion = firstGame.onBenchmarkCompleted!;
      final stop = find.byKey(const ValueKey('qa-benchmark-stop-report'));
      final drain = find.byKey(const ValueKey('qa-benchmark-timing-drain'));
      final finder = find.byKey(const ValueKey('qa-benchmark-report-json'));
      final staleStop = tester.widget<ElevatedButton>(stop).onPressed!;
      final staleTimings = tester.platformDispatcher.onReportTimings!;
      final stamp = tester.binding.currentSystemFrameTimeStamp.inMicroseconds;
      staleStop();
      await tester.pump();
      expect(drain, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(first.isDisposed, isTrue);
      expect(first.frameOwnership.isFrozen, isTrue);
      final frozen = first.frameOwnership.reportFields;
      final steps = first.clock.completedSteps;
      expect(find.text('QA route test host'), findsOneWidget);
      expect(finder, findsNothing);

      pushBenchmark(navigatorKey, enableTimingDrain: true);
      await pumpRouteEntrance(tester);
      final second = tester.widget<GameScreen>(find.byType(GameScreen))
          .benchmarkSession!;
      expect(second, isNot(same(first)));
      expect(second.frameOwnership.isFrozen, isFalse);
      expect(second.clock.isStopped, isFalse);
      staleStop();
      staleCompletion();
      // The dispatcher callback may be replaced by the new screen. It is
      // not a session-specific callback, so only check frozen old evidence.
      staleTimings([timing_fixture.frame(
          number: 1, wait: 1000, build: 2000, queue: 1000,
          raster: 18000, start: stamp)]);
      for (var i = 0; i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(first.frameOwnership.reportFields, equals(frozen));
      expect(first.clock.completedSteps, steps);
      expect(second.clock.isStopped, isFalse);
      expect(second.frameOwnership.isSealed, isFalse);
      expect(finder, findsNothing);
      expect(drain, findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(second.isDisposed, isTrue);
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('benchmark report stops active run and copies exact frozen JSON',
        (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      final normalEngine = TJEngine();
      await normalEngine.loadAll();
      final audioBefore = AudioPlayerService.diagnosticSummary;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final copied = <String>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await tester.pumpWidget(routeHost(navigatorKey));
      pushBenchmark(navigatorKey, mode: AutoTapMode.clean);
      await pumpRouteEntrance(tester);
      final session = tester.widget<GameScreen>(find.byType(GameScreen))
          .benchmarkSession!;
      expect(session.engine.runLifecycle.state, RunState.running);
      expect(session.clock.completedSteps, greaterThan(0));
      expect(session.clock.isStopped, isFalse);
      final stop = find.byKey(const ValueKey('qa-benchmark-stop-report'));
      final reportFinder =
          find.byKey(const ValueKey('qa-benchmark-report-json'));
      final copy = find.byKey(const ValueKey('qa-benchmark-copy-report'));
      final staleStop = tester.widget<ElevatedButton>(stop).onPressed!;
      final steps = session.clock.completedSteps;
      final expected = session.captureEvidence();
      await tester.tap(stop);
      expect(session.clock.isStopped, isTrue);
      staleStop();
      await tester.pump();
      expect(find.byType(GameScreen), findsNothing);
      expect(find.text('QA BENCHMARK REPORT'), findsOneWidget);
      expect(stop, findsNothing);
      expect(session.isDisposed, isFalse);
      final json = tester.widget<SelectableText>(reportFinder).data!;
      final report = jsonDecode(json) as Map<String, dynamic>;
      expect(report, equals({
        ...expected,
        'clock': {...section(expected, 'clock'), 'stopped': true},
        'captureReason': 'operatorStopped',
      }));
      expect(section(report, 'gameplay')['runState'], 'running');
      expect(section(report, 'gameplay')['endReason'], isNull);
      expect(section(report, 'clock')['completedSteps'], steps);
      await tester.pump(const Duration(seconds: 5));
      expect(session.clock.completedSteps, steps);
      expect(tester.widget<SelectableText>(reportFinder).data, json);
      await tester.tap(copy);
      await tester.pump();
      expect(copied, [json]);
      expect(find.text('Benchmark report copied'), findsOneWidget);
      expect(session.clock.completedSteps, steps);
      expect(tester.widget<SelectableText>(reportFinder).data, json);
      await tester.tap(find.byKey(const ValueKey('qa-benchmark-report-finish')));
      await tester.pumpAndSettle();
      expect(find.text('QA route test host'), findsOneWidget);
      expect(find.byType(QaBenchmarkScreen), findsNothing);
      expect(session.isDisposed, isTrue);
      expect(session.clock.completedSteps, steps);
      expect(session.engine.lastRunReward, isNull);
      expect(session.engine.wallet.balance, 0);
      expect(normalEngine.wallet.balance, 4720);
      expect(AudioPlayerService.diagnosticSummary, audioBefore);
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('benchmark terminal report preserves reason and retries clipboard',
        (tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      final audioBefore = AudioPlayerService.diagnosticSummary;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final attempted = <String>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          attempted.add((call.arguments as Map)['text'] as String);
          if (attempted.length == 1) {
            throw PlatformException(code: 'test-clipboard-unavailable');
          }
        }
        return null;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await tester.pumpWidget(routeHost(navigatorKey));
      pushBenchmark(navigatorKey);
      await pumpRouteEntrance(tester);
      final session = tester.widget<GameScreen>(find.byType(GameScreen))
          .benchmarkSession!;
      session.spawner.totalPops = 500;
      await tester.pump(const Duration(milliseconds: 20));
      expect(session.clock.isStopped, isTrue);
      final summary = session.engine.runLifecycle.latestSummary;
      expect(summary?.endReason, EndReason.victory);
      final steps = session.clock.completedSteps;
      final expected = session.captureEvidence();
      await tester.tap(find.byKey(const ValueKey('qa-benchmark-stop-report')));
      await tester.pump();
      expect(find.byType(GameScreen), findsNothing);
      final reportFinder =
          find.byKey(const ValueKey('qa-benchmark-report-json'));
      final copy = find.byKey(const ValueKey('qa-benchmark-copy-report'));
      final json = tester.widget<SelectableText>(reportFinder).data!;
      expect(jsonDecode(json), equals({
        ...expected,
        'captureReason': 'terminalRun',
      }));
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(attempted, [json]);
      expect(find.text('Unable to copy report — select text or retry'),
          findsOneWidget);
      expect(tester.widget<ElevatedButton>(copy).onPressed, isNotNull);
      expect(tester.widget<SelectableText>(reportFinder).data, json);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(attempted, [json, json]);
      expect(find.text('Benchmark report copied'), findsOneWidget);
      expect(tester.widget<SelectableText>(reportFinder).data, json);
      expect(session.clock.completedSteps, steps);
      expect(session.engine.runLifecycle.latestSummary, same(summary));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('QA route test host'), findsOneWidget);
      expect(session.isDisposed, isTrue);
      expect(session.clock.completedSteps, steps);
      expect(session.engine.lastRunReward, isNull);
      expect(session.engine.leaderboard.entries, isEmpty);
      expect(AudioPlayerService.diagnosticSummary, audioBefore);
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('mounted benchmark excludes repeated muted ticker intervals',
        (tester) async {
      final session = await fresh();
      final audioBefore = AudioPlayerService.diagnosticSummary;
      await tester.pumpWidget(benchmarkGame(session));
      await tester.pump();
      expectMountedSteps(session, 0);
      await tester.pump(const Duration(milliseconds: 50));
      expectMountedSteps(session, 3);

      for (var cycle = 0; cycle < 2; cycle++) {
        final before = 3 + cycle;
        // Preserve sub-step time across the interruption, not the gap.
        await tester.pump(const Duration(microseconds: 16666));
        expectMountedSteps(session, before);
        await tester.pumpWidget(benchmarkGame(session, enabled: false));
        await tester.pump(const Duration(seconds: 5));
        expectMountedSteps(session, before);
        await tester.pumpWidget(benchmarkGame(session));
        await tester.pump();
        expectMountedSteps(session, before);
        await tester.pump(const Duration(microseconds: 1));
        expectMountedSteps(session, before + 1);
      }

      await tester.pumpWidget(const SizedBox.shrink());
      expect(session.clock.isStopped, isTrue);
      await tester.pump(const Duration(seconds: 1));
      expectMountedSteps(session, 5);
      expect(AudioPlayerService.diagnosticSummary, audioBefore);
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('initially muted benchmark starts with zero logical time',
        (tester) async {
      final session = await fresh();
      await tester.pumpWidget(benchmarkGame(session, enabled: false));
      await tester.pump(const Duration(seconds: 4));
      expectMountedSteps(session, 0);
      expect(session.clock.isStopped, isFalse);

      await tester.pumpWidget(benchmarkGame(session));
      await tester.pump();
      expectMountedSteps(session, 0);
      await tester.pump(const Duration(milliseconds: 50));
      expectMountedSteps(session, 3);

      await tester.pumpWidget(const SizedBox.shrink());
      expect(session.clock.isStopped, isTrue);
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('native pause and silent resume establish a fresh ticker epoch',
        (tester) async {
      final session = await fresh();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      Future<void> nativeLifecycle(String method) async {
        await messenger.handlePlatformMessage(
          'com.cube23.balloonburst/lifecycle',
          const StandardMethodCodec().encodeMethodCall(MethodCall(method)),
          (_) {},
        );
      }

      await tester.pumpWidget(benchmarkGame(session));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expectMountedSteps(session, 3);

      await nativeLifecycle('nativePause');
      await tester.pump(const Duration(seconds: 3));
      expectMountedSteps(session, 3);
      expect(session.clock.isStopped, isFalse);
      await nativeLifecycle('nativeResumeSilent');
      await tester.pump();
      expectMountedSteps(session, 3);
      await tester.pump(const Duration(milliseconds: 50));
      expectMountedSteps(session, 6);

      await tester.pumpWidget(const SizedBox.shrink());
      expect(session.clock.isStopped, isTrue);
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('mounted no-input gameplay matches across frame schedules',
        (tester) async {
      Future<List<Map<String, Object?>>> runSchedule(
          List<int> frameMicroseconds) async {
        expect(frameMicroseconds.fold<int>(0, (a, b) => a + b), 100000);
        final session = await fresh();
        final checkpoints = <Map<String, Object?>>[];
        await tester.pumpWidget(benchmarkGame(session));
        await tester.pump();
        expectMountedSteps(session, 0);

        for (var second = 1; second <= 4; second++) {
          for (var block = 0; block < 10; block++) {
            for (final us in frameMicroseconds) {
              await tester.pump(Duration(microseconds: us));
            }
          }
          expectMountedSteps(session, second * 60);
          expect(session.clock.isStopped, isFalse);
          final canvas = tester.widget<GameCanvas>(find.byType(GameCanvas));
          final run = session.engine.runLifecycle.getSnapshot();
          final spawner = session.spawner;
          expect(run.state, RunState.running);
          expect(run.pops, 0);
          expect(run.misses, 0);
          expect(run.escapes, 0);
          if (second >= 2) {
            expect(canvas.balloons, isNotEmpty,
                reason: 'Equivalence must include actual spawned balloons');
          }
          // Capture values rather than the mutable list owned by GameScreen.
          // Exclude wall timestamps, run IDs and renderer-only diagnostics.
          checkpoints.add(<String, Object?>{
            'steps': session.clock.completedSteps,
            'engineElapsed': session.engine.difficulty.elapsed,
            'difficultyLevel': session.engine.difficulty.level,
            'gameplayUpdates': session.gameState.framesSinceStart,
            'world': spawner.currentWorld,
            'spawnInterval': spawner.spawnInterval,
            'effectiveSpawnInterval': spawner.effectiveSpawnInterval,
            'targetSpawnInterval': spawner.targetSpawnInterval,
            'lastSpawnBatch': spawner.lastSpawnBatch,
            'speedMultiplier': spawner.combinedSpeedMultiplier,
            'totalPops': spawner.totalPops,
            'score': run.score,
            'misses': run.misses,
            'escapes': run.escapes,
            'accuracy': run.accuracy01,
            'controllerAccuracy': canvas.recentAccuracy,
            'balloons': [
              for (final balloon in canvas.balloons)
                [
                  balloon.id,
                  balloon.type.name,
                  balloon.y,
                  balloon.xOffset,
                  balloon.baseXOffset,
                  balloon.phase,
                  balloon.age,
                  balloon.isPopped,
                  balloon.ribbonGroupId,
                ],
            ],
          });
        }

        await tester.pumpWidget(const SizedBox.shrink());
        expect(session.clock.isStopped, isTrue);
        expect(tester.takeException(), isNull);
        await expectStorageUnchanged();
        return checkpoints;
      }

      final fast = await runSchedule(List<int>.filled(10, 10000));
      final slow = await runSchedule([50000, 50000]);
      final irregular = await runSchedule([1000, 49000, 17000, 33000]);

      expect(slow, equals(fast),
          reason: '20 FPS schedule must match 100 FPS logical workload');
      expect(irregular, equals(fast),
          reason: 'Irregular frame grouping must not change simulation state');
    });

    for (final reason in [EndReason.victory, EndReason.escapeLimit]) {
      testWidgets('mounted benchmark stops mid-batch on ${reason.name}',
          (tester) async {
        final session = await fresh();
        final audioBefore = AudioPlayerService.diagnosticSummary;
        var exits = 0;
        final finish = find.byKey(const ValueKey('qa-benchmark-finish'));
        await tester.pumpWidget(benchmarkGame(session,
            onMainMenu: () { exits++; }));
        await tester.pump();
        expect(finish, findsNothing);
        expect(exits, 0);
        await tester.pump(const Duration(milliseconds: 50));
        expectMountedSteps(session, 3);
        expect(session.engine.runLifecycle.state, RunState.running);

        final canvas = tester.widget<GameCanvas>(find.byType(GameCanvas));
        expect(canvas.balloons, isEmpty);
        final victory = reason == EndReason.victory;
        if (victory) {
          // Deliberately stage the existing victory condition. Exercise the
          // actual early-return path, not a synthetic clock callback.
          session.spawner.totalPops = 500;
        } else {
          // At phase zero each standard balloon rises two pixels per step.
          // Starting at -13, all three cross the -16 exit on step two,
          // triggering the actual escape-limit path.
          canvas.balloons.addAll([
            for (var i = 0; i < 3; i++)
              Balloon(id: 'qa-terminal-$i', y: -13, phase: 0),
          ]);
        }

        // Four logical steps available. Victory occurs on the first;
        // escape failure on the second. Neither may execute later steps.
        await tester.pump(const Duration(microseconds: 66667));
        final expectedSteps = victory ? 4 : 5;
        final expectedUpdates = victory ? 3 : 5;
        final expectedBacklog = victory ? 3 : 2;
        final summary = session.engine.runLifecycle.latestSummary;
        expect(summary, isNotNull);
        expect(summary!.endReason, reason);
        expect(summary.escapes, victory ? 0 : 3);
        expect(session.engine.runLifecycle.state, RunState.ended);

        void expectFrozen() {
          expect(session.clock.isStopped, isTrue);
          expect(session.clock.completedSteps, expectedSteps);
          expect(session.clock.pendingSteps, expectedBacklog);
          expect(session.clock.elapsedMilliseconds, expectedSteps * 1000 ~/ 60);
          expect(session.clock.catchUpLimitHits, 0);
          expect(session.clock.workloadValid, isTrue);
          expect(session.engine.difficulty.elapsed,
              closeTo(expectedSteps / 60, 1e-9));
          // Legacy early victory skips the controller update. An escape
          // terminal step completes that update before stopping the clock.
          expect(session.gameState.framesSinceStart, expectedUpdates);
          expect(session.engine.runLifecycle.latestSummary, same(summary));
          expect(session.engine.wallet.balance, 0);
          expect(session.engine.lastRunReward, isNull);
          expect(session.engine.leaderboard.entries, isEmpty);
        }

        expectFrozen();
        expect(tester.widget<GameCanvas>(find.byType(GameCanvas)).balloons,
            isEmpty);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 200));
        expectFrozen();
        expect(find.byType(RunEndOverlay), findsNothing);
        expect(find.text('QA BENCHMARK ENDED'), findsOneWidget);
        expect(find.text(reason.name), findsOneWidget);
        expect(find.text('REPLAY'), findsNothing);
        expect(find.text('REVIVE (50 Coins)'), findsNothing);
        expect(find.text('VIEW LEADERBOARD'), findsNothing);
        expect(find.byKey(const ValueKey('endless-main-menu')), findsNothing);
        expect(finish, findsOneWidget);
        expect(exits, 0);
        await tester.tap(finish);
        await tester.pump();
        expect(exits, 1);
        expectFrozen();
        final evidence = session.captureEvidence();
        final gameplay = section(evidence, 'gameplay');
        final snapshot = session.engine.runLifecycle.getSnapshot();
        expect(gameplay['runState'], 'ended');
        expect(gameplay['endReason'], reason.name);
        expect(gameplay['score'], snapshot.score);
        expect(gameplay['pops'], snapshot.pops);
        expect(gameplay['misses'], snapshot.misses);
        expect(gameplay['escapes'], snapshot.escapes);
        expect(gameplay['accuracy01'], snapshot.accuracy01);
        expect(gameplay['gameplayUpdates'], expectedUpdates);
        expect(section(evidence, 'clock')['completedSteps'], expectedSteps);
        expect(section(evidence, 'clock')['pendingSteps'], expectedBacklog);
        expect(section(evidence, 'clock')['stopped'], isTrue);
        expect(jsonDecode(jsonEncode(evidence)), equals(evidence));
        await tester.pumpWidget(const SizedBox.shrink());
        // Verify the completed run stays frozen after its owner unmounts.
        await tester.pump(const Duration(seconds: 2));
        expect(exits, 1);
        expectFrozen();
        expect(AudioPlayerService.diagnosticSummary, audioBefore);
        expect(tester.takeException(), isNull);
        await expectStorageUnchanged();
      });
    }

    testWidgets('mounted benchmark ignores manual hit and miss attempts',
        (tester) async {
      final session = await fresh();
      final audioBefore = AudioPlayerService.diagnosticSummary;
      await tester.pumpWidget(benchmarkGame(session));
      await tester.pump();
      // Finish the real intro and allow the seeded spawner to produce
      // balloons, so the ordinary input eligibility gates are open.
      for (var i = 0; i < 50; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expectMountedSteps(session, 150);
      expect(find.byType(CarnivalIntroOverlay), findsNothing);
      final finder = find.byType(GameCanvas);
      final canvas = tester.widget<GameCanvas>(finder);
      expect(canvas.balloons.any((balloon) => !balloon.isPopped), isTrue);
      final size = tester.getSize(finder);
      final origin = tester.getTopLeft(finder);
      final target = Offset(size.width / 2, size.height / 2);
      // Stage an unambiguous on-screen target, then test both real gestures
      // and the exposed gameplay callback without advancing logical time.
      canvas.balloons
        ..clear()
        ..add(Balloon(id: 'qa-manual-hit', y: target.dy));
      await tester.pump();
      expect(session.engine.input.consumeTap(), isFalse);
      final mountedCanvas = tester.widget<GameCanvas>(finder);
      await tester.tapAt(origin + target);
      await tester.tapAt(origin + const Offset(25, 250));
      mountedCanvas.onTapDown(TapDownDetails(
        localPosition: target,
        globalPosition: origin + target,
      ));
      await tester.pump();

      expectMountedSteps(session, 150);
      final run = session.engine.runLifecycle.getSnapshot();
      expect(run.state, RunState.running);
      expect(run.pops, 0);
      expect(run.misses, 0);
      expect(run.score, 0);
      expect(run.streak, 0);
      expect(session.spawner.totalPops, 0);
      expect(session.spawner.recentHits, 0);
      expect(session.spawner.recentMisses, 0);
      expect(session.engine.input.consumeTap(), isFalse);
      final after = tester.widget<GameCanvas>(finder);
      expect(after.balloons.single.id, 'qa-manual-hit');
      expect(after.balloons.single.isPopped, isFalse);
      expect(after.particles, isEmpty);
      expect(after.shockwaves, isEmpty);
      expect(after.missPopups, isEmpty);
      expect(after.scoreBursts, isEmpty);
      expect(session.engine.wallet.balance, 0);
      expect(AudioPlayerService.diagnosticSummary, audioBefore);

      await tester.pumpWidget(const SizedBox.shrink());
      expect(session.clock.isStopped, isTrue);
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('mounted benchmark ignores legacy auto-tap settings and hides controls',
        (tester) async {
      final session = await fresh();
      final audioBefore = AudioPlayerService.diagnosticSummary;
      // Deliberately inject legacy QA settings; they are not authorization
      // to activate a controlled benchmark workload.
      session.gameState.autoTapEnabled = true;
      await tester.pumpWidget(benchmarkGame(session));
      await tester.pump();
      for (var i = 0; i < 50; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.byType(CarnivalIntroOverlay), findsNothing);
      final finder = find.byType(GameCanvas);
      expect(tester.widget<GameCanvas>(finder).balloons, isNotEmpty);
      await tester.tap(find.byTooltip('Show debug HUD'));
      await tester.pump();
      expect(tester.widget<GameCanvas>(finder).showHud, isTrue);
      expect(find.text('AUTO: ON'), findsNothing);
      expect(find.text('AUTO: OFF'), findsNothing);
      expect(find.text('MODE: CLEAN'), findsNothing);
      expect(find.text('MODE: HUMAN'), findsNothing);
      expect(find.text('MODE: FAIL'), findsNothing);

      for (var mode = 0; mode < 3; mode++) {
        session.gameState.autoTapModeIndex = mode;
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        final run = session.engine.runLifecycle.getSnapshot();
        expect(run.state, RunState.running);
        expect(run.pops, 0);
        expect(run.misses, 0);
        expect(run.escapes, 0);
        expect(run.score, 0);
        expect(session.spawner.totalPops, 0);
        expect(session.engine.input.consumeTap(), isFalse);
        expect(tester.widget<GameCanvas>(finder).balloons, isNotEmpty);
        expect(tester.widget<GameCanvas>(finder).balloons.every(
            (balloon) => !balloon.isPopped), isTrue);
        expect(session.clock.completedSteps, 180 + mode * 30);
        expect(session.clock.workloadValid, isTrue);
      }
      expect(session.gameState.framesSinceStart, 240);
      expect(session.engine.difficulty.elapsed, closeTo(4.0, 1e-9));
      expect(session.clock.pendingSteps, 0);
      expect(session.engine.wallet.balance, 0);
      expect(AudioPlayerService.diagnosticSummary, audioBefore);

      await tester.pumpWidget(const SizedBox.shrink());
      expect(session.clock.isStopped, isTrue);
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    for (final playerMuted in [false, true]) {
      testWidgets('mounted benchmark mute control preserves player muted=$playerMuted',
          (tester) async {
        final originalMuted = AudioPlayerService.muted;
        addTearDown(() => AudioPlayerService.setMuted(originalMuted));
        AudioPlayerService.setMuted(playerMuted);
        final audioBefore = AudioPlayerService.diagnosticSummary;
        final session = await fresh();
        expect(session.engine.isMuted, isFalse);

        await tester.pumpWidget(benchmarkGame(session));
        await tester.pump();
        final control = find.byWidgetPredicate((widget) =>
            widget is IconButton &&
            widget.tooltip == 'Benchmark audio disabled');
        expect(control, findsOneWidget);
        final button = tester.widget<IconButton>(control);
        expect(button.onPressed, isNull);
        expect((button.icon as Icon).icon, Icons.volume_off);
        await tester.tap(control);
        await tester.pump();

        expect(session.engine.isMuted, isFalse);
        expect(AudioPlayerService.muted, playerMuted);
        expect(AudioPlayerService.diagnosticSummary, audioBefore);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(session.clock.isStopped, isTrue);
        expect(tester.takeException(), isNull);
        expect(AudioPlayerService.diagnosticSummary, audioBefore);
        await expectStorageUnchanged();
      });
    }

    testWidgets('mounted benchmark shield break preserves global audio',
        (tester) async {
      final originalMuted = AudioPlayerService.muted;
      addTearDown(() => AudioPlayerService.setMuted(originalMuted));
      // Keep the global service unmuted so the benchmark cannot rely on
      // the player's mute preference to suppress shield-break feedback.
      AudioPlayerService.setMuted(false);
      final audioBefore = AudioPlayerService.diagnosticSummary;
      final session = await fresh();
      await session.engine.shield.armForNextRun();

      await tester.pumpWidget(benchmarkGame(session));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expectMountedSteps(session, 3);
      expect(session.engine.shield.isActive, isTrue);
      expect(session.gameState.shieldActivations, 1);

      final flash = find.byWidgetPredicate((widget) =>
          widget is Container && widget.color == Colors.amber.withOpacity(0.25));
      expect(flash, findsNothing);
      // Stage a real escaped balloon; the isolated shield must absorb it.
      final canvas = tester.widget<GameCanvas>(find.byType(GameCanvas));
      canvas.balloons.add(Balloon(id: 'qa-shield-escape', y: -100));
      await tester.pump(const Duration(milliseconds: 50));
      expectMountedSteps(session, 6);
      expect(session.engine.shield.isActive, isFalse);
      expect(session.gameState.shieldAbsorptions, 1);
      expect(session.gameState.shieldEscapesPrevented, 1);
      expect(session.engine.runLifecycle.getSnapshot().escapes, 0);
      expect(session.engine.runLifecycle.state, RunState.running);
      expect(flash, findsOneWidget);
      expect(AudioPlayerService.diagnosticSummary, audioBefore);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expectMountedSteps(session, 24);
      expect(flash, findsNothing);
      expect(AudioPlayerService.diagnosticSummary, audioBefore);
      expect(session.engine.wallet.balance, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(session.clock.isStopped, isTrue);
      expect(tester.takeException(), isNull);
      await expectStorageUnchanged();
    });

    testWidgets('logical surge boundaries and reset use only supplied time',
        (tester) async {
      var now = 1000000;
      var seedCalls = 0;
      final surge = WorldSurgePulse(
        vsync: const TestVSync(),
        audioEnabled: false,
        hapticsAllowed: false,
        logicalNowMicros: () => now,
        nextLightningSeed: () => 45004 + ++seedCalls,
      );
      addTearDown(surge.dispose);
      void trigger() => surge.maybeTrigger(
            totalPops: BalloonSpawner.world2Pops - 3,
            currentWorld: 1,
            world2Pops: BalloonSpawner.world2Pops,
            world3Pops: BalloonSpawner.world3Pops,
            world4Pops: BalloonSpawner.world4Pops,
          );
      expect(surge.isLightningActive, isFalse);
      expect(surge.showNextWorldColor, isFalse);
      surge.setHapticsEnabled(true);
      expect(surge.hapticsEnabled, isFalse);
      trigger();
      expect(surge.lightningSeed, 45005);
      expect(surge.lightningT, 0);
      expect(surge.isLightningActive, isTrue);
      expect(surge.showNextWorldColor, isTrue);
      await tester.pump(const Duration(seconds: 2));
      expect(surge.lightningT, 0);
      expect(surge.showNextWorldColor, isTrue);

      now = 1080000;
      expect(surge.shakeYOffset, closeTo(11.0, 1e-9));
      now = 1159999;
      expect(surge.shakeYOffset, greaterThan(0.00001));
      now = 1160000;
      expect(surge.shakeYOffset, closeTo(0, 1e-9));
      now = 1219999;
      expect(surge.isPulseActive, isTrue);
      expect(surge.pulseOpacity, greaterThan(0));
      now = 1220000;
      expect(surge.isPulseActive, isFalse);
      expect(surge.showNextWorldColor, isFalse);
      expect(surge.pulseOpacity, 0);
      now = 1519999;
      expect(surge.isLightningActive, isTrue);
      expect(surge.lightningT, closeTo(519999 / 520000, 1e-12));
      now = 1520000;
      expect(surge.isLightningActive, isFalse);
      expect(surge.lightningT, 0);
      trigger();
      expect(seedCalls, 1, reason: 'Same world cannot trigger twice');
      surge.reset();
      expect(surge.isLightningActive, isFalse);
      expect(surge.isPulseActive, isFalse);
      expect(surge.lightningSeed, 1);
      trigger();
      expect(seedCalls, 2);
      expect(surge.lightningSeed, 45006);
      expect(surge.lightningT, 0);
      expect(surge.isLightningActive, isTrue);
    });

    testWidgets('mounted surge matches frame schedules at all world thresholds',
        (tester) async {
      final originalMuted = AudioPlayerService.muted;
      addTearDown(() => AudioPlayerService.setMuted(originalMuted));
      AudioPlayerService.setMuted(false);
      final audioBefore = AudioPlayerService.diagnosticSummary;
      final finder = find.byType(GameCanvas);
      final painterFinder = find.byWidgetPredicate((widget) =>
          widget is CustomPaint && widget.painter is LightningPainter);

      Future<List<List<Object>>> replaySurges(List<int> partition,
          {bool interrupt = false}) async {
        expect(partition.fold<int>(0, (a, b) => a + b), 50000);
        final session = await fresh();
        await tester.pumpWidget(benchmarkGame(session));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expectMountedSteps(session, 3);
        final surge = tester.widget<GameCanvas>(finder).surge;
        final evidence = <List<Object>>[];
        final seeds = <int>[];
        surge.setHapticsEnabled(true);
        expect(surge.hapticsEnabled, isFalse);
        expect(surge.isLightningActive, isFalse);
        expect(painterFinder, findsNothing);

        List<Object> snapshot() => [
              session.clock.completedSteps,
              surge.lightningSeed,
              surge.showNextWorldColor,
              surge.isPulseActive,
              surge.pulseOpacity,
              surge.shakeYOffset,
              surge.isLightningActive,
              surge.lightningT,
              surge.lightningDarkenOpacity,
              surge.lightningFlashOpacity,
              surge.lightningShakeAmp,
            ];

        for (final threshold in [
          BalloonSpawner.world2Pops - 3,
          BalloonSpawner.world3Pops - 4,
          BalloonSpawner.world4Pops - 5,
        ]) {
          // Stage the existing spawner threshold; let the mounted game
          // tick trigger its own surge, not a direct call to the effect.
          session.spawner.totalPops = threshold;
          final start = session.clock.completedSteps + 1;
          await tester.pump(const Duration(microseconds: 16667));
          expectMountedSteps(session, start);
          expect(surge.isLightningActive, isTrue);
          expect(surge.isPulseActive, isTrue);
          expect(surge.lightningT, 0);
          expect(surge.pulseOpacity, 0.34);
          seeds.add(surge.lightningSeed);
          evidence.add(snapshot());
          expect(painterFinder, findsNothing);

          for (var block = 1; block <= 12; block++) {
            for (final us in partition) {
              await tester.pump(Duration(microseconds: us));
            }
            final ageMs = block * 50;
            expectMountedSteps(session, start + block * 3);
            expect(surge.lightningSeed, seeds.last);
            expect(surge.showNextWorldColor, ageMs < 220);
            expect(surge.isPulseActive, ageMs < 220);
            expect(surge.isLightningActive, ageMs < 520);
            expect(surge.lightningT,
                closeTo(ageMs < 520 ? ageMs / 520 : 0.0, 1e-9));
            if (ageMs >= 160) {
              expect(surge.shakeYOffset, closeTo(0, 1e-9));
            }
            if (ageMs >= 220) expect(surge.pulseOpacity, 0);
            if (ageMs < 520) {
              expect(painterFinder, findsOneWidget);
              final painter =
                  tester.widget<CustomPaint>(painterFinder).painter!
                      as LightningPainter;
              expect(painter.t, surge.lightningT);
              expect(painter.seed, seeds.last);
              expect(painter.currentWorld, session.spawner.currentWorld);
            } else {
              expect(painterFinder, findsNothing);
            }
            final before = snapshot();
            evidence.add(before);
            if (interrupt && block == 2) {
              await tester.pumpWidget(benchmarkGame(session, enabled: false));
              await tester.pump(const Duration(seconds: 3));
              expectMountedSteps(session, start + block * 3);
              expect(snapshot(), equals(before));
              await tester.pumpWidget(benchmarkGame(session));
              await tester.pump();
              expectMountedSteps(session, start + block * 3);
              expect(snapshot(), equals(before));
            }
          }
        }
        expect(seeds.toSet().length, 3);
        expect(session.engine.runLifecycle.state, RunState.running);
        expect(session.engine.wallet.balance, 0);
        expect(AudioPlayerService.diagnosticSummary, audioBefore);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(session.clock.isStopped, isTrue);
        expect(tester.takeException(), isNull);
        await expectStorageUnchanged();
        return evidence;
      }

      final fast = await replaySurges(List<int>.filled(5, 10000));
      final slow = await replaySurges([50000], interrupt: true);
      final irregular = await replaySurges([1000, 17000, 32000],
          interrupt: true);
      expect(slow, equals(fast));
      expect(irregular, equals(fast));
    });

    for (final mode in AutoTapMode.values) {
      testWidgets('mounted active ${mode.name} workload matches frame schedules',
          (tester) async {
        Future<List<Map<String, Object?>>> replayActive(
          List<int> partition, {
          bool injectLegacyInput = false,
        }) async {
          expect(partition.fold<int>(0, (a, b) => a + b), 100000);
          final session = await QaBenchmarkSession.create(autoTapMode: mode);
          sessions.add(session);
          final audioBefore = AudioPlayerService.diagnosticSummary;
          final checkpoints = <Map<String, Object?>>[];
          final finder = find.byType(GameCanvas);
          var sawParticles = false;
          var sawParticleCheckpoint = false;
          var sawShockwaves = false;
          var sawScoreBursts = false;
          await tester.pumpWidget(benchmarkGame(session));
          await tester.pump();
          expectMountedSteps(session, 0);
          expect(find.byType(CarnivalIntroOverlay), findsNothing);

          for (var block = 1; block <= 60; block++) {
            for (final us in partition) {
              await tester.pump(Duration(microseconds: us));
              final canvas = tester.widget<GameCanvas>(finder);
              sawParticles = sawParticles || canvas.particles.isNotEmpty;
              sawShockwaves = sawShockwaves || canvas.shockwaves.isNotEmpty;
              sawScoreBursts = sawScoreBursts || canvas.scoreBursts.isNotEmpty;
            }
            final run = session.engine.runLifecycle.getSnapshot();
            final canvas = tester.widget<GameCanvas>(finder);
            final spawner = session.spawner;
            final steps = block * 6;
            expect(session.clock.completedSteps, steps);
            expect(session.clock.pendingSteps, 0);
            expect(session.clock.catchUpLimitHits, 0);
            expect(session.clock.workloadValid, isTrue);
            expect(session.clock.isStopped, isFalse);
            expect(session.gameState.framesSinceStart, steps);
            expect(session.engine.difficulty.elapsed, closeTo(steps / 60, 1e-9));
            expect(run.state, RunState.running);
            expect(session.autoTapMode, mode);
            if (steps < 120) {
              expect(run.pops, 0, reason: 'Input must wait for logical warm-up');
              expect(run.misses, 0);
            }

            if (injectLegacyInput && block == 30) {
              // Attempts to alter the active workload must be ignored,
              // even after warm-up and during a configured active session.
              session.gameState.autoTapEnabled = true;
              session.gameState.autoTapModeIndex = (mode.index + 1) % 3;
              final beforePops = run.pops;
              final beforeMisses = run.misses;
              final beforeScore = run.score;
              canvas.onTapDown(TapDownDetails(
                localPosition: const Offset(25, 250),
                globalPosition: const Offset(25, 250),
              ));
              final after = session.engine.runLifecycle.getSnapshot();
              expect(after.pops, beforePops);
              expect(after.misses, beforeMisses);
              expect(after.score, beforeScore);
            }

            // Capture complete particle state at common logical checkpoints,
            // not at unequal physical frame boundaries. Copy values so later
            // updates cannot mutate earlier evidence.
            sawParticleCheckpoint =
                sawParticleCheckpoint || canvas.particles.isNotEmpty;
            checkpoints.add({
              'steps': steps,
              'pops': run.pops,
              'misses': run.misses,
              'escapes': run.escapes,
              'score': run.score,
              'streak': run.streak,
              'bestStreak': run.bestStreak,
              'accuracy': run.accuracy01,
              'mercy': session.gameState.mercyEscapesPrevented,
              'controllerAccuracy': canvas.recentAccuracy,
              'totalPops': spawner.totalPops,
              'recentHits': spawner.recentHits,
              'recentMisses': spawner.recentMisses,
              'world': spawner.currentWorld,
              'spawnInterval': spawner.spawnInterval,
              'lastSpawnBatch': spawner.lastSpawnBatch,
              'speed': spawner.combinedSpeedMultiplier,
              'popShake': canvas.popShake,
              'balloons': [
                for (final b in canvas.balloons)
                  [b.id, b.type.name, b.y, b.xOffset, b.baseXOffset,
                    b.phase, b.age, b.isPopped, b.ribbonGroupId],
              ],
              'particles': [
                for (final p in canvas.particles)
                  [p.x, p.y, p.vx, p.vy, p.age, p.life, p.color,
                    p.opacity, p.alive],
              ],
              'missPopups': [
                for (final p in canvas.missPopups)
                  [p.x, p.y, p.age, p.life, p.label, p.color,
                    p.opacity, p.alive],
              ],
              'shockwaves': [
                for (final w in canvas.shockwaves)
                  [w.x, w.y, w.age, w.life],
              ],
              'scoreBursts': [
                for (final b in canvas.scoreBursts)
                  [b.id, b.x, b.y, b.value, b.ageS, b.lifetimeS, b.isPerfect],
              ],
            });
          }
          final run = session.engine.runLifecycle.getSnapshot();
          expect(run.pops, greaterThan(0),
              reason: 'Equivalence must exercise real seeded balloon pops');
          expect(run.score, greaterThan(0));
          expect(run.pops, session.spawner.totalPops);
          expect(sawParticles, isTrue);
          expect(sawParticleCheckpoint, isTrue,
              reason: 'Exact comparisons must include live particle state');
          expect(sawShockwaves, isTrue);
          expect(sawScoreBursts, isTrue);
          expect(session.gameState.autoTapEnabled, injectLegacyInput);
          expect(session.engine.wallet.balance, 0);
          expect(session.engine.lastRunReward, isNull);
          expect(session.engine.leaderboard.entries, isEmpty);
          expect(AudioPlayerService.diagnosticSummary, audioBefore);

          await tester.pumpWidget(const SizedBox.shrink());
          expect(session.clock.isStopped, isTrue);
          expect(tester.takeException(), isNull);
          await expectStorageUnchanged();
          return checkpoints;
        }

        final fast = await replayActive(List<int>.filled(10, 10000));
        final slow = await replayActive([50000, 50000],
            injectLegacyInput: true);
        final irregular = await replayActive([1000, 49000, 17000, 33000],
            injectLegacyInput: true);
        expect(slow, equals(fast),
            reason: '20 FPS grouping and legacy input must not change workload');
        expect(irregular, equals(fast),
            reason: 'Irregular grouping and legacy input must not change workload');
      });
    }
  }
}
