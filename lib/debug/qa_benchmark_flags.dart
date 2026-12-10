/// Explicit build-time opt-in for controlled Endless Arcade benchmarks.
///
/// Debug builds and existing QA builds do not implicitly enable this flag.
/// Future benchmark entry points must check it before creating a session.
class QaBenchmarkFlags {
  QaBenchmarkFlags._();

  static const bool enabled =
      bool.fromEnvironment('TJ45O_BENCHMARK', defaultValue: false);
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
