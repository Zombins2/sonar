import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:just_audio/just_audio.dart';

import '../../audio/audio_handler.dart';
import '../../core/nav.dart';
import '../../core/platform.dart';
import '../../core/theme.dart';
import '../../state/providers.dart';
import '../guided_tour.dart';
import '../shell/mini_player.dart';
import '../widgets/common.dart';
import '../widgets/cover_art.dart';
import '../widgets/device_picker.dart';
import '../widgets/living_backdrop.dart';
import '../widgets/loop_backdrop.dart';
import '../widgets/scene_lyrics.dart';
import '../widgets/scenes.dart';
import '../widgets/song_menu.dart';
import '../widgets/track_swipe.dart';
import 'lean_back.dart';
import 'lyrics_sheet.dart';
import 'queue_screen.dart';
import 'tv_player_nav.dart';

/// Short format note for the player, e.g. "FLAC", "MP3 · 320 kbps", or the
/// transcoded rate when a quality cap is in force. Null when nothing is known.
String? qualityLabel({String? suffix, int? bitRate, int streamKbps = 0}) {
  if (streamKbps > 0) return 'MP3 · $streamKbps kbps';
  if (suffix == null || suffix.isEmpty) return null;
  final format = suffix.toUpperCase();
  const lossless = {'flac', 'alac', 'wav', 'aif', 'aiff', 'ape', 'wv', 'dsf'};
  if (lossless.contains(suffix.toLowerCase())) return '$format · Lossless';
  return bitRate == null || bitRate <= 0 ? format : '$format · $bitRate kbps';
}

class NowPlayingScreen extends ConsumerStatefulWidget {
  const NowPlayingScreen({super.key});

