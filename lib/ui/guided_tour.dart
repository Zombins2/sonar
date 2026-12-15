import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/platform.dart';
import '../core/router.dart';
import '../core/theme.dart';
import '../state/providers.dart';
import '../state/soulbeet_providers.dart';

/// Which version of the guided tour: the phone's tabs, the sidebar and
/// player bar of a wide window, or those on the TV.
enum TourLayout { phone, desktop, tv }

/// One stop of the tour: the button or area marked `TourTarget(target)`,
/// what it is, and the page to open first ([location]). With no [target],
/// or one that isn't on screen, the tip shows in the middle.
class TourStep {
  const TourStep(this.target, this.title, this.body, {this.location});
  final String? target;
  final String title;
  final String body;
  final String? location;
}

/// The stops for [layout]. Get music and Sonar Connect are add-ons on the
/// server, so they come only when this device has them, and Discover only
/// while it's on; Now Playing's stops need a song to show.
List<TourStep> tourSteps(
  TourLayout layout, {
  required bool getMusic,
  required bool connect,
  required bool playing,
  bool discover = false,
}) {
  discover = discover && getMusic;
  final tv = layout == TourLayout.tv;
  if (layout == TourLayout.phone) {
    return [
      const TourStep(
        'nav-home',
        'Home',
        'Mixes made from your listening that change through the day, plus Rediscover and Not played yet further down.',
        location: '/home',
      ),
      TourStep(
        'settings',
        'Settings',
        'Moving backgrounds, Autoplay, Even out volume${getMusic ? ', Discover' : ''} and more.',
        location: '/home',
      ),
      if (discover)
        const TourStep(
          'discover-shelf',
          'Discover',
          'Songs by artists like the ones you play, brought in to try. Keep what you like; the rest make room for new ones.',
          location: '/home',
        ),
      if (getMusic)
        const TourStep(
          'get-music',
          'Get music',
          "Add albums you don't have to your server: search for one and pick it.",
          location: '/search',
        )
      else
        const TourStep('nav-search', 'Search', 'Songs, albums and artists across your library.', location: '/search'),
      const TourStep(
        'nav-library',
        'Library',
        "Playlists, albums, artists and songs. Downloads holds what's saved for offline: use the download button "
            'on an album or playlist.',
        location: '/library',
      ),
      TourStep(
        null,
        'Song menu',
        'The three dots on any song: Start radio, Download, Add to playlist${connect ? ', Loop video' : ''}. '
            'Swipe a song right to queue it.',
      ),
      if (playing) ...[
        const TourStep(
          'mini-player',
          'Mini player',
          'Swipe sideways to skip. Tap it, or swipe up, for Now Playing.',
          location: '/library',
        ),
        const TourStep(
          'lyrics',
          'Lyrics',
          'Synced, with adlibs and backing vocals under the main line. Songs without lyrics get them from online.',
          location: '/now-playing',
        ),
        if (connect)
          const TourStep(
            'devices',
            'Devices',
            'Move playback to your PC or TV, or control them from here.',
            location: '/now-playing',
          ),
      ] else
        TourStep(
          null,
          'Now Playing',
          'Play a song, then tap the mini player for synced lyrics${connect ? ', devices' : ''} and the queue.',
        ),
    ];
  }
  return [
    const TourStep(
      'nav-home',
      'Home',
      'Mixes made from your listening that change through the day, plus Rediscover and Not played yet further down.',
      location: '/home',
    ),
    const TourStep('nav-search', 'Search', 'Songs, albums and artists across your library.'),
    const TourStep('nav-library', 'Library', 'Playlists, albums, artists and songs.'),
    if (getMusic)
      TourStep(
        'get-music',
        'Get music',
        discover
            ? "Add albums you don't have to your server."
            : "Add albums you don't have to your server. Discover, in Settings, brings in songs by similar artists.",
      ),
    if (discover)
      const TourStep(
        'discover',
        'Discover',
        'Songs by artists like the ones you play, brought in to try. Keep what you like; the rest make room for new ones.',
      ),
    if (!tv)
      TourStep(
        null,
        'Song menu',
        'Right-click any song: Start radio, Add to playlist${connect ? ', Loop video' : ''} and more.',
      ),
    const TourStep(
      'lyrics',
      'Lyrics',
      'Synced lyrics beside your library, with adlibs and backing vocals under the main line.',
    ),
    if (connect)
      TourStep(
        'devices',
        'Devices',
        tv
            ? 'Move playback to your phone or PC, or control this TV from them.'
            : 'Move playback to your phone or TV, or control them from here.',
      ),
    const TourStep(
      'now-playing',
      'Now Playing',
      'Full screen. With a moving background on, leave it while a song plays and the lyrics take over.',
    ),
    TourStep(
      'settings',
      'Settings',
      tv ? 'Moving backgrounds, Autoplay and more.' : 'Moving backgrounds, keyboard shortcuts, Autoplay and more.',
    ),
  ];
}

