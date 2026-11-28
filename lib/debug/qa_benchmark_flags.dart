/// Explicit build-time opt-in for controlled Endless Arcade benchmarks.
///
/// Debug builds and existing QA builds do not implicitly enable this flag.
/// Future benchmark entry points must check it before creating a session.
class QaBenchmarkFlags {
  QaBenchmarkFlags._();

  static const bool enabled =
      bool.fromEnvironment('TJ45O_BENCHMARK', defaultValue: false);
}
