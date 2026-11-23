import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../core/scene_style.dart';

export '../../core/scene_style.dart';

/// [style] behind [child], coloured from [colors] (the cover's glow colours,
/// see `glowColors`). Moves while [playing], drifts almost to a stop when
/// paused. Repaints at most 30 times a second.
class SceneBackdrop extends StatefulWidget {
  const SceneBackdrop({
    super.key,
    required this.style,
    required this.colors,
    required this.playing,
    required this.child,
  });
  final SceneStyle style;
  final List<Color> colors;
  final bool playing;
  final Widget child;

  @override
  State<SceneBackdrop> createState() => _SceneBackdropState();
}

/// Frames between repaints: 60 Hz screens draw a scene every other frame.
const sceneFrameInterval = Duration(microseconds: 33333);

class _SceneBackdropState extends State<SceneBackdrop> with SingleTickerProviderStateMixin {
  /// Scene time in seconds; slower while paused.
  final _time = ValueNotifier<double>(0);
  late final Ticker _ticker = createTicker(_tick);
  Duration _last = Duration.zero;
  Duration _drawn = -sceneFrameInterval;
  double _clock = 0;
  double _speed = 1;

  @override
  void initState() {
    super.initState();
    _speed = widget.playing ? 1 : 0.15;
    _ticker.start();
  }

  void _tick(Duration elapsed) {
    final dt = (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    // Ease towards full speed or a slow drift, rather than jumping.
    final target = widget.playing ? 1.0 : 0.15;
    _speed += (target - _speed) * min(1.0, dt * 2);
    _clock += dt * _speed;
    if (elapsed - _drawn >= sceneFrameInterval) {
      _drawn = elapsed;
      _time.value = _clock;
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _time.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = ScenePalette.from(widget.colors);
    final painter = switch (widget.style) {
      SceneStyle.lavaLamp => LavaLampPainter(_time, palette),
      SceneStyle.aurora => AuroraPainter(_time, palette),
      SceneStyle.gradientDrift => GradientDriftPainter(_time, palette),
    };
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 900),
            child: CustomPaint(
              key: ValueKey((widget.style, palette)),
              painter: painter,
              size: Size.infinite,
            ),
          ),
        ),
        widget.child,
      ],
    );
  }
}

/// The scene's colours: a dark ground and three bright tones, from the
/// cover's (darkened, text-safe) glow colours.
@immutable
class ScenePalette {
  const ScenePalette(this.ground, this.tones);
  final Color ground;
  final List<Color> tones;

  factory ScenePalette.from(List<Color> glow) {
    final base = glow.isEmpty ? const [Color(0xFF1ED760)] : glow;
    Color bright(Color c) {
      final h = HSLColor.fromColor(c);
      return h.withLightness(h.lightness.clamp(0.55, 0.7)).withSaturation(h.saturation.clamp(0.55, 0.95)).toColor();
    }

    final ground = HSLColor.fromColor(base.first);
    return ScenePalette(
      ground.withLightness(0.07).withSaturation(ground.saturation.clamp(0.2, 0.6)).toColor(),
      [for (var i = 0; i < 3; i++) bright(base[min(i + (base.length > 1 ? 1 : 0), base.length - 1)])],
    );
  }

  @override
  bool operator ==(Object other) => other is ScenePalette && other.ground == ground && _sameTones(other.tones);
  bool _sameTones(List<Color> o) => o.length == tones.length && [for (var i = 0; i < o.length; i++) o[i] == tones[i]].every((b) => b);
  @override
  int get hashCode => Object.hash(ground, Object.hashAll(tones));
}

abstract class _ScenePainter extends CustomPainter {
  _ScenePainter(this.time, this.palette) : super(repaint: time);
  final ValueListenable<double> time;
  final ScenePalette palette;

  @override
  bool shouldRepaint(_ScenePainter old) => old.palette != palette || old.time != time;
}

/// Slow blobs that merge and split. The outline is traced from the blobs'
/// combined pull ([lavaOutline]) and drawn as a shape, so its edge is crisp
/// on any screen. (It used to be blurred circles with the blur's edge
/// sharpened again; the TV's graphics chip blurs at a fraction of the
/// screen's size, and the blobs came out soft and smeared there.)
class LavaLampPainter extends _ScenePainter {
  LavaLampPainter(super.time, super.palette);