/// Which stop of the tour is showing (null: none). Moving to a stop opens
/// its page.
class GuidedTour extends Notifier<int?> {
  List<TourStep> steps = const [];

  @override
  int? build() => null;

  TourStep? get current => state == null ? null : steps[state!];

  void start(List<TourStep> steps) {
    if (steps.isEmpty) return;
    this.steps = steps;
    _show(0);
  }

  void next() {
    final i = state;
    if (i == null) return;
    if (i + 1 < steps.length) {
      _show(i + 1);
    } else {
      end();
    }
  }

  void back() {
    final i = state;
    if (i != null && i > 0) _show(i - 1);
  }

  /// Done or skipped: back Home, where the tour began.
  void end() {
    if (state == null) return;
    state = null;
    ref.read(routerProvider).go('/home');
  }

  void _show(int i) {
    final location = steps[i].location;
    final router = ref.read(routerProvider);
    if (location == '/now-playing') {
      // Opens over the tabs, as it does from the mini player, so they keep
      // their place.
      if (router.state.matchedLocation != location) router.push('/now-playing');
    } else if (location != null) {
      router.go(location);
    }
    state = i;
  }
}

final guidedTourProvider = NotifierProvider<GuidedTour, int?>(GuidedTour.new);

/// Starts the tour for this device, from what it has right now.
void startGuidedTour(WidgetRef ref, BuildContext context) {
  final layout = onTv
      ? TourLayout.tv
      : isWideLayout(context)
      ? TourLayout.desktop
      : TourLayout.phone;
  ref
      .read(guidedTourProvider.notifier)
      .start(
        tourSteps(
          layout,
          getMusic: ref.read(soulbeetAvailableProvider),
          connect: ref.read(connectLinkProvider) != null,
          playing: ref.read(mediaItemProvider).valueOrNull != null,
          discover: ref.read(discoverSettingsProvider).on,
        ),
      );
}

/// Marks a button or area the tour can point at.
class TourTarget extends StatefulWidget {
  const TourTarget(this.id, {super.key, required this.child});
  final String id;
  final Widget child;

  static final _all = <String, List<_TourTargetState>>{};

  /// Where [id] is on screen (the newest, if there are several), or null.
  static Rect? rectOf(String id) {
    for (final t in (_all[id] ?? const <_TourTargetState>[]).reversed) {
      if (!t.mounted) continue;
      final box = t.context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize || box.size.isEmpty) continue;
      return box.localToGlobal(Offset.zero) & box.size;
    }
    return null;
  }

  /// Scrolls [id] into view, if it's in a list.
  static Future<void> reveal(String id) async {
    final t = _all[id]?.lastOrNull;
    if (t != null && t.mounted) {
      await Scrollable.ensureVisible(t.context, alignment: 0.3, duration: SonarMotion.normal);
    }
  }

  @override
  State<TourTarget> createState() => _TourTargetState();
}

class _TourTargetState extends State<TourTarget> {
  @override
  void initState() {
    super.initState();
    TourTarget._all.putIfAbsent(widget.id, () => []).add(this);
  }

