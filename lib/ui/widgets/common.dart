import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../core/platform.dart';
import '../../core/theme.dart';
import '../../data/musicbrainz/musicbrainz_client.dart';
import '../../data/soulbeet/soulbeet_client.dart';
import '../../data/subsonic/subsonic_client.dart';

/// On the TV, Up and Down move on from [child]'s slider; Left and Right
/// still change it. Flutter's sliders otherwise keep all four arrow keys, so
/// the remote got stuck on the first one it reached.
class ArrowsLeaveSlider extends StatelessWidget {
  const ArrowsLeaveSlider({super.key, required this.child, this.tv});
  final Widget child;

  /// Default: [onTv].
  final bool? tv;

  @override
  Widget build(BuildContext context) => tv ?? onTv
      ? MediaQuery(
          data: MediaQuery.of(context).copyWith(navigationMode: NavigationMode.directional),
          child: child,
        )
      : child;
}

/// A [GestureDetector] that the TV remote can also reach: on the TV it takes
/// focus, shows the highlight, and OK taps it. Elsewhere it is just the
/// GestureDetector. Cards and links that only had a GestureDetector were
/// invisible to the remote's arrows.
class Tappable extends StatefulWidget {
  const Tappable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTap,
    this.behavior,
    this.radius = SonarRadius.art,
    this.tv,
  });
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onSecondaryTap;
  final HitTestBehavior? behavior;

  /// The highlight's corners.
  final double radius;

  /// Default: [onTv].
  final bool? tv;

  @override
  State<Tappable> createState() => _TappableState();
}

class _TappableState extends State<Tappable> {
  bool _highlight = false;

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final tap = GestureDetector(
      onTap: w.onTap,
      onLongPress: w.onLongPress,
      onSecondaryTap: w.onSecondaryTap,
      behavior: w.behavior,
      child: w.child,
    );
    if (!(w.tv ?? onTv)) return tap;
    return FocusableActionDetector(
      enabled: w.onTap != null,
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            w.onTap?.call();
            return null;
          },
        ),
      },
      onShowFocusHighlight: (on) => setState(() => _highlight = on),
      // The TV's highlight (theme.dart): a white ring, over the card, and a
      // soft white lift behind it (over the card it would wash out the art).
      child: AnimatedContainer(
        duration: SonarMotion.fast,
        curve: SonarMotion.curve,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(w.radius),
          color: _highlight ? tvFocusColor : const Color(0x00FFFFFF),
        ),
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(w.radius),
          border: Border.all(color: _highlight ? tvFocusRing.color : const Color(0x00FFFFFF), width: tvFocusRing.width),
        ),
        child: tap,
      ),
    );
  }
}

String formatDuration(Duration d) {
  final h = d.inHours, m = d.inMinutes.remainder(60), s = d.inSeconds.remainder(60);
  final ss = s.toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$ss' : '$m:$ss';
}

String formatLongDuration(Duration d) {
  final h = d.inHours, m = d.inMinutes.remainder(60);
  if (h > 0) return '$h hr $m min';
  return '${d.inMinutes} min';
}

String errorText(Object e) => switch (e) {
  SubsonicException() => e.message,
  SoulbeetException() => e.message,
  MusicBrainzException() => e.message,
  _ => 'Something went wrong.',
};

class SectionHeader extends StatelessWidget {
  const SectionHeader(this.title, {super.key, this.trailing});
  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(SonarSpacing.gutter, SonarSpacing.section, SonarSpacing.gutter, 12),
    child: Row(
      children: [
        Expanded(child: Text(title, style: Theme.of(context).textTheme.titleLarge)),
        ?trailing,
      ],
    ),
  );
}

/// Height of the mini player + nav bar floating over the tab pages, measured
/// by the app shell. Pages outside the shell (Settings, Queue) see none.
class BottomChrome extends InheritedNotifier<ValueNotifier<double>> {
  const BottomChrome({super.key, required ValueNotifier<double> height, required super.child})
    : super(notifier: height);

  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BottomChrome>()?.notifier?.value ?? 0;
}

