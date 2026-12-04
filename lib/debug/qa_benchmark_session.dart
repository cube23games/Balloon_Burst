import '../game/balloon_spawner.dart';
import '../game/game_state.dart';
import '../tj_engine/engine/tj_engine.dart';
import 'debug_controller.dart';
import 'debug_log.dart';
import 'qa_benchmark_clock.dart';
import 'qa_benchmark_engine_factory.dart';
import 'qa_benchmark_flags.dart';

/// Owns fresh benchmark objects, never borrowed from the player session.
///
/// Not yet connected to gameplay. Direct global log consumers and audio
/// services require verification before this session can be mounted.
class QaBenchmarkSession {
  /// Fixed workload seed for comparable benchmark runs on the same SDK.
  static const int spawnSeed = 45001;

  final TJEngine engine;
  final GameState gameState;
  final BalloonSpawner spawner;
  final DebugController debug;

  /// Logical simulation time belongs exclusively to this benchmark session.
  final QaBenchmarkClock clock;

  bool _disposed = false;
  bool get isDisposed => _disposed;

  QaBenchmarkSession._()
      : engine = QaBenchmarkEngineFactory.create(),
        gameState = GameState(debugLog: DebugLog.isolated()),
        spawner = BalloonSpawner(benchmarkSeed: spawnSeed),
        debug = DebugController(),
        clock = QaBenchmarkClock();

  /// Rejects creation unless the dedicated build flag is enabled.
  /// The factory has no player-state or Skyward progression inputs.
  static Future<QaBenchmarkSession> create() async {
    if (!QaBenchmarkFlags.enabled) {
      throw StateError('QA benchmark is disabled in this build');
    }
    final session = QaBenchmarkSession._();
    try {
      await session.engine.loadAll();
      return session;
    } catch (_) {
      session.dispose();
      rethrow;
    }
  }

  /// Release the owned notifier after the gameplay widgets are unmounted.
  /// Widget-owned tickers and global services are not managed here.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    debug.dispose();
  }
}