  // (sway x, speed x, speed y, sway y, size) per blob.
  static const _blobs = [
    (0.30, 1.10, 0.70, 0.35, 0.16),
    (0.35, 0.80, 0.90, 0.30, 0.13),
    (0.25, 1.30, 0.50, 0.40, 0.11),
    (0.40, 0.60, 1.20, 0.25, 0.10),
    (0.20, 0.95, 0.65, 0.38, 0.12),
    (0.33, 0.70, 1.05, 0.33, 0.09),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final t = time.value * 0.12;
    final rect = Offset.zero & size;
    canvas.drawRect(rect, Paint()..color = palette.ground);
    final blobs = [
      for (var i = 0; i < _blobs.length; i++)
        (
          Offset(
            size.width * (0.5 + _blobs[i].$1 * sin(t * _blobs[i].$2 + i * 1.3)),
            size.height * (0.5 + _blobs[i].$4 * sin(t * _blobs[i].$3 + i * 0.9)),
          ),
          size.shortestSide * _blobs[i].$5 * 1.55,
        ),
    ];
    canvas.save();
    canvas.clipPath(lavaOutline(blobs, size));
    // One wax in the cover's colour, like a real lamp: lighter at the top,
    // deeper at the bottom. (Blobs of different colours left smudged halos
    // where they met, and mixing two went muddy.)
    final wax = HSLColor.fromColor(palette.tones.first);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = ui.Gradient.linear(rect.topCenter, rect.bottomCenter, [
          wax.withLightness((wax.lightness + 0.08).clamp(0, 1)).toColor(),
          wax.withLightness((wax.lightness - 0.14).clamp(0, 1)).toColor(),
        ]),
    );
    canvas.restore();
    // A soft darkening at the bottom, where the title sits.
    canvas.drawRect(
      rect,
      Paint()
        ..shader = ui.Gradient.linear(rect.topCenter, rect.bottomCenter, [
          const Color(0x00000000),
          const Color(0x66000000),
        ]),
    );
  }
}

/// How far a blob's pull reaches, in its radii: blobs closer than this start
/// to flow together.
const lavaReach = 1.6;

/// The pull of a lone blob at its own edge.
final _lavaEdge = pow(1 - 1 / (lavaReach * lavaReach), 2).toDouble();

