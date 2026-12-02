import 'package:balloon_burst/debug/qa_benchmark_flags.dart';
import 'package:balloon_burst/debug/qa_benchmark_session.dart';
import 'package:balloon_burst/game/game_state.dart';
import 'package:balloon_burst/game/balloon_spawner.dart';
import 'package:balloon_burst/debug/debug_controller.dart';
import 'package:balloon_burst/tj_engine/engine/tj_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  if (!QaBenchmarkFlags.enabled) {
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
  }
}
