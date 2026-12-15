import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme.dart';
import '../../data/subsonic/models.dart';
import '../../state/providers.dart';
import '../screens/lyrics_sheet.dart';
import 'scenes.dart';

/// Lean-back lyrics over a scene: one line at a time, large, entering with
/// an effect that matches the scene (a lava lamp's line pops in with a
/// bounce, an aurora's rises out of a blur, a gradient drift's slides in
/// filled with the cover's colours). The line before fades away above and
/// the next one waits faintly below. Untimed lyrics scroll as before.
class SceneLyrics extends ConsumerWidget {
  const SceneLyrics({super.key, required this.style, required this.palette});
  final SceneStyle style;
  final ScenePalette palette;

  /// The line playing at [position]: the last one started, or -1 before the first.
  static int lineAt(List<LyricLine> lines, Duration position) {
    var idx = -1;
    for (var i = 0; i < lines.length; i++) {
      final start = lines[i].start;
      if (start != null && start <= position) idx = i;
    }
    return idx;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lyrics = ref.watch(currentLyricsProvider).valueOrNull;
    if (lyrics == null || lyrics.lines.isEmpty) return const SizedBox.shrink();
    if (!lyrics.synced) return const LyricsPanel(showTitle: false, lineSize: 40);
    final position = ref.watch(positionProvider).valueOrNull?.position ?? Duration.zero;
    final i = lineAt(lyrics.lines, position);
    final look = LyricLook.of(style, palette);
    final lines = lyrics.lines;
    // The line being sung shows its adlibs under it; the faint lines around
    // it only show them when the backing singers have the whole line.
    Widget line(int at, TextStyle textStyle, {Key? key, bool adlibs = false}) {
      if (at < 0 || at >= lines.length) return SizedBox(key: key, height: textStyle.fontSize);
      final text = lines[at].text;
      if (text.isEmpty) {
        // Instrumental gap (Figtree has no ♪ glyph).
        return Icon(
          Icons.music_note_rounded,
          key: key,
          size: (textStyle.fontSize ?? 40) * 1.1,
          color: textStyle.color,
          shadows: textStyle.shadows,
        );
      }
      final voices = lyrics.voices[at];
      final shown = adlibs || voices.lead.isEmpty ? voices : LyricVoices(voices.lead);
      return DefaultTextStyle(
        key: key,
        style: textStyle,
        textAlign: TextAlign.center,
        // The faint lines are small already: their backing vocals barely shrink.
        child: LyricVoicesText(shown, textAlign: TextAlign.center, backingScale: adlibs ? 0.5 : 0.85),
      );
    }

    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _handoff(line(i - 1, look.around, key: ValueKey('before-$i')), _aroundFor, _fadeIn),
          const SizedBox(height: 28),
          _handoff(look.paint(line(i, look.current, key: ValueKey('now-$i'), adlibs: true)), look.duration, look.enter),
          const SizedBox(height: 28),
          _handoff(line(i + 1, look.around, key: ValueKey('next-$i')), _aroundFor, _fadeIn),
        ],
      ),
    );
  }

  /// How long a line takes to leave before the next one arrives in its place.
  static const leave = Duration(milliseconds: 220);
  static const _aroundFor = Duration(milliseconds: 350);
  static Widget _fadeIn(Widget child, Animation<double> a) => FadeTransition(opacity: a, child: child);

  /// Swaps in [child] in turn: the line there leaves first, fading as it
  /// drifts up, and only then does [child] arrive with [enter], so the two
  /// never sit on top of each other mid-fade.
  static Widget _handoff(Widget child, Duration enterFor, AnimatedSwitcherTransitionBuilder enter) {
    final total = leave + enterFor;
    final wait = Interval(leave.inMicroseconds / total.inMicroseconds, 1);
    return AnimatedSwitcher(
      duration: total,
      reverseDuration: leave,
      transitionBuilder: (c, a) => c.key == child.key
          ? enter(c, CurvedAnimation(parent: a, curve: wait))
          : FadeTransition(
              opacity: a,
              child: SlideTransition(
                position: Tween(begin: const Offset(0, -0.3), end: Offset.zero).animate(a),
                child: c,
              ),
            ),
      child: child,
    );
  }
}

/// How one scene's lyrics look and arrive.
class LyricLook {
  const LyricLook({
    required this.current,
    required this.around,
    required this.enter,
    required this.duration,
    this.fill,
  });

  /// The line being sung.
  final TextStyle current;

  /// The lines before and after it.
  final TextStyle around;