  @override
  void dispose() {
    TourTarget._all[widget.id]?.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Lays the tour over the whole app (MaterialApp.builder), above every page
/// and dialog.
class GuidedTourLayer extends ConsumerWidget {
  const GuidedTourLayer({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final at = ref.watch(guidedTourProvider);
    return Stack(
      children: [
        child,
        if (at != null) Positioned.fill(child: _TourOverlay(at: at)),
      ],
    );
  }
}

class _TourOverlay extends ConsumerStatefulWidget {
  const _TourOverlay({required this.at});
  final int at;

  @override
  ConsumerState<_TourOverlay> createState() => _TourOverlayState();
}

class _TourOverlayState extends ConsumerState<_TourOverlay> {
  /// The highlighted area, once found and still.
  Rect? _hole;

  /// The window before this one, for it to slide from.
  Rect? _lastHole;
  bool _ready = false;

  /// Each search for a target; an older one stops when a newer starts.
  int _search = 0;
  Size? _size;

  /// The keys go to the tour while it's open (see build). When it closes,
  /// they go back to wherever they were, as Flutter remembers that.
  final _next = FocusNode(debugLabel: 'tour next');

  @override
  void initState() {
    super.initState();
    _seek();
  }

  @override
  void didUpdateWidget(_TourOverlay old) {
    super.didUpdateWidget(old);
    if (old.at != widget.at) _seek();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A resized window moves everything.
    final size = MediaQuery.sizeOf(context);
    if (_size != null && size != _size) _seek();
    _size = size;
  }

  @override
  void dispose() {
    _next.dispose();
    super.dispose();
  }

  /// Finds the step's target after its page has opened: waits until it
  /// stops moving (pages slide in), or gives up and shows the tip mid-screen.
  void _seek() {
    final search = ++_search;
    final id = ref.read(guidedTourProvider.notifier).current?.target;
    // Called before a build (start, a new step, a resize), so no setState.
    _ready = id == null;
    if (id == null) {
      _hole = null;
      return;
    }
    var frames = 0;
    var revealed = false;
    var scrolling = false;
    Rect? last;
    void tick(Duration _) {
      if (!mounted || search != _search) return;
      final rect = TourTarget.rectOf(id);
      if (rect != null && !revealed) {
        // Scroll it into view first; it only counts as still once that's done.
        revealed = scrolling = true;
        TourTarget.reveal(id).whenComplete(() => scrolling = false);
      }
      if ((rect != null && rect == last && !scrolling) || ++frames > 90) {
        setState(() {
          _lastHole = _hole ?? _lastHole;
          _hole = rect;
          _ready = true;
        });
        return;
      }
      last = rect;
      SchedulerBinding.instance
        ..addPostFrameCallback(tick)
        ..scheduleFrame();
    }

    SchedulerBinding.instance
      ..addPostFrameCallback(tick)
      ..scheduleFrame();
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final tour = ref.read(guidedTourProvider.notifier);
    final key = e.logicalKey;
    if (key == LogicalKeyboardKey.arrowRight) {
      if (e is KeyDownEvent) tour.next();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (e is KeyDownEvent) tour.back();
      return KeyEventResult.handled;
    }
    // Esc on a PC, Back on the TV's remote.
    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack) {
      if (e is KeyDownEvent) tour.end();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final tour = ref.read(guidedTourProvider.notifier);
    final step = tour.steps[widget.at];
    final count = tour.steps.length;
    final last = widget.at == count - 1;
    final hole = _ready ? _hole : null;
    // Take the keys once the stop is showing, and again after a page opened
    // for it took them. Autofocus alone wouldn't take them from a button the
    // app already had in focus.
    if (_ready && !_next.hasFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_next.hasFocus) _next.requestFocus();
      });
    }
    final padding = MediaQuery.paddingOf(context);

    return FocusScope(
      autofocus: true,
      child: Focus(
        onKeyEvent: _onKey,
        child: Stack(
          children: [
            // The dark layer covers the screen, so it takes every tap and
            // scroll meant for the app underneath. The window slides from
            // stop to stop; the first one just appears.
            Positioned.fill(
              child: _lastHole == null
                  ? CustomPaint(painter: TourScrimPainter(hole))
                  : TweenAnimationBuilder<Rect?>(
                      tween: RectTween(end: hole ?? _lastHole),
                      duration: SonarMotion.normal,
                      curve: SonarMotion.curve,
                      builder: (_, rect, _) => CustomPaint(painter: TourScrimPainter(hole == null ? null : rect)),
                    ),
            ),
            CustomSingleChildLayout(
              delegate: _BubbleLayout(target: hole, padding: padding),
              child: AnimatedOpacity(
                opacity: _ready ? 1 : 0,
                duration: SonarMotion.fast,
                child: Material(
                  key: const ValueKey('tour-bubble'),
                  color: SonarColors.surfaceElevated,
                  elevation: 12,
                  borderRadius: BorderRadius.circular(SonarRadius.card),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 12, 10),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${widget.at + 1} of $count',
                          style: const TextStyle(color: SonarColors.textSecondary, fontSize: 13),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          step.title,
                          style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 6),
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: Text(
                            step.body,
                            style: const TextStyle(color: SonarColors.textSecondary, fontSize: 15, height: 1.4),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            if (!last)
                              TextButton(
                                key: const ValueKey('tour-skip'),
                                onPressed: tour.end,
                                child: const Text('Skip'),
                              ),
                            const Spacer(),
                            if (widget.at > 0)
                              TextButton(
                                key: const ValueKey('tour-back'),
                                onPressed: tour.back,
                                child: const Text('Back'),
                              ),
                            const SizedBox(width: 4),
                            FilledButton(
                              key: const ValueKey('tour-next'),
                              focusNode: _next,
                              style: FilledButton.styleFrom(
                                backgroundColor: SonarColors.accentDefault,
                                foregroundColor: Colors.black,
                                // The theme's buttons fill the width; this one sits in a row.
                                minimumSize: const Size(88, 44),
                                textStyle: const TextStyle(fontFamily: SonarFonts.family, fontWeight: FontWeight.w700),
                              ),
                              onPressed: tour.next,
                              child: Text(last ? 'Done' : 'Next'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Darkens the screen except a rounded window around [hole], ringed in the
/// accent colour.
class TourScrimPainter extends CustomPainter {
  const TourScrimPainter(this.hole);
  final Rect? hole;

  static RRect windowAround(Rect r) => RRect.fromRectAndRadius(r.inflate(6), const Radius.circular(14));

  @override
  void paint(Canvas canvas, Size size) {
    final screen = Path()..addRect(Offset.zero & size);
    final paint = Paint()..color = const Color(0xC0000000);
    final hole = this.hole;
    if (hole == null) {
      canvas.drawPath(screen, paint);
      return;
    }
    final window = windowAround(hole);
    canvas.drawPath(Path.combine(PathOperation.difference, screen, Path()..addRRect(window)), paint);
    canvas.drawRRect(
      window,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = SonarColors.accentDefault,
    );
  }

  @override
  bool shouldRepaint(TourScrimPainter old) => old.hole != hole;
}

/// Puts the bubble beside its target: to the right of something at the
/// left edge (the sidebar), else below it, or above when there's no room
/// (the tabs, the player bar). With no target, in the middle.
class _BubbleLayout extends SingleChildLayoutDelegate {
  _BubbleLayout({required this.target, required this.padding});
  final Rect? target;
  final EdgeInsets padding;

  static const _margin = 16.0;
  static const _gap = 18.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints c) =>
      BoxConstraints(maxWidth: math.min(380, c.maxWidth - 2 * _margin));

  @override
  Offset getPositionForChild(Size size, Size child) {
    final t = target;
    double clampX(double x) => x.clamp(_margin, math.max(_margin, size.width - child.width - _margin));
    double clampY(double y) => y.clamp(padding.top + _margin, math.max(_margin, size.height - child.height - _margin));
    if (t == null) return Offset(clampX((size.width - child.width) / 2), clampY((size.height - child.height) / 2));
    if (t.right < size.width * 0.3 && t.right + _gap + child.width < size.width - _margin) {
      return Offset(t.right + _gap, clampY(t.center.dy - child.height / 2));
    }
    final below = t.bottom + _gap;
    final y = below + child.height <= size.height - padding.bottom - _margin ? below : t.top - _gap - child.height;
    return Offset(clampX(t.center.dx - child.width / 2), clampY(y));
  }

  @override
  bool shouldRelayout(_BubbleLayout old) => old.target != target || old.padding != padding;
}
