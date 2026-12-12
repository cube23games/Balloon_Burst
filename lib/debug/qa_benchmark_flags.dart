/// Explicit build-time opt-in for controlled Endless Arcade benchmarks.
///
/// Debug builds and existing QA builds do not implicitly enable this flag.
/// Future benchmark entry points must check it before creating a session.
class QaBenchmarkFlags {
  QaBenchmarkFlags._();

  static const bool enabled =
      bool.fromEnvironment('TJ45O_BENCHMARK', defaultValue: false);

  // Build request, not a runtime backend observation. The signed APK
  // manifest is checked separately in CI.
  static const String requestedRenderBackend = String.fromEnvironment(
      'TJ45O_REQUESTED_RENDER_BACKEND', defaultValue: 'unspecified');
  static const String requestedRenderSurface = String.fromEnvironment(
      'TJ45O_REQUESTED_RENDER_SURFACE', defaultValue: 'unspecified');
}


/// Immutable QA-only balloon artwork selection. Scene timing and input
/// are unchanged; non-control modes are diagnostic, never release art.
enum QaBenchmarkBalloonArtwork {
  control('A — Full artwork (control)'),
  suppressed('B — No balloon artwork'),
  simplified('C — Basic balloon bodies');

  const QaBenchmarkBalloonArtwork(this.label);
  final String label;
}


/// QA-only visual interventions. Whole-scene suppression leaves the
/// GameScreen mounted and laid out, but suppresses its paint at the route.
enum QaBenchmarkSceneIsolation {
  control('Full scene (control)'),
  sceneSuppressed('No game scene paint'),
  popOverlaysSuppressed('No pop overlays'),
  scoreBurstsSuppressed('No score bursts'),
  comboGlowSuppressed('No combo glow');

  const QaBenchmarkSceneIsolation(this.label);
  final String label;

  bool get suppressPopOverlays => this == popOverlaysSuppressed;
  bool get suppressScoreBursts =>
      suppressPopOverlays || this == scoreBurstsSuppressed;
  bool get suppressComboGlow =>
      suppressPopOverlays || this == comboGlowSuppressed;
}

enum QaBenchmarkScoreRenderer {
  original('Original score bursts'),
  cached('Cached score bursts');

  const QaBenchmarkScoreRenderer(this.label);
  final String label;
}
