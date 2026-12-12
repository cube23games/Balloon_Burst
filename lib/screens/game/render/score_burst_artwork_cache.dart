import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Route-owned experimental score textures. No global resources or gameplay
/// dependencies. Pixel memory is estimated as RGBA8, not GPU allocation proof.
class ScoreBurstArtworkCache {
  static const int maxEntries = 12;
  static const int maxEstimatedBytes = 8 * 1024 * 1024;
  static const int maxDimension = 1024;

  final _entries = LinkedHashMap<_ArtworkKey, _Artwork>();
  int _bytes = 0;
  int _requests = 0;
  int _hits = 0;
  int _misses = 0;
  int _fallbacks = 0;
  int _evictions = 0;
  int _peakBytes = 0;
  bool _disposed = false;

  Map<String, Object?> get report => Map.unmodifiable({
    'scope': 'scoreBurstDrawRequests',
    'requests': _requests,
    'hits': _hits,
    'misses': _misses,
    'fallbacks': _fallbacks,
    'evictions': _evictions,
    'entries': _entries.length,
    'estimatedBytes': _bytes,
    'peakEstimatedBytes': _peakBytes,
    'maxEntries': maxEntries,
    'maxEstimatedBytes': maxEstimatedBytes,
    'disposed': _disposed,
  });

  /// Returns false for unsupported sizes or failed image creation; caller
  /// must use the original renderer in that case. The original painter fades
  /// each shadow and glyph separately. A cached composited image fades as a
  /// group, so overlap alpha can differ slightly at partial opacity.
  bool paint(
    Canvas canvas, {
    required String text,
    required Color color,
    required List<Shadow> shadows,
    required bool isPerfect,
    required double devicePixelRatio,
    required double left,
    required double top,
    required double scale,
    required double fade,
  }) {
    if (_disposed) return false;
    _requests++;
    if (!devicePixelRatio.isFinite || devicePixelRatio <= 0 ||
        text.length > 32) {
      _misses++;
      _fallbacks++;
      return false;
    }
    final dpr = devicePixelRatio.clamp(1.0, 3.0).toDouble();
    final key = _ArtworkKey(text, color, List.unmodifiable(shadows),
        isPerfect, dpr);
    var artwork = _entries.remove(key);
    if (artwork != null) {
      _hits++;
      _entries[key] = artwork;
    } else {
      _misses++;
      try {
        artwork = _create(key);
      } catch (_) {
        _fallbacks++;
        return false;
      }
      if (artwork == null) {
        _fallbacks++;
        return false;
      }
      while (_entries.isNotEmpty &&
          (_entries.length >= maxEntries ||
           _bytes + artwork.bytes > maxEstimatedBytes)) {
        final oldest = _entries.remove(_entries.keys.first)!;
        _bytes -= oldest.bytes;
        oldest.image.dispose();
        _evictions++;
      }
      _entries[key] = artwork;
      _bytes += artwork.bytes;
      _peakBytes = math.max(_peakBytes, _bytes);
    }

    canvas.save();
    canvas.translate(left + artwork.textWidth / 2,
        top + artwork.textHeight / 2);
    canvas.scale(scale);
    final dest = Rect.fromLTWH(
      -artwork.textWidth / 2 - artwork.padding,
      -artwork.textHeight / 2 - artwork.padding,
      artwork.image.width / dpr,
      artwork.image.height / dpr,
    );
    canvas.drawImageRect(
      artwork.image,
      Rect.fromLTWH(0, 0, artwork.image.width.toDouble(),
          artwork.image.height.toDouble()),
      dest,
      Paint()
        ..color = Colors.white.withOpacity(fade.clamp(0.0, 1.0).toDouble())
        ..filterQuality = FilterQuality.low,
    );
    canvas.restore();
    return true;
  }

  _Artwork? _create(_ArtworkKey key) {
    final painter = TextPainter(
      text: TextSpan(
        text: key.text,
        style: TextStyle(
          color: key.color,
          fontSize: key.isPerfect ? 24 : 18,
          fontWeight: FontWeight.w900,
          letterSpacing: key.isPerfect ? 1.1 : 0.0,
          shadows: key.shadows,
        ),
      ),
      textDirection: TextDirection.ltr,
    );
    try {
      painter.layout();
      // Conservative padding for blurred shadows, offsets and antialiasing.
      var padding = 4.0;
      for (final shadow in key.shadows) {
        padding = math.max(padding, 4 * shadow.blurSigma +
            math.max(shadow.offset.dx.abs(), shadow.offset.dy.abs()) + 4);
      }
      final width = ((painter.width + 2 * padding) * key.dpr).ceil();
      final height = ((painter.height + 2 * padding) * key.dpr).ceil();
      if (width <= 0 || height <= 0 || width > maxDimension ||
          height > maxDimension ||
          width * height * 4 > maxEstimatedBytes) return null;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.scale(key.dpr);
      painter.paint(canvas, Offset(padding, padding));
      final picture = recorder.endRecording();
      try {
        // The engine may defer actual texture rasterization to first use.
        final image = picture.toImageSync(width, height);
        return _Artwork(image, painter.width, painter.height, padding);
      } finally {
        picture.dispose();
      }
    } finally {
      painter.dispose();
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final artwork in _entries.values) {
      artwork.image.dispose();
    }
    _entries.clear();
    _bytes = 0;
  }
}

class _Artwork {
  final ui.Image image;
  final double textWidth;
  final double textHeight;
  final double padding;
  _Artwork(this.image, this.textWidth, this.textHeight, this.padding);
  int get bytes => image.width * image.height * 4;
}

class _ArtworkKey {
  final String text;
  final Color color;
  final List<Shadow> shadows;
  final bool isPerfect;
  final double dpr;
  _ArtworkKey(this.text, this.color, this.shadows, this.isPerfect, this.dpr);

  @override
  bool operator ==(Object other) =>
      other is _ArtworkKey && text == other.text && color == other.color &&
      isPerfect == other.isPerfect && dpr == other.dpr &&
      shadows.length == other.shadows.length &&
      Iterable<int>.generate(shadows.length)
          .every((i) => shadows[i] == other.shadows[i]);

  @override
  int get hashCode =>
      Object.hash(text, color, isPerfect, dpr, Object.hashAll(shadows));
}