  /// How the line being sung arrives.
  final AnimatedSwitcherTransitionBuilder enter;
  final Duration duration;

  /// Paints the line being sung with these colours, left to right.
  final List<Color>? fill;

  Widget paint(Widget line) {
    final colors = fill;
    if (colors == null) return line;
    return ShaderMask(
      key: line.key,
      blendMode: BlendMode.srcIn,
      shaderCallback: (r) => LinearGradient(colors: colors).createShader(r),
      child: line,
    );
  }

  static TextStyle _base(
    double size,
    FontWeight weight,
    Color color, {
    String family = SonarFonts.family,
    double spacing = 0,
    List<Shadow>? shadows,
  }) => TextStyle(
    fontFamily: family,
    fontSize: size,
    height: 1.25,
    fontWeight: weight,
    // Fredoka and Quicksand are variable fonts: the weight is an axis.
    fontVariations: [FontVariation.weight(weight.value.toDouble())],
    letterSpacing: spacing,
    color: color,
    shadows: shadows,
  );

  factory LyricLook.of(SceneStyle style, ScenePalette p) {
    const dark = Shadow(color: Color(0x99000000), blurRadius: 14, offset: Offset(0, 2));
    switch (style) {
      case SceneStyle.lavaLamp:
        // Round, bubbly letters (Fredoka) that pop in like a blob, with a warm glow.
        return LyricLook(
          current: _base(
            60,
            FontWeight.w600,
            Colors.white,
            family: SonarFonts.fredoka,
            shadows: [
              Shadow(color: p.tones.first.withValues(alpha: 0.9), blurRadius: 34),
              dark,
            ],
          ),
          around: _base(
            27,
            FontWeight.w500,
            const Color(0x80FFFFFF),
            family: SonarFonts.fredoka,
            shadows: const [dark],
          ),
          duration: const Duration(milliseconds: 700),
          enter: (child, a) => FadeTransition(
            opacity: CurvedAnimation(parent: a, curve: const Interval(0, 0.4)),
            child: ScaleTransition(
              scale: Tween(begin: 0.55, end: 1.0).animate(CurvedAnimation(parent: a, curve: Curves.elasticOut)),
              child: child,
            ),
          ),
        );
      case SceneStyle.aurora:
        // Light, airy letters (Quicksand) rising out of a blur, glowing in the
        // sky's colours.
        return LyricLook(
          current: _base(
            54,
            FontWeight.w500,
            Colors.white,
            family: SonarFonts.quicksand,
            spacing: 3,
            shadows: [
              Shadow(color: p.tones[1].withValues(alpha: 0.85), blurRadius: 28),
              Shadow(color: p.tones[2].withValues(alpha: 0.6), blurRadius: 60),
              dark,
            ],
          ),
          around: _base(
            23,
            FontWeight.w500,
            const Color(0x70FFFFFF),
            family: SonarFonts.quicksand,
            spacing: 2.5,
            shadows: const [dark],
          ),
          duration: const Duration(milliseconds: 900),
          enter: (child, a) {
            final t = CurvedAnimation(parent: a, curve: Curves.easeOutCubic);
            return FadeTransition(
              opacity: t,
              child: SlideTransition(
                position: Tween(begin: const Offset(0, 0.35), end: Offset.zero).animate(t),
                child: AnimatedBuilder(
                  animation: t,
                  child: child,
                  builder: (_, child) {
                    final blur = (1 - t.value) * 10;
                    return blur < 0.2
                        ? child!
                        : ImageFiltered(
                            imageFilter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
                            child: child,
                          );
                  },
                ),
              ),
            );
          },
        );
      case SceneStyle.gradientDrift:
        // Elegant serif letters (DM Serif Display) filled with the cover's
        // colours, sliding in.
        return LyricLook(
          current: _base(62, FontWeight.w400, Colors.white, family: SonarFonts.dmSerif),
          around: _base(
            27,
            FontWeight.w400,
            const Color(0x80FFFFFF),
            family: SonarFonts.dmSerif,
            shadows: const [dark],
          ),
          duration: const Duration(milliseconds: 650),
          fill: [Colors.white, p.tones[0], p.tones[1]],
          enter: (child, a) {
            final t = CurvedAnimation(parent: a, curve: Curves.easeOutQuart);
            return FadeTransition(
              opacity: t,
              child: SlideTransition(
                position: Tween(begin: const Offset(-0.12, 0), end: Offset.zero).animate(t),
                child: child,
              ),
            );
          },
        );
    }
  }
}