/// Space a scrolling page needs at its end so the last item clears whatever
/// floats over the bottom: the player bar and tabs, or just the gesture bar.
double bottomInset(BuildContext context) {
  final chrome = BottomChrome.of(context);
  final system = MediaQuery.paddingOf(context).bottom;
  return (chrome > system ? chrome : system) + 24;
}

/// Clears the mini player + nav bar that float over scroll content.
class SliverBottomSpacer extends StatelessWidget {
  const SliverBottomSpacer({super.key});

  @override
  Widget build(BuildContext context) => SliverToBoxAdapter(child: SizedBox(height: bottomInset(context)));
}

/// Reports its child's height after each layout that changes it.
class MeasureHeight extends SingleChildRenderObjectWidget {
  const MeasureHeight({super.key, required this.onHeight, required super.child});
  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderMeasureHeight(onHeight);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderMeasureHeight).onHeight = onHeight;
}

class _RenderMeasureHeight extends RenderProxyBox {
  _RenderMeasureHeight(this.onHeight);
  ValueChanged<double> onHeight;
  double? _last;

  @override
  void performLayout() {
    super.performLayout();
    final h = size.height;
    if (h == _last) return;
    _last = h;
    // Listeners rebuild, which can't happen mid-layout.
    WidgetsBinding.instance.addPostFrameCallback((_) => onHeight(h));
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, this.message, this.action});
  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 48, color: SonarColors.textSecondary),
          const SizedBox(height: 16),
          Text(title, style: Theme.of(context).textTheme.titleMedium, textAlign: TextAlign.center),
          if (message != null) ...[
            const SizedBox(height: 6),
            Text(message!, style: Theme.of(context).textTheme.bodyMedium, textAlign: TextAlign.center),
          ],
          if (action != null) ...[const SizedBox(height: 20), action!],
        ],
      ),
    ),
  );
}

class ErrorState extends StatelessWidget {
  const ErrorState({super.key, required this.error, required this.onRetry});
  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => EmptyState(
    icon: Icons.cloud_off_rounded,
    title: errorText(error),
    action: OutlinedButton(onPressed: onRetry, child: const Text('Try again')),
  );
}

class LoadingState extends StatelessWidget {
  const LoadingState({super.key});

  @override
  Widget build(BuildContext context) =>
      const Center(child: SizedBox.square(dimension: 28, child: CircularProgressIndicator(strokeWidth: 2.5)));
}

/// Large round play button in the current accent colour. On the TV, focus
/// rings it in white, a little apart, and it grows a touch.
class PlayButton extends StatefulWidget {
  const PlayButton({super.key, required this.color, required this.onPressed, this.size = 56, this.playing = false});
  final Color color;
  final VoidCallback? onPressed;
  final double size;
  final bool playing;

  /// How much it grows while focused on the TV.
  static const focusGrow = 1.08;

  @override
  State<PlayButton> createState() => _PlayButtonState();
}

class _PlayButtonState extends State<PlayButton> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final PlayButton(:color, :onPressed, :size, :playing) = widget;
    final fg = ThemeData.estimateBrightnessForColor(color) == Brightness.dark ? Colors.white : Colors.black;
    final ring = onTv && _focused;
    final button = Material(
      color: color,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onFocusChange: (f) => setState(() => _focused = f),
        // The ring shows focus; a tint over the disc would only dull it.
        focusColor: onTv ? const Color(0x00000000) : null,
        onTap: onPressed == null
            ? null
            : () {
                HapticFeedback.lightImpact();
                onPressed();
              },
        child: SizedBox.square(
          dimension: size,
          child: AnimatedSwitcher(
            duration: SonarMotion.fast,
            transitionBuilder: (c, a) => ScaleTransition(
              scale: a,
              child: FadeTransition(opacity: a, child: c),
            ),
            child: Icon(
              playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              key: ValueKey(playing),
              color: fg,
              size: size * 0.55,
            ),
          ),
        ),
      ),
    );
    if (!onTv) return button;
    return AnimatedScale(
      scale: ring ? PlayButton.focusGrow : 1,
      duration: SonarMotion.fast,
      curve: SonarMotion.curve,
      child: CustomPaint(
        key: const ValueKey('play-ring'),
        foregroundPainter: ring ? const _GapRing() : null,
        child: button,
      ),
    );
  }
}