  @override
  ConsumerState<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends ConsumerState<NowPlayingScreen> {
  double _drag = 0;

  /// The remote's way around the wide layout on the TV (tv_player_nav.dart).
  late final _nav = TvPlayerNav(onSeekBy: _seekBy);

  @override
  void initState() {
    super.initState();
    // On the TV it opens with the highlight on Play.
    if (onTv) WidgetsBinding.instance.addPostFrameCallback((_) => mounted && _nav.focusPlay());
  }

  @override
  void dispose() {
    _nav.dispose();
    super.dispose();
  }

  void _seekBy(Duration by) {
    final now = ref.read(positionProvider).valueOrNull;
    if (now == null || now.duration <= Duration.zero) return;
    final to = now.position + by;
    ref.read(controlsProvider).seek(to.isNegative ? Duration.zero : (to > now.duration ? now.duration : to));
  }

  void _onDragEnd(DragEndDetails d) {
    if (_drag > 140 || (d.primaryVelocity ?? 0) > 700) {
      context.pop();
    } else {
      setState(() => _drag = 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = ref.watch(mediaItemProvider).valueOrNull;
    if (item == null) {
      // Queue was cleared while open (e.g. logout).
      return Scaffold(
        appBar: AppBar(leading: const CloseButton()),
        body: const EmptyState(icon: Icons.music_off_rounded, title: 'Nothing playing'),
      );
    }

    final coverArt = item.extras?['coverArt'] as String?;
    final glow = coverArt == null
        ? CoverColors.fallback.glow
        : (ref.watch(coverColorsProvider(coverArt)).valueOrNull ?? CoverColors.fallback).glow;
    final handler = ref.read(controlsProvider);
    final playing = ref.watch(playingProvider).valueOrNull ?? false;
    final size = MediaQuery.sizeOf(context);
    final artSize = (size.width - 48).clamp(200.0, size.height * 0.42);
    // A moving scene, when the setting has one, else the cover's glow.
    final scene = sceneFor(ref.watch(sceneSettingProvider), item.id);
    Widget sceneOrGlow(Widget child) => scene == null
        ? LivingBackdrop(colors: glow, playing: playing, child: child)
        : SceneBackdrop(style: scene, colors: glow, playing: playing, child: child);
    // A loop the owner added comes first; the scene or glow shows until it
    // plays, or if it can't.
    final loop = ref.watch(currentLoopProvider);
    Widget backdrop({required Widget child}) =>
        loop == null ? sceneOrGlow(child) : LoopBackdrop(url: loop.$2, fallback: sceneOrGlow, child: child);
    // Lean-back hands the screen to the loop or scene.
    final immersive = loop != null || scene != null;

    if (isWideLayout(context)) {
      // The TV and PC monitors: lean-back while playing (lean_back.dart).
      // The TV's remote moves by the nav, around lean-back so lean-back
      // still sees every key first.
      final page = LeanBack(
        active: playing,
        onWake: onTv ? _nav.focusPlay : null,
        builder: (context, lean) => Scaffold(
          backgroundColor: SonarColors.background,
          body: backdrop(
            child: Stack(
              fit: StackFit.expand,
              children: [
                // With a scene, a light dark wash while lean, so the dimmer
                // lyric lines stay readable over a bright blob or band. All
                // of the window, the strip at the top included.
                if (loop == null && scene != null)
                  AnimatedOpacity(
                    opacity: lean ? 1 : 0,
                    duration: leanBackFade,
                    child: const ColoredBox(key: ValueKey('np-scene-wash'), color: Color(0x33000000)),
                  ),
                SafeArea(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      // With a scene, lean-back hands the screen to the lyrics
                      // (_SceneLean). The usual layout stays underneath, so the
                      // remote's highlight is still there on waking.
                      IgnorePointer(
                        ignoring: lean && immersive,
                        child: AnimatedOpacity(
                          key: const ValueKey('np-layout'),
                          opacity: lean && immersive ? 0 : 1,
                          duration: leanBackFade,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(32, 12, 32, 24),
                            child: Column(
                              children: [
                                FoldAway(
                                  open: !lean,
                                  child: _TopBar(item: item),
                                ),
                                Expanded(
                                  child: _WideBody(item: item, coverArt: coverArt, playing: playing, lean: lean),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (loop != null)
                        IgnorePointer(
                          child: AnimatedOpacity(
                            key: const ValueKey('np-loop-lean'),
                            opacity: lean ? 1 : 0,
                            duration: leanBackFade,
                            child: _LoopLean(item: item, coverArt: coverArt),
                          ),
                        )
                      else if (scene != null)
                        IgnorePointer(
                          child: AnimatedOpacity(
                            key: const ValueKey('np-scene-lean'),
                            opacity: lean ? 1 : 0,
                            duration: leanBackFade,
                            child: _SceneLean(item: item, coverArt: coverArt, scene: scene, glow: glow),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      return onTv ? _nav.scope(page) : page;
    }

    return GestureDetector(
      onVerticalDragUpdate: (d) => setState(() => _drag = (_drag + d.delta.dy).clamp(0, double.infinity)),
      onVerticalDragEnd: _onDragEnd,
      child: AnimatedContainer(
        duration: _drag == 0 ? SonarMotion.fast : Duration.zero,
        curve: SonarMotion.curve,
        transform: Matrix4.translationValues(0, _drag, 0),
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: backdrop(
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  children: [
                    _TopBar(item: item),
                    const Spacer(),
                    // Swipe the art to change track; it eases back a little while paused.
                    TrackSwipe(
                      onNext: handler.skipToNext,
                      onPrevious: handler.skipToPreviousTrack,
                      child: Center(
                        child: AnimatedScale(
                          scale: playing ? 1 : 0.86,
                          duration: const Duration(milliseconds: 450),
                          curve: playing ? Curves.easeOutBack : Curves.easeOutCubic,
                          child: CoverArt(
                            coverArt: coverArt,
                            size: artSize,
                            heroTag: nowPlayingHeroTag,
                            flight: nowPlayingFlight,
                            shadow: true,
                          ),
                        ),
                      ),
                    ),
                    const Spacer(),
                    _TitleRow(item: item),
                    const SizedBox(height: 12),
                    const _Scrubber(),
                    const SizedBox(height: 4),
                    const _Controls(),
                    const Center(child: PlayingOnLine()),
                    const SizedBox(height: 12),
                    _BottomRow(songId: item.id),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Wide windows: the cover and controls, with lyrics or what's up next
/// beside them. Lean-back, the side keeps only the lyrics (larger, on the
/// backdrop itself); with no lyrics showing it folds away and the cover
/// moves to the middle.
class _WideBody extends ConsumerStatefulWidget {
  const _WideBody({required this.item, required this.coverArt, required this.playing, required this.lean});
  final MediaItem item;
  final String? coverArt;
  final bool playing;
  final bool lean;

  @override
  ConsumerState<_WideBody> createState() => _WideBodyState();
}

class _WideBodyState extends ConsumerState<_WideBody> {
  /// Null follows the song: lyrics if it has any, otherwise the queue.
  bool? _showLyrics;

  @override
  Widget build(BuildContext context) {
    final hasLyrics = ref.watch(currentLyricsProvider).valueOrNull != null;
    final lyrics = (_showLyrics ?? hasLyrics) && hasLyrics;
    final sideShown = !widget.lean || lyrics;
    // The TV has the switch under the buttons (Down from them reaches it);
    // elsewhere it heads the side.
    final tabs = _SideTabs(lyrics: lyrics, hasLyrics: hasLyrics, onPick: (l) => setState(() => _showLyrics = l));
    final tvTabs = TvPlayerNav.maybeOf(context) != null;
    return LayoutBuilder(
      builder: (context, c) {
        const gap = 40.0;
        final sideWidth = (c.maxWidth - gap) * 4 / 9;
        return TweenAnimationBuilder<double>(
          tween: Tween(end: sideShown ? 1 : 0),
          duration: leanBackFade,
          curve: Curves.easeInOutCubic,
          builder: (context, f, _) => Row(
            children: [
              Expanded(
                child: _WideCoverAndControls(
                  item: widget.item,
                  coverArt: widget.coverArt,
                  playing: widget.playing,
                  lean: widget.lean,
                  tabs: tvTabs ? tabs : null,
                ),
              ),
              SizedBox(width: gap * f),
              // Kept in the tree while folded, so focus inside it survives.
              SizedBox(
                key: const ValueKey('np-side'),
                width: sideWidth * f,
                child: ClipRect(
                  child: OverflowBox(
                    alignment: Alignment.centerLeft,
                    minWidth: sideWidth,
                    maxWidth: sideWidth,
                    child: Opacity(
                      opacity: f,
                      child: _WideSide(lyrics: lyrics, lean: widget.lean, tabs: tvTabs ? null : tabs),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Wide windows: the cover as large as fits, the controls under it (lean-
/// back: larger still, with only the title under it).
class _WideCoverAndControls extends StatelessWidget {
  const _WideCoverAndControls({
    required this.item,
    required this.coverArt,
    required this.playing,
    required this.lean,
    this.tabs,
  });
  final MediaItem item;
  final String? coverArt;
  final bool playing;
  final bool lean;

  /// The Lyrics / Up next switch, under the buttons (the TV).
  final Widget? tabs;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) => TweenAnimationBuilder<double>(
      tween: Tween(end: lean ? 1 : 0),
      duration: leanBackFade,
      curve: Curves.easeInOutCubic,
      builder: (context, t, _) {
        // Room under the art for the title, seek bar and buttons (about
        // 220 px), or lean-back for the title only. The sleep timer sits in
        // the top bar here. The TV's switch under the buttons needs 60 more.
        final room = tabs == null ? 230 : 290;
        final reserved = room - (room - 100) * t;
        final cap = 620 + 280 * t;
        final art = (c.maxHeight - reserved).clamp(200.0, (c.maxWidth * 0.9).clamp(200.0, cap));
        return Center(
          child: SizedBox(
            key: const ValueKey('np-art'),
            // The TV's six buttons (the heart joins them) need 340 across,
            // even when the cover is smaller.
            width: tabs == null || art >= 340 ? art : 340,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedScale(
                  scale: playing ? 1 : 0.92,
                  duration: const Duration(milliseconds: 450),
                  curve: playing ? Curves.easeOutBack : Curves.easeOutCubic,
                  child: CoverArt(
                    coverArt: coverArt,
                    size: art,
                    heroTag: nowPlayingHeroTag,
                    flight: nowPlayingFlight,
                    shadow: true,
                  ),
                ),
                SizedBox(height: 28 - 8 * t),
                _TitleRow(item: item, lean: lean),
                FoldAway(
                  key: const ValueKey('np-controls'),
                  open: !lean,
                  child: Column(
                    children: [
                      const SizedBox(height: 12),
                      const _Scrubber(),
                      const SizedBox(height: 4),
                      const _Controls(),
                      const SizedBox(height: 8),
                      const PlayingOnLine(),
                      if (tabs case final tabs?) ...[
                        const SizedBox(height: 12),
                        TvPlayerNav.row(context, TvRow.tabs, tabs),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

/// Wide windows: lyrics (when the song has them) or what's up next, beside the cover.
class _WideSide extends StatelessWidget {
  const _WideSide({required this.lyrics, required this.lean, this.tabs});
  final bool lyrics;
  final bool lean;

  /// The Lyrics / Up next switch, heading the side (not on the TV).
  final Widget? tabs;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (tabs case final tabs?)
          FoldAway(
            open: !lean,
            child: Padding(padding: const EdgeInsets.only(bottom: 12), child: tabs),
          ),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(SonarRadius.card),
            child: AnimatedContainer(
              duration: leanBackFade,
              // Lean-back, the lyrics sit on the backdrop itself.
              color: lean ? const Color(0x00000000) : const Color(0x33000000),
              child: lyrics
                  ? _EdgeFade(
                      on: lean,
                      child: LyricsPanel(key: const ValueKey('np-lyrics'), showTitle: false, lineSize: lean ? 32 : 24),
                    )
                  : TvPlayerNav.queue(context, const QueueList()),
            ),
          ),
        ),
      ],
    ),
  );
}

/// Lyrics or what's up next, beside the cover.
class _SideTabs extends StatelessWidget {
  const _SideTabs({required this.lyrics, required this.hasLyrics, required this.onPick});
  final bool lyrics;
  final bool hasLyrics;
  final ValueChanged<bool> onPick;

  @override
  Widget build(BuildContext context) => SegmentedButton<bool>(
    showSelectedIcon: false,
    segments: [
      ButtonSegment(value: true, label: const Text('Lyrics'), enabled: hasLyrics),
      const ButtonSegment(value: false, label: Text('Up next')),
    ],
    selected: {lyrics},
    onSelectionChanged: (s) => onPick(s.first),
  );
}

/// Lean-back over a loop: the video has the screen, with the song's name in
/// the corner (lyrics stay off a loop, like a music video).
class _LoopLean extends StatelessWidget {
  const _LoopLean({required this.item, required this.coverArt});
  final MediaItem item;
  final String? coverArt;

  @override
  Widget build(BuildContext context) {
    const shadow = [Shadow(color: Color(0xAA000000), blurRadius: 18)];
    return Padding(
      padding: const EdgeInsets.fromLTRB(48, 32, 48, 32),
      child: Align(
        alignment: Alignment.bottomLeft,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CoverArt(coverArt: coverArt, size: 64, radius: 8),
            const SizedBox(width: 16),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: SonarFonts.family,
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                      color: SonarColors.textPrimary,
                      shadows: shadow,
                    ),
                  ),
                  Text(
                    item.artist ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: SonarFonts.family,
                      fontSize: 18,
                      color: Color(0xDDFFFFFF),
                      shadows: shadow,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Lean-back over a scene: the lyrics large in the middle, or with none the
/// title and artist; a small cover and the song's name in the corner.
class _SceneLean extends ConsumerWidget {
  const _SceneLean({required this.item, required this.coverArt, required this.scene, required this.glow});
  final MediaItem item;
  final String? coverArt;
  final SceneStyle scene;
  final List<Color> glow;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasLyrics = ref.watch(currentLyricsProvider).valueOrNull != null;
    const shadow = [Shadow(color: Color(0x99000000), blurRadius: 18)];
    return SizedBox.expand(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(48, 32, 48, 32),
        child: Column(
          children: [
            Expanded(
              child: hasLyrics
                  ? FractionallySizedBox(
                      widthFactor: 0.8,
                      child: _EdgeFade(
                        on: true,
                        child: DefaultTextStyle.merge(
                          style: const TextStyle(shadows: shadow),
                          child: SceneLyrics(
                            key: const ValueKey('np-scene-lyrics'),
                            style: scene,
                            palette: ScenePalette.from(glow),
                          ),
                        ),
                      ),
                    )
                  : Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            item.title,
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontFamily: SonarFonts.family,
                              fontSize: 52,
                              fontWeight: FontWeight.w800,
                              color: SonarColors.textPrimary,
                              shadows: shadow,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            item.artist ?? '',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontFamily: SonarFonts.family,
                              fontSize: 26,
                              color: Color(0xDDFFFFFF),
                              shadows: shadow,
                            ),
                          ),
                        ],
                      ),
                    ),
            ),
            if (hasLyrics)
              Row(
                children: [
                  CoverArt(coverArt: coverArt, size: 56, radius: 6),
                  const SizedBox(width: 16),
                  Flexible(
                    child: Text(
                      '${item.title}  ·  ${item.artist ?? ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: SonarFonts.family,
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: Color(0xDDFFFFFF),
                        shadows: shadow,
                      ),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// Lean-back, the lyrics fade out at the top and bottom instead of being cut
/// off by an edge that's no longer drawn. Always in the tree (only its
/// strength changes), so the lyrics keep their scroll position.
class _EdgeFade extends StatelessWidget {
  const _EdgeFade({required this.on, required this.child});
  final bool on;
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(end: on ? 1 : 0),
    duration: leanBackFade,
    child: child,
    builder: (_, t, child) => ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (rect) => LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color.fromRGBO(255, 255, 255, 1 - t),
          const Color(0xFFFFFFFF),
          const Color(0xFFFFFFFF),
          Color.fromRGBO(255, 255, 255, 1 - t),
        ],
        stops: const [0, 0.1, 0.8, 1],
      ).createShader(rect),
      child: child,
    ),
  );
}

class _TopBar extends ConsumerWidget {
  const _TopBar({required this.item});
  final MediaItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final song = ref.read(controlsProvider).currentSong;
    final source = ref.watch(playbackSourceProvider).valueOrNull;
    final albumId = item.extras?['albumId'] as String?;
    // Queues started from search or the song list have no source: fall back to the track's album.
    final label = source?.label ?? 'PLAYING FROM ALBUM';
    final name = source?.title ?? item.album ?? '';
    final path = source?.path ?? (albumId == null ? null : 'album/$albumId');
    final router = GoRouter.of(context);
    // Wide: the title stays centred whichever buttons are on the right
    // (devices, sleep timer, menu); the left holds the close arrow.
    final remote = ref.watch(remotePlayerProvider) != null;
    final rightButtons = 1 + (ref.watch(connectLinkProvider) != null ? 1 : 0) + (remote ? 0 : 1);
    return TvPlayerNav.row(
      context,
      TvRow.top,
      Row(
        children: [
          IconButton(
            tooltip: 'Close',
            icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 32),
            onPressed: () => context.pop(),
          ),
          if (isWideLayout(context)) SizedBox(width: 48.0 * (rightButtons - 1)),
          Expanded(
            child: Tappable(
              radius: 4,
              behavior: HitTestBehavior.opaque,
              onTap: path == null ? null : () => openInShell(router, (b) => '/$b/$path'),
              child: Column(
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      fontSize: 11,
                      letterSpacing: 1.2,
                      color: Color(0xCCFFFFFF),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: SonarColors.textPrimary, fontWeight: FontWeight.w700, fontSize: 14),
                  ),
                ],
              ),
            ),
          ),
          if (isWideLayout(context)) ...[const DeviceButton(), const _SleepButton()],
          IconButton(
            tooltip: 'More',
            icon: const Icon(Icons.more_vert_rounded),
            onPressed: song == null ? null : () => showSongMenu(context, song),
          ),
        ],
      ),
    );
  }
}

class _TitleRow extends ConsumerWidget {
  const _TitleRow({required this.item, this.lean = false});
  final MediaItem item;
  final bool lean;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final artistId = item.extras?['artistId'] as String?;
    final router = GoRouter.of(context);
    // The TV's remote: the heart sits with the buttons instead, and the
    // artist link (also in the song menu) is no stop of its own.
    final tv = TvPlayerNav.maybeOf(context) != null;
    final artist = Tappable(
      radius: 4,
      onTap: artistId == null ? null : () => openInShell(router, (b) => '/$b/artist/$artistId'),
      child: Text(
        item.artist ?? '',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 16, color: Color(0xCCFFFFFF)),
      ),
    );
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(fontSize: 22),
              ),
              const SizedBox(height: 2),
              tv ? ExcludeFocus(child: artist) : artist,
            ],
          ),
        ),
        // A control: lean-back, it fades with the others.
        if (!tv)
          IgnorePointer(
            ignoring: lean,
            child: AnimatedOpacity(
              key: const ValueKey('np-favorite'),
              opacity: lean ? 0 : 1,
              duration: leanBackFade,
              child: _FavoriteButton(songId: item.id),
            ),
          ),
      ],
    );
  }
}

class _FavoriteButton extends ConsumerWidget {
  const _FavoriteButton({required this.songId});
  final String songId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final starred = ref.watch(starredProvider).valueOrNull?.contains(songId) ?? false;
    return IconButton(
      iconSize: 28,
      tooltip: starred ? 'Remove from favorites' : 'Add to favorites',
      icon: AnimatedSwitcher(
        duration: SonarMotion.fast,
        transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
        child: Icon(
          starred ? Icons.favorite_rounded : Icons.favorite_border_rounded,
          key: ValueKey(starred),
          color: starred ? SonarColors.accentDefault : SonarColors.textPrimary,
        ),
      ),
      onPressed: () async {
        try {
          await ref.read(starredProvider.notifier).toggleSong(songId);
        } catch (e) {
          if (context.mounted) showSnack(context, errorText(e));
        }
      },
    );
  }
}

class _Scrubber extends ConsumerStatefulWidget {
  const _Scrubber();

  @override
  ConsumerState<_Scrubber> createState() => _ScrubberState();
}

class _ScrubberState extends ConsumerState<_Scrubber> {
  double? _dragValue;

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(positionProvider).valueOrNull ?? const PositionData(Duration.zero, Duration.zero);
    final total = data.duration.inMilliseconds.toDouble();
    final value = (_dragValue ?? data.position.inMilliseconds.toDouble()).clamp(0.0, total <= 0 ? 1.0 : total);
    final shown = Duration(milliseconds: value.round());
    final remaining = data.duration - shown;
    const style = TextStyle(fontSize: 12, color: Color(0xB3FFFFFF), fontFeatures: [FontFeature.tabularFigures()]);

    return Column(
      children: [
        SliderTheme(
          data: SliderTheme.of(
            context,
          ).copyWith(trackShape: const RoundedRectSliderTrackShape(), padding: EdgeInsets.zero),
          child: TvPlayerNav.seek(
            context,
            ArrowsLeaveSlider(
              child: Slider(
                value: value,
                max: total <= 0 ? 1 : total,
                onChanged: total <= 0 ? null : (v) => setState(() => _dragValue = v),
                onChangeEnd: (v) {
                  ref.read(controlsProvider).seek(Duration(milliseconds: v.round()));
                  setState(() => _dragValue = null);
                },
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Text(formatDuration(shown), style: style),
            const Expanded(child: Center(child: _QualityBadge())),
            Text('-${formatDuration(remaining.isNegative ? Duration.zero : remaining)}', style: style),
          ],
        ),
      ],
    );
  }
}

/// Small pill with the track's format; a tick when it plays from the phone.
class _QualityBadge extends ConsumerWidget {
  const _QualityBadge();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final item = ref.watch(mediaItemProvider).valueOrNull;
    final extras = item?.extras ?? const {};
    final label = qualityLabel(
      suffix: extras['suffix'] as String?,
      bitRate: extras['bitRate'] as int?,
      streamKbps: (extras['streamKbps'] as int?) ?? 0,
    );
    final downloaded = item != null && ref.watch(downloadManagerProvider.select((m) => m.isDownloaded(item.id)));
    if (label == null) return const SizedBox.shrink();
    return AnimatedSwitcher(
      duration: SonarMotion.fast,
      child: Container(
        key: ValueKey('$label$downloaded'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          border: Border.all(color: const Color(0x55FFFFFF)),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (downloaded) ...[
              const Icon(Icons.download_done_rounded, size: 12, color: Color(0xCCFFFFFF)),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: const TextStyle(
                fontSize: 10.5,
                letterSpacing: 0.6,
                fontWeight: FontWeight.w700,
                color: Color(0xCCFFFFFF),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Controls extends ConsumerWidget {
  const _Controls();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final handler = ref.read(controlsProvider);
    final playing = ref.watch(playingProvider).valueOrNull ?? false;
    final state = ref.watch(playbackStateProvider).valueOrNull;
    final shuffled = state?.shuffleMode == AudioServiceShuffleMode.all;
    final loop = ref.watch(loopModeProvider).valueOrNull ?? LoopMode.off;
    final buffering =
        state?.processingState == AudioProcessingState.loading ||
        state?.processingState == AudioProcessingState.buffering;

    Color toggle(bool on) => on ? SonarColors.accentDefault : SonarColors.textPrimary;
    // The TV: the heart joins the buttons, so the remote reaches it in line.
    final heartFor = TvPlayerNav.maybeOf(context) == null ? null : ref.watch(mediaItemProvider).valueOrNull?.id;

    return TvPlayerNav.row(
      context,
      TvRow.controls,
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          IconButton(
            tooltip: 'Shuffle',
            icon: Icon(Icons.shuffle_rounded, color: toggle(shuffled)),
            onPressed: handler.toggleShuffle,
          ),
          IconButton(
            tooltip: 'Previous',
            iconSize: 40,
            icon: const Icon(Icons.skip_previous_rounded),
            onPressed: handler.skipToPrevious,
          ),
          SizedBox.square(
            dimension: 72,
            child: Stack(
              alignment: Alignment.center,
              children: [
                TvPlayerNav.play(
                  context,
                  PlayButton(
                    color: SonarColors.textPrimary,
                    size: 68,
                    playing: playing,
                    onPressed: playing ? handler.pause : handler.play,
                  ),
                ),
                if (buffering && playing)
                  const SizedBox.square(
                    dimension: 72,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Color(0x88FFFFFF)),
                  ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Next',
            iconSize: 40,
            icon: const Icon(Icons.skip_next_rounded),
            onPressed: handler.skipToNext,
          ),
          IconButton(
            tooltip: switch (loop) {
              LoopMode.off => 'Repeat off',
              LoopMode.all => 'Repeat all',
              LoopMode.one => 'Repeat one',
            },
            icon: Icon(
              loop == LoopMode.one ? Icons.repeat_one_rounded : Icons.repeat_rounded,
              color: toggle(loop != LoopMode.off),
            ),
            onPressed: handler.cycleRepeat,
          ),
          if (heartFor case final id?) _FavoriteButton(songId: id),
        ],
      ),
    );
  }
}

class _BottomRow extends ConsumerWidget {
  const _BottomRow({required this.songId});
  final String songId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lyrics = ref.watch(currentLyricsProvider).valueOrNull;
    return Row(
      children: [
        TourTarget(
          'lyrics',
          child: AnimatedOpacity(
            opacity: lyrics == null ? 0 : 1,
            duration: SonarMotion.fast,
            child: IconButton(
              tooltip: lyrics?.synced == true ? 'Lyrics (synced)' : 'Lyrics',
              icon: Icon(lyrics?.synced == true ? Icons.lyrics_rounded : Icons.lyrics_outlined),
              onPressed: lyrics == null ? null : () => showLyrics(context),
            ),
          ),
        ),
        const Spacer(),
        const _SleepButton(),
        const Spacer(),
        const TourTarget('devices', child: DeviceButton(size: 24)),
        IconButton(tooltip: 'Queue', icon: const Icon(Icons.queue_music_rounded), onPressed: context.openQueue),
      ],
    );
  }
}

/// Moon button: shows the time left once a sleep timer is set.
class _SleepButton extends ConsumerStatefulWidget {
  const _SleepButton();

  @override
  ConsumerState<_SleepButton> createState() => _SleepButtonState();
}

class _SleepButtonState extends ConsumerState<_SleepButton> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (ref.read(audioHandlerProvider).sleep.value?.endsAt != null) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // It would stop this device, not the one being controlled.
    if (ref.watch(remotePlayerProvider) != null) return const SizedBox.shrink();
    final handler = ref.read(audioHandlerProvider);
    return ValueListenableBuilder<SleepTimer?>(
      valueListenable: handler.sleep,
      builder: (context, timer, _) {
        final String? label;
        if (timer == null) {
          label = null;
        } else if (timer.endOfTrack) {
          label = 'End of song';
        } else {
          final left = timer.endsAt!.difference(DateTime.now());
          label = formatDuration(left.isNegative ? Duration.zero : left);
        }
        final active = timer != null;
        return TextButton.icon(
          onPressed: () => _showSleepSheet(context, handler),
          style: TextButton.styleFrom(foregroundColor: active ? SonarColors.accentDefault : SonarColors.textPrimary),
          icon: Icon(active ? Icons.bedtime_rounded : Icons.bedtime_outlined, size: 22),
          label: Text(label ?? '', style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
        );
      },
    );
  }
}

Future<void> _showSleepSheet(BuildContext context, SonarAudioHandler handler) => showModalBottomSheet<void>(
  context: context,
  useRootNavigator: true,
  builder: (sheet) {
    void pick(VoidCallback action, String message) {
      action();
      Navigator.of(sheet).pop();
      showSnack(context, message);
    }

    Widget option(String label, Duration d) => ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 24),
      title: Text(label),
      onTap: () => pick(() => handler.setSleepTimer(d), 'Sleep timer set for $label'),
    );

    return SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text('Sleep timer', style: Theme.of(sheet).textTheme.titleLarge),
            ),
            option('5 minutes', const Duration(minutes: 5)),
            option('15 minutes', const Duration(minutes: 15)),
            option('30 minutes', const Duration(minutes: 30)),
            option('45 minutes', const Duration(minutes: 45)),
            option('1 hour', const Duration(hours: 1)),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: const Text('End of this song'),
              onTap: () => pick(handler.sleepAtEndOfTrack, 'Stopping after this song'),
            ),
            if (handler.sleep.value != null)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                leading: const Icon(Icons.close_rounded),
                title: const Text('Turn off timer'),
                onTap: () => pick(() => handler.setSleepTimer(null), 'Sleep timer off'),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  },
);
