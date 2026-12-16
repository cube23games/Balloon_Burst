import 'dart:math';

import 'package:flutter/animation.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:balloon_burst/audio/audio_player.dart';

/// World Surge Pulse v1.3
/// - Fires shortly before world transition
/// - Fake-out flash: current → next → current
/// - Vertical micro-shake
/// - Lightning strike (visual-only, transition-only)
/// - Haptics: toggle-ready, default ON
class WorldSurgePulse {
  final AnimationController _pulseCtrl;
  final AnimationController _shakeCtrl;
  final AnimationController _lightningCtrl;
  final bool _audioEnabled;
  final bool _hapticsAllowed;
  final int Function() _nextLightningSeed;
  final int Function()? _logicalNowMicros;
  int? _logicalSurgeStartMicros;

  int _lastSurgeWorld = 0;
  bool _invertColors = false;

  // Lightning state
  int _lightningSeed = 1;

  // Haptics (toggle-ready)
  bool _hapticsEnabled = true;

  static const double pulseMaxOpacity = 0.34;
  static const double shakeAmpPx = 11.0;

  WorldSurgePulse({
    required TickerProvider vsync,
    bool hapticsEnabled = true,
    bool audioEnabled = true,
    bool hapticsAllowed = true,
    int Function()? nextLightningSeed,
    int Function()? logicalNowMicros,
  })  : _audioEnabled = audioEnabled,
        _hapticsAllowed = hapticsAllowed,
        _nextLightningSeed = nextLightningSeed ?? _wallClockLightningSeed,
        _logicalNowMicros = logicalNowMicros,
        _pulseCtrl = AnimationController(
          vsync: vsync,
          duration: const Duration(milliseconds: 220),
        ),
        _shakeCtrl = AnimationController(
          vsync: vsync,
          duration: const Duration(milliseconds: 160),
        ),
        _lightningCtrl = AnimationController(
          vsync: vsync,
          duration: const Duration(milliseconds: 520),
        ) {
    _hapticsEnabled = hapticsEnabled && _hapticsAllowed;

    // ✅ Listener added ONCE (fixes stacking)
    _pulseCtrl.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        _invertColors = false;
      }
    });

    // Keep lightning controller clean between triggers.
    // Important: leaving it at 1.0 can leave a faint afterimage in later worlds.
    _lightningCtrl.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        _lightningCtrl.reset();
      }
    });
  }

  static int _wallClockLightningSeed() => DateTime.now().microsecondsSinceEpoch;

  void dispose() {
    _pulseCtrl.dispose();
    _shakeCtrl.dispose();
    _lightningCtrl.dispose();
  }

  /// 🔑 Toggle-ready haptics (UI can call this later)
  void setHapticsEnabled(bool enabled) {
    _hapticsEnabled = enabled && _hapticsAllowed;
  }

  bool get hapticsEnabled => _hapticsEnabled;

  /// 🔑 Reset surge state for a brand-new run (Retry)
  void reset() {
    _lastSurgeWorld = 0;
    _invertColors = false;
    _lightningSeed = 1;
    _logicalSurgeStartMicros = null;

    _pulseCtrl.reset();
    _shakeCtrl.reset();
    _lightningCtrl.reset();
  }

  void maybeTrigger({
    required int totalPops,
    required int currentWorld,
    required int world2Pops,
    required int world3Pops,
    required int world4Pops,
  }) {
    // Only fire once per world per run
    if (_lastSurgeWorld == currentWorld) return;

    final int? triggerAt = switch (currentWorld) {
      1 => world2Pops - 3,
      2 => world3Pops - 4,
      3 => world4Pops - 5,
      _ => null,
    };

    if (triggerAt != null && totalPops == triggerAt) {
      _lastSurgeWorld = currentWorld;

      if (_audioEnabled) {
        AudioPlayerService.playSurge(); // 🔊 anticipation cue
      }

      // Haptic bump (toggle-ready, default ON)
      if (_hapticsEnabled) {
        // Medium impact is a nice "thunder rumble" without being too aggressive.
        HapticFeedback.mediumImpact();
      }

      // Logical mode derives visual progress from the caller's simulation
      // time. It never starts the independent animation tickers. The caller
      // must rebuild the view after advancing that clock.
      if (_logicalNowMicros != null) {
        _logicalSurgeStartMicros = _logicalNowMicros!();
        _lightningSeed = _nextLightningSeed();
        return;
      }

      // Color fake-out pulse
      _invertColors = true;
      _pulseCtrl
        ..reset()
        ..forward();

      // Micro shake
      _shakeCtrl
        ..reset()
        ..forward();

      // Lightning (visual-only, transition-only)
      _lightningSeed = _nextLightningSeed();
      _lightningCtrl
        ..reset()
        ..forward();
    }
  }

  int? get _logicalElapsedMicros {
    final start = _logicalSurgeStartMicros;
    if (start == null) return null;
    return max(0, _logicalNowMicros!() - start);
  }

  double _logicalProgress(Duration duration) {
    final elapsed = _logicalElapsedMicros;
    if (elapsed == null) return 0.0;
    return (elapsed / duration.inMicroseconds).clamp(0.0, 1.0);
  }

  bool _logicalActive(Duration duration) {
    final elapsed = _logicalElapsedMicros;
    return elapsed != null && elapsed < duration.inMicroseconds;
  }

  // True only while a native animation controller is actively ticking.
  // isPulseActive also includes a completed controller's nonzero value.
  bool get hasRunningVisualAnimation => _pulseCtrl.isAnimating ||
      _shakeCtrl.isAnimating || _lightningCtrl.isAnimating;

  // --- Pulse ---
  bool get showNextWorldColor => _logicalNowMicros == null
      ? _invertColors
      : _logicalActive(_pulseCtrl.duration!);

  bool get isPulseActive => _logicalNowMicros == null
      ? _pulseCtrl.isAnimating || _pulseCtrl.value > 0.0
      : _logicalActive(_pulseCtrl.duration!);

  double get pulseOpacity {
    final t = _logicalNowMicros == null
        ? _pulseCtrl.value.clamp(0.0, 1.0)
        : _logicalProgress(_pulseCtrl.duration!);
    final eased = 1.0 - t;
    return pulseMaxOpacity * eased * eased;
  }

  // --- Shake ---
  double get shakeYOffset {
    final t = _logicalNowMicros == null
        ? _shakeCtrl.value.clamp(0.0, 1.0)
        : _logicalProgress(_shakeCtrl.duration!);
    return sin(pi * t) * shakeAmpPx;
  }

  // --- Lightning ---
  bool get isLightningActive => _logicalNowMicros == null
      ? _lightningCtrl.isAnimating || _lightningCtrl.value > 0.0
      : _logicalActive(_lightningCtrl.duration!);

  double get lightningT => _logicalNowMicros == null
      ? _lightningCtrl.value.clamp(0.0, 1.0)
      : isLightningActive
          ? _logicalProgress(_lightningCtrl.duration!)
          : 0.0;

  int get lightningSeed => _lightningSeed;

  /// Darken before strike (psych bump). Peaks early, fades quickly.
  double get lightningDarkenOpacity {
    final t = lightningT;
    final peak = (1.0 - (t / 0.35)).clamp(0.0, 1.0);
    return 0.40 * peak * peak;
  }

  /// Flash bloom during strike (no strobe). Short and controlled.
  double get lightningFlashOpacity {
    final t = lightningT;
    // Bell curve around ~0.35
    final x = (t - 0.35) / 0.18;
    final bell = exp(-x * x);
    return (0.34 * bell).clamp(0.0, 0.34);
  }

  /// Lightning shake amplifier (adds to existing surge shake, very slight)
  double get lightningShakeAmp {
    final t = lightningT;
    final x = (t - 0.35) / 0.22;
    final bell = exp(-x * x);
    return 4.5 * bell; // px
  }

  // Single listenable for AnimatedBuilder
  Listenable get listenable => Listenable.merge([
        _pulseCtrl,
        _shakeCtrl,
        _lightningCtrl,
      ]);
}
