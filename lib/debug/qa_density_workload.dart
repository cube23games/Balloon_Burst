import 'dart:ui';

import '../gameplay/balloon.dart';

/// B20c: same IDs, artwork and translation at each equal-count comparison.
/// Only center spacing changes. No game engine, random spawning or input.
class QaDensityWorkload {
  final int count;
  final bool overlapping;
  const QaDensityWorkload(this.count, {this.overlapping = false});

  String get label => '${count}_${overlapping ? 'overlapping' : 'separated'}';
  double get pitch => overlapping ? 12 : 52;

  static const forward = <QaDensityWorkload>[
    QaDensityWorkload(0),
    QaDensityWorkload(1),
    QaDensityWorkload(3),
    QaDensityWorkload(3, overlapping: true),
    QaDensityWorkload(6),
    QaDensityWorkload(6, overlapping: true),
    QaDensityWorkload(12),
    QaDensityWorkload(12, overlapping: true),
  ];

  static List<QaDensityWorkload> get sequence =>
      List.unmodifiable([...forward, ...forward.reversed]);

  static const double speed = 120;
  static const double amplitude = 48;
  static const minimumSize = Size(220, 340);

  /// Continuous triangular translation; identical in every workload.
  /// The turn is intentional, not a dropped frame or wrap teleport.
  static double translation(double seconds) {
    const leg = 2 * amplitude / speed;
    final t = seconds % (2 * leg);
    return t <= leg ? -amplitude + speed * t
        : amplitude - speed * (t - leg);
  }

  List<Balloon> balloons(Size size, double seconds) {
    if (count == 0) return const [];
    final columns = count == 1 ? 1 : 3;
    final rows = (count + columns - 1) ~/ columns;
    final dy = translation(seconds);
    return List.generate(count, (i) {
      final x = (i % columns - (columns - 1) / 2) * pitch;
      final y = (i ~/ columns - (rows - 1) / 2) * pitch;
      return Balloon(
        id: 'density_balloon_$i',
        y: size.height / 2 + y + dy,
        xOffset: x * 2 / size.width,
      );
    }, growable: false);
  }
}


/// B20d compares the same callback source and geometry through three
/// rendering paths. Reverse order balances first/last exposure.
enum QaDensityRenderPath { rebuild, painterSignal, retainedTransform }

class QaDensityArchitecturePhase {
  final QaDensityWorkload workload;
  final QaDensityRenderPath path;
  const QaDensityArchitecturePhase(this.workload, this.path);

  static List<QaDensityArchitecturePhase> get sequence {
    const workloads = [
      QaDensityWorkload(0), QaDensityWorkload(1),
      QaDensityWorkload(6), QaDensityWorkload(6, overlapping: true),
    ];
    final forward = <QaDensityArchitecturePhase>[
      for (final workload in workloads)
        for (final path in QaDensityRenderPath.values)
          QaDensityArchitecturePhase(workload, path),
    ];
    return List.unmodifiable([...forward, ...forward.reversed]);
  }
}

/// B20e: every permutation of 0, 1 and 6 separated balloons exactly once.
/// Each workload occupies each position twice, with no adjacent repeats.
/// The render architecture is fixed across phases.
class QaCadencePhasePlan {
  static const blocks = <List<int>>[
    [0, 1, 6], [0, 6, 1], [6, 0, 1],
    [6, 1, 0], [1, 6, 0], [1, 0, 6],
  ];

  static List<QaDensityArchitecturePhase> get sequence => List.unmodifiable([
    for (final block in blocks)
      for (final count in block)
        QaDensityArchitecturePhase(
            QaDensityWorkload(count), QaDensityRenderPath.painterSignal),
  ]);
}
