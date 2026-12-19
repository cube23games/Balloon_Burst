import 'package:flutter/foundation.dart';

/// A route-owned paint signal. It can bypass widget rebuild only when
/// the last actual layout build and the current tick agree on UI state.
/// Invalidating the gate forces the next tick through the normal build.
class SceneRepaintGate extends ChangeNotifier {
  bool _ready = false;
  int _world = 0;
  int _streak = 0;
  int _wallet = 0;
  bool _muted = false;

  void recordBuild({required bool eligible, required int world,
      required int streak, required int wallet, required bool muted}) {
    _ready = eligible;
    _world = world;
    _streak = streak;
    _wallet = wallet;
    _muted = muted;
  }

  void invalidate() => _ready = false;

  bool tryPaintOnly({required bool eligible, required int world,
      required int streak, required int wallet, required bool muted}) {
    if (!_ready || !eligible || world != _world || streak != _streak ||
        wallet != _wallet || muted != _muted || !hasListeners) {
      invalidate();
      return false;
    }
    notifyListeners();
    return true;
  }
}