/// [tvFocusRing] round a circle, a few pixels out from it.
class _GapRing extends CustomPainter {
  const _GapRing();
  static const gap = 4.0;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawCircle(
    size.center(Offset.zero),
    size.shortestSide / 2 + gap + tvFocusRing.width / 2,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = tvFocusRing.width
      ..color = tvFocusRing.color,
  );

  @override
  bool shouldRepaint(_GapRing old) => false;
}

/// App bar for pages with a big header: see-through over the header, then
/// fades to a solid [color] bar carrying [title] once the header scrolls away.
class FadingTitleBar extends StatelessWidget implements PreferredSizeWidget {
  const FadingTitleBar({super.key, required this.progress, required this.title, required this.color, this.actions});
  final ValueListenable<double> progress;
  final String title;
  final Color color;
  final List<Widget>? actions;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  /// Feeds [progress] from a scroll view: 0 until [start] px, 1 after [span] more.
  static bool Function(ScrollNotification) tracker(ValueNotifier<double> progress, double start, {double span = 48}) =>
      (n) {
        if (n.depth == 0 && n.metrics.axis == Axis.vertical) {
          progress.value = ((n.metrics.pixels - start) / span).clamp(0.0, 1.0);
        }
        return false;
      };

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<double>(
    valueListenable: progress,
    builder: (context, t, _) => AppBar(
      backgroundColor: color.withValues(alpha: t),
      title: Opacity(
        opacity: t,
        child: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
        ),
      ),
      actions: actions,
    ),
  );
}

/// Grey placeholder rows shown while a track list loads.
class SkeletonRows extends StatelessWidget {
  const SkeletonRows({super.key, this.count = 8, this.art = false});
  final int count;
  final bool art;

  @override
  Widget build(BuildContext context) {
    Widget bar(double w, double h) => Container(
      width: w,
      height: h,
      decoration: BoxDecoration(color: SonarColors.surfaceElevated, borderRadius: BorderRadius.circular(4)),
    );
    return Column(
      children: [
        for (var i = 0; i < count; i++)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: SonarSpacing.gutter, vertical: 12),
            child: Row(
              children: [
                if (art) ...[
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: SonarColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                  const SizedBox(width: 14),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      bar(120.0 + (i * 37) % 90, 12),
                      const SizedBox(height: 8),
                      bar(70.0 + (i * 23) % 50, 10),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// "1 song", "3 songs": [n] and [one], made plural ([many], else an s)
/// unless there's one.
String countOf(int n, String one, [String? many]) => '$n ${n == 1 ? one : many ?? '${one}s'}';

/// A size for people: "512 KB", "3.4 MB", "1.25 GB". The space before the
/// unit doesn't break, so a unit never wraps onto a line of its own.
String formatBytes(int b) {
  const nbsp = '\u00A0';
  if (b < 1024) return '$b${nbsp}B';
  if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)}${nbsp}KB';
  if (b < 1024 * 1024 * 1024) return '${(b / 1024 / 1024).toStringAsFixed(1)}${nbsp}MB';
  return '${(b / 1024 / 1024 / 1024).toStringAsFixed(2)}${nbsp}GB';
}

void showSnack(BuildContext context, String message) => snackOn(ScaffoldMessenger.of(context), message);

/// A short message in place of the one showing. Takes the messenger rather
/// than a context, so it can be looked up before an await and still be used
/// after the page or sheet that asked has closed.
void snackOn(ScaffoldMessengerState messenger, String message, {Duration duration = const Duration(seconds: 2)}) =>
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message), duration: duration));