/// The outline of [blobs] (centre, radius) flowing into one another: where
/// their combined pull is strong enough, traced on a grid (marching squares)
/// into closed shapes. A lone blob's outline is its circle.
Path lavaOutline(List<(Offset, double)> blobs, Size size) {
  final cell = max(4.0, size.shortestSide / 108);
  // A cell of margin all round with no pull, so every outline closes off
  // screen.
  final cols = (size.width / cell).ceil() + 3, rows = (size.height / cell).ceil() + 3;
  final v = Float64List(cols * rows)..fillRange(0, cols * rows, -_lavaEdge);
  Offset at(int i, int j) => Offset((i - 1) * cell, (j - 1) * cell);
  /// How far above the edge the pull at [p] is (negative: outside).
  double over(Offset p) {
    var pull = 0.0;
    for (final (c, r) in blobs) {
      final reach = r * lavaReach;
      final q = 1 - (p - c).distanceSquared / (reach * reach);
      if (q > 0) pull += q * q;
    }
    return pull - _lavaEdge;
  }

  for (var j = 1; j < rows - 1; j++) {
    for (var i = 1; i < cols - 1; i++) {
      v[j * cols + i] = over(at(i, j));
    }
  }

  // Edges of the grid by number: across from (i, j) is 2n, down is 2n + 1.
  final points = <int, Offset>{};
  int edge(int i, int j, bool down) {
    final n = j * cols + i;
    final id = n * 2 + (down ? 1 : 0);
    points.putIfAbsent(id, () {
      final a = v[n], b = v[down ? n + cols : n + 1];
      final s = a / (a - b);
      final from = at(i, j);
      return from + (down ? Offset(0, s * cell) : Offset(s * cell, 0));
    });
    return id;
  }

  final segments = <(int, int)>[];
  for (var j = 0; j < rows - 1; j++) {
    for (var i = 0; i < cols - 1; i++) {
      final n = j * cols + i;
      final a = v[n] > 0, b = v[n + 1] > 0, c = v[n + cols + 1] > 0, d = v[n + cols] > 0;
      final crossed = [
        if (a != b) edge(i, j, false), // top
        if (b != c) edge(i + 1, j, true), // right
        if (d != c) edge(i, j + 1, false), // bottom
        if (a != d) edge(i, j, true), // left
      ];
      if (crossed.length == 2) {
        segments.add((crossed[0], crossed[1]));
      } else if (crossed.length == 4) {
        // Two corners in, diagonally: the pull at the middle decides whether
        // they join (the corners' average can say yes when it is no).
        final middleIn = over(at(i, j) + Offset(cell / 2, cell / 2)) > 0;
        final [top, right, bottom, left] = crossed;
        if (a == middleIn) {
          segments
            ..add((top, right))
            ..add((bottom, left));
        } else {
          segments
            ..add((top, left))
            ..add((right, bottom));
        }
      }
    }
  }

  // Every crossing point joins exactly two segments: follow them round.
  final touching = <int, List<int>>{};
  for (var s = 0; s < segments.length; s++) {
    touching.putIfAbsent(segments[s].$1, () => []).add(s);
    touching.putIfAbsent(segments[s].$2, () => []).add(s);
  }
  final done = List.filled(segments.length, false);
  final path = Path()..fillType = PathFillType.evenOdd;
  for (var s = 0; s < segments.length; s++) {
    if (done[s]) continue;
    done[s] = true;
    final (start, first) = segments[s];
    path.moveTo(points[start]!.dx, points[start]!.dy);
    var here = first;
    while (here != start) {
      path.lineTo(points[here]!.dx, points[here]!.dy);
      final next = touching[here]!.where((t) => !done[t]).firstOrNull;
      if (next == null) break;
      done[next] = true;
      here = segments[next].$1 == here ? segments[next].$2 : segments[next].$1;
    }
    path.close();
  }
  return path;
}

/// Soft bands of light drifting across a dark sky.
class AuroraPainter extends _ScenePainter {
  AuroraPainter(super.time, super.palette);

  @override
  void paint(Canvas canvas, Size size) {
    final t = time.value * 0.1;
    final rect = Offset.zero & size;
    canvas.drawRect(rect, Paint()..color = palette.ground);
    // Enough blur for soft light, not so much it looks out of focus.
    final blur = size.shortestSide * 0.022;
    canvas.saveLayer(rect, Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur));
    for (var b = 0; b < 3; b++) {
      final top = size.height * (0.18 + b * 0.16);
      final path = Path()..moveTo(0, top + size.height * 0.5);
      final steps = 28;
      for (var i = 0; i <= steps; i++) {
        final x = size.width * i / steps;
        final y = top + size.height * 0.13 * sin(i / steps * 5 + t * (1 + b * 0.35) + b * 2);
        path.lineTo(x, y);
      }
      path
        ..lineTo(size.width, top + size.height * 0.5)
        ..close();
      final tone = palette.tones[b];
      canvas.drawPath(
        path,
        Paint()
          ..shader = ui.Gradient.linear(Offset(0, top - size.height * 0.1), Offset(0, top + size.height * 0.45), [
            tone.withValues(alpha: 0.85),
            tone.withValues(alpha: 0),
          ]),
      );
    }
    canvas.restore();
  }
}

/// Two or three of the cover's colours, slowly moving.
class GradientDriftPainter extends _ScenePainter {
  GradientDriftPainter(super.time, super.palette);

  @override
  void paint(Canvas canvas, Size size) {
    final t = time.value * 0.08;
    final rect = Offset.zero & size;
    canvas.drawRect(rect, Paint()..color = palette.ground);
    for (var i = 0; i < 3; i++) {
      final c = Offset(
        size.width * (0.5 + 0.4 * sin(t * (0.9 + i * 0.25) + i * 2.1)),
        size.height * (0.5 + 0.4 * cos(t * (0.7 + i * 0.3) + i * 1.7)),
      );
      final r = size.longestSide * 0.6;
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..shader = ui.Gradient.radial(c, r, [
            palette.tones[i].withValues(alpha: 0.75),
            palette.tones[i].withValues(alpha: 0),
          ]),
      );
    }
  }
}
