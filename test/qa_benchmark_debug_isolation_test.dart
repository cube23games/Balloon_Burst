import 'package:balloon_burst/debug/debug_log.dart';
import 'package:balloon_burst/game/game_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late GameState normal;
  late GameState benchmark;
  late DebugLog singleton;
  late List<String> savedLogs;
  late Set<DebugEventType> savedFilters;
  late bool savedFrozen;

  setUp(() {
    singleton = DebugLog.instance;
    savedLogs = singleton.logs.toList();
    savedFilters = singleton.enabledFilters.toSet();
    savedFrozen = singleton.debugFrozen;
    if (savedFrozen) singleton.toggleFreeze();
    singleton.clear();
    singleton.enabledFilters
      ..clear()
      ..addAll(DebugEventType.values);
    normal = GameState();
    benchmark = GameState(debugLog: DebugLog.isolated());
    normal.log('player evidence');
  });

  tearDown(() {
    if (singleton.debugFrozen != savedFrozen) singleton.toggleFreeze();
    singleton.enabledFilters
      ..clear()
      ..addAll(savedFilters);
    singleton.logs
      ..clear()
      ..addAll(savedLogs);
  });

  test('recording and retrieval remain local in both directions', () {
    expect(benchmark.debugLogs, isEmpty);
    benchmark.log('benchmark evidence');
    normal.log('player second');
    expect(normal.debugLogs, ['player evidence', 'player second']);
    expect(benchmark.debugLogs, ['benchmark evidence']);
  });

  test('clearing either buffer preserves the other', () {
    benchmark.log('benchmark evidence');
    benchmark.clearLogs();
    expect(benchmark.debugLogs, isEmpty);
    expect(normal.debugLogs, ['player evidence']);
    benchmark.log('new benchmark evidence');
    normal.clearLogs();
    expect(normal.debugLogs, isEmpty);
    expect(benchmark.debugLogs, ['new benchmark evidence']);
  });

  test('freeze and resume remain independent in both directions', () {
    benchmark.toggleFreeze();
    expect(benchmark.debugFrozen, isTrue);
    expect(normal.debugFrozen, isFalse);
    benchmark.log('blocked benchmark');
    normal.log('allowed player');
    expect(benchmark.debugLogs, isEmpty);
    benchmark.toggleFreeze();
    expect(benchmark.debugFrozen, isFalse);
    expect(benchmark.debugLogs, ['SYSTEM: logging resumed']);
    normal.toggleFreeze();
    normal.log('blocked player');
    benchmark.log('allowed benchmark');
    expect(normal.debugFrozen, isTrue);
    expect(benchmark.debugFrozen, isFalse);
    expect(normal.debugLogs, ['player evidence', 'allowed player']);
    expect(benchmark.debugLogs,
        ['SYSTEM: logging resumed', 'allowed benchmark']);
  });

  test('event filters remain independent in both directions', () {
    expect(benchmark.enabledFilters, DebugEventType.values.toSet());
    benchmark.enabledFilters.remove(DebugEventType.tap);
    normal.enabledFilters.remove(DebugEventType.miss);
    benchmark.log('blocked tap', type: DebugEventType.tap);
    benchmark.log('allowed miss', type: DebugEventType.miss);
    normal.log('allowed tap', type: DebugEventType.tap);
    normal.log('blocked miss', type: DebugEventType.miss);
    expect(normal.debugLogs, ['player evidence', 'allowed tap']);
    expect(benchmark.debugLogs, ['allowed miss']);
    expect(normal.enabledFilters, contains(DebugEventType.tap));
    expect(benchmark.enabledFilters, contains(DebugEventType.miss));
  });

  test('capacity and FIFO overflow are local to each buffer', () {
    expect(normal.debugLogCapacity, 2500);
    expect(benchmark.debugLogCapacity, 2500);
    for (var i = 0; i < 2500; i++) {
      benchmark.log('benchmark $i');
    }
    expect(benchmark.debugLogs.length, 2500);
    expect(benchmark.debugLogs.first, 'benchmark 0');
    benchmark.log('benchmark 2500');
    expect(benchmark.debugLogs.length, 2500);
    expect(benchmark.debugLogs.first, 'benchmark 1');
    expect(benchmark.debugLogs.last, 'benchmark 2500');
    expect(normal.debugLogs, ['player evidence']);
    final benchmarkSnapshot = benchmark.debugLogs;
    for (var i = 0; i < 2500; i++) {
      normal.log('player $i');
    }
    expect(normal.debugLogs.length, 2500);
    expect(normal.debugLogs.first, 'player 0');
    expect(normal.debugLogs.last, 'player 2499');
    expect(benchmark.debugLogs, benchmarkSnapshot);
  });

  test('multiple isolated instances start fresh and stay independent', () {
    benchmark.log('first');
    benchmark.enabledFilters.clear();
    benchmark.toggleFreeze();
    final second = GameState(debugLog: DebugLog.isolated());
    expect(second.debugLogs, isEmpty);
    expect(second.debugFrozen, isFalse);
    expect(second.enabledFilters, DebugEventType.values.toSet());
    second.log('second');
    second.clearLogs();
    expect(benchmark.debugLogs, ['first']);
    expect(benchmark.debugFrozen, isTrue);
    expect(benchmark.enabledFilters, isEmpty);
    expect(normal.debugLogs, ['player evidence']);
  });

  test('default GameState continues sharing the existing singleton', () {
    final otherNormal = GameState();
    singleton.log('direct singleton');
    expect(otherNormal.debugLogs, ['player evidence', 'direct singleton']);
    otherNormal.log('second normal state');
    expect(singleton.logs.last, 'second normal state');
    expect(normal.debugLogs, otherNormal.debugLogs);
    expect(benchmark.debugLogs, isEmpty);
  });

  test('retrieved log snapshots cannot mutate the underlying buffer', () {
    benchmark.log('benchmark evidence');
    final snapshot = benchmark.debugLogs;
    snapshot.clear();
    snapshot.add('injected');
    expect(benchmark.debugLogs, ['benchmark evidence']);
    final playerSnapshot = normal.debugLogs;
    playerSnapshot.clear();
    expect(normal.debugLogs, ['player evidence']);
  });

  test('gameplay-generated assist evidence follows the injected log', () {
    benchmark.toggleAutoTap();
    benchmark.recordShieldActivation(world: 1, pops: 2, runSeconds: 3);
    expect(benchmark.debugLogs, hasLength(2));
    expect(benchmark.debugLogs.first, contains('ASSIST: AUTO TAP ENABLED'));
    expect(benchmark.debugLogs.last, contains('ASSIST: SHIELD ACTIVE'));
    expect(normal.debugLogs, ['player evidence']);
    expect(normal.autoTapEnabled, isFalse);
    expect(normal.shieldActivations, 0);
  });
}
