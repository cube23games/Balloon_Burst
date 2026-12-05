import '../game/balloon_spawner.dart';
import '../game/game_state.dart';
import '../tj_engine/engine/tj_engine.dart';
import 'auto_tap/auto_tap_controller.dart';
import 'debug_controller.dart';
import 'debug_log.dart';
import 'qa_benchmark_clock.dart';
import 'qa_benchmark_engine_factory.dart';
import 'qa_benchmark_flags.dart';

/// Owns fresh benchmark objects, never borrowed from the player session.
///
/// GameScreen accepts an explicit session binding, but benchmark navigation
/// remains disabled pending mounted isolation and global service verification.
class QaBenchmarkSession {
  /// Fixed workload seed for comparable benchmark runs on the same SDK.
  static const int spawnSeed = 45001;

  /// Separate random stream for controlled input, never the spawn stream.
  static const int autoTapSeed = 45002;

  /// Null preserves the existing no-input benchmark. A mode is selected
  /// explicitly at creation and cannot be changed by legacy QA controls.
  final AutoTapMode? autoTapMode;

  final TJEngine engine;
  final GameState gameState;
  final BalloonSpawner spawner;
  final DebugController debug;

  /// Logical simulation time belongs exclusively to this benchmark session.
  final QaBenchmarkClock clock;

  bool _disposed = false;
  bool get isDisposed => _disposed;

  QaBenchmarkSession._({required this.autoTapMode})
      : engine = QaBenchmarkEngineFactory.create(),
        gameState = GameState(debugLog: DebugLog.isolated()),
        spawner = BalloonSpawner(benchmarkSeed: spawnSeed),
        debug = DebugController(),
        clock = QaBenchmarkClock();

  /// Rejects creation unless the dedicated build flag is enabled.
  /// The factory has no player-state or Skyward progression inputs.
  static Future<QaBenchmarkSession> create({
    AutoTapMode? autoTapMode,
  }) async {
    if (!QaBenchmarkFlags.enabled) {
      throw StateError('QA benchmark is disabled in this build');
    }
    final session = QaBenchmarkSession._(autoTapMode: autoTapMode);
    try {
      await session.engine.loadAll();
      return session;
    } catch (_) {
      session.dispose();
      rethrow;
    }
  }

  /// Stop the owned clock and release the notifier after gameplay unmounts.
  /// Preserve timing evidence; do not reset or reuse a disposed session.
  /// Widget-owned tickers and global services are not managed here.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    clock.stop();
    debug.dispose();
  }
}
