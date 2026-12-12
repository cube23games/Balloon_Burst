import 'package:balloon_burst/debug/qa_benchmark_session.dart';
import 'package:balloon_burst/game/balloon_spawner.dart';
import 'package:balloon_burst/gameplay/balloon.dart';
import 'package:flutter_test/flutter_test.dart';

const seed = QaBenchmarkSession.spawnSeed;

class SpawnTrace {
  final events = <List<Object>>[];
  final thresholds = <double>[];
  final worlds = <int>{};
}

SpawnTrace replay(BalloonSpawner spawner, {bool progress = false}) {
  final trace = SpawnTrace();
  final active = <Balloon>[];
  for (var tick = 0; tick < 2400; tick++) {
    if (progress) {
      spawner.totalPops = tick < 600
          ? 0
          : tick < 1200
              ? BalloonSpawner.world2Pops
              : tick < 1800
                  ? BalloonSpawner.world3Pops
                  : BalloonSpawner.world4Pops;
    }
    trace.worlds.add(spawner.currentWorld);
    spawner.update(
      dt: 1 / 60,
      tier: spawner.currentWorld,
      balloons: active,
      viewportHeight: 800,
      engineSpawnInterval: 1.2,
      engineSpeedMultiplier: 1.0,
      adaptiveSpawnFactor: 1.0,
      engineElapsedSeconds: tick / 60,
      baseRiseSpeed: 100,
      engineMaxSimultaneousSpawns: 4,
    );
    trace.thresholds.add(spawner.effectiveSpawnInterval);
    for (final balloon in active) {
      trace.events.add(<Object>[
        tick, spawner.currentWorld, balloon.id, balloon.type,
        balloon.y, balloon.xOffset, balloon.baseXOffset, balloon.phase,
      ]);
    }
    // Synthetic immediate removal keeps capacity inputs identical.
    // This is a spawner fixture, not a full gameplay simulation.
    active.clear();
  }
  expect(trace.events.length, greaterThan(20));
  return trace;
}

void main() {
  test('equal seeds reproduce complete spawn event sequences', () {
    final a = replay(BalloonSpawner(benchmarkSeed: seed));
    final b = replay(BalloonSpawner(benchmarkSeed: seed));
    expect(a.events, equals(b.events));
  });

  test('different fixed seeds change the generated balloon properties', () {
    final a = replay(BalloonSpawner(benchmarkSeed: seed));
    final b = replay(BalloonSpawner(benchmarkSeed: seed + 1));
    expect(a.events.map((e) => e[7]).toList(),
        isNot(equals(b.events.map((e) => e[7]).toList())));
  });

  test('reset reproduces initial sequence after multi-world workload', () {
    final spawner = BalloonSpawner(benchmarkSeed: seed);
    final first = replay(spawner, progress: true);
    spawner.recentHits = 19;
    spawner.recentMisses = 7;
    spawner.resetForNewRun();
    expect(spawner.currentWorld, 1);
    expect(spawner.recentHits, 0);
    expect(spawner.recentMisses, 0);
    final second = replay(spawner, progress: true);
    expect(second.events, equals(first.events));
    expect(second.thresholds, equals(first.thresholds));
  });

  test('spawned properties and sequential identifiers match across replays', () {
    final a = replay(BalloonSpawner(benchmarkSeed: seed));
    final b = replay(BalloonSpawner(benchmarkSeed: seed));
    for (var i = 0; i < a.events.length; i++) {
      final event = a.events[i];
      expect(event[2], 'balloon_$i');
      expect(event[4] as double, greaterThanOrEqualTo(864));
      expect((event[5] as double).abs(),
          lessThanOrEqualTo(BalloonSpawner.xClamp));
      expect(event[5], event[6]);
      expect(event[7] as double, inInclusiveRange(0, 6.283185307179586));
    }
    expect(a.events.map((e) => e.sublist(2)).toList(),
        equals(b.events.map((e) => e.sublist(2)).toList()));
  });

  test('sampled thresholds and spawn ticks replay with fixed update timing', () {
    final a = replay(BalloonSpawner(benchmarkSeed: seed));
    final b = replay(BalloonSpawner(benchmarkSeed: seed));
    expect(a.thresholds.toSet().length, greaterThan(1));
    expect(a.thresholds, equals(b.thresholds));
    expect(a.events.map((e) => e.first).toList(),
        equals(b.events.map((e) => e.first).toList()));
  });

  test('scripted world transitions reproduce all four world spawn sequences', () {
    final a = replay(BalloonSpawner(benchmarkSeed: seed), progress: true);
    final b = replay(BalloonSpawner(benchmarkSeed: seed), progress: true);
    expect(a.worlds, equals({1, 2, 3, 4}));
    expect(a.events.map((e) => e[1]).toSet(), equals({1, 2, 3, 4}));
    expect(a.events, equals(b.events));
    expect(a.thresholds, equals(b.thresholds));
  });

  test('ordinary spawner defaults to no benchmark seed', () {
    final spawner = BalloonSpawner();
    expect(spawner.benchmarkSeed, isNull);
    replay(spawner);
    spawner.resetForNewRun();
    expect(spawner.benchmarkSeed, isNull);
    replay(spawner);
  });
}
