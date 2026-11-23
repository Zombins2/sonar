// Loops on screen: the backdrop that plays them, Now Playing using it, and
// the sheet for adding and removing them.
import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/connect/connect_client.dart';
import 'package:sonar/connect/connect_link.dart';
import 'package:sonar/connect/loops.dart';
import 'package:sonar/core/platform.dart';
import 'package:sonar/core/scene_style.dart';
import 'package:sonar/data/subsonic/models.dart';
import 'package:sonar/state/providers.dart';
import 'package:sonar/ui/screens/lean_back.dart';
import 'package:sonar/ui/widgets/loop_backdrop.dart';
import 'package:sonar/ui/widgets/loop_sheet.dart';
import 'package:sonar/ui/widgets/song_menu.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'visual/harness.dart';

/// A video player that opens instantly (or fails to, when [fail] is set).
class _FakeVideo extends VideoPlayerPlatform {
  bool fail = false;
  final opened = <String>[];
  final looping = <int, bool>{};
  final volume = <int, double>{};
  final playing = <int>{};
  final _events = <int, StreamController<VideoEvent>>{};
  var _next = 0;

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _next++;
    opened.add(options.dataSource.uri ?? '');
    _events[id] = StreamController<VideoEvent>();
    scheduleMicrotask(() {
      if (fail) {
        _events[id]!.addError(PlatformException(code: 'nope', message: 'no video here'));
      } else {
        _events[id]!.add(
          VideoEvent(eventType: VideoEventType.initialized, duration: const Duration(seconds: 6), size: const Size(1920, 1080)),
        );
      }
    });
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _events[playerId]!.stream;
  @override
  Future<void> setLooping(int playerId, bool looping) async => this.looping[playerId] = looping;
  @override
  Future<void> setVolume(int playerId, double volume) async => this.volume[playerId] = volume;
  @override
  Future<void> play(int playerId) async => playing.add(playerId);
  @override
  Future<void> pause(int playerId) async => playing.remove(playerId);
  @override
  Future<void> seekTo(int playerId, Duration position) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;
  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
  @override
  Future<void> dispose(int playerId) async {
    // Not awaited: closing waits for a listener that has already gone.
    unawaited(_events.remove(playerId)?.close());
  }
  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const ColoredBox(color: Color(0xFF123456));
}

final _url = Uri.parse('http://server:4534/visuals/abc.mp4?session=one');

void main() {
  late _FakeVideo video;
  setUp(() {
    video = _FakeVideo();
    VideoPlayerPlatform.instance = video;
  });

  group('the loop backdrop', () {
    Future<void> pump(WidgetTester tester, Uri url) => tester.pumpWidget(
      MaterialApp(
        home: LoopBackdrop(
          url: url,
          fallback: (child) => Stack(children: [const Text('fallback'), child]),
          child: const Text('on top'),
        ),
      ),
    );

    testWidgets('plays the loop muted and on repeat, under what is on top', (tester) async {
      await pump(tester, _url);
      expect(find.text('fallback'), findsOneWidget, reason: 'the usual background until it plays');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('loop-video')), findsOneWidget);
      expect(find.text('fallback'), findsNothing);
      expect(find.text('on top'), findsOneWidget);
      expect(video.looping.values.single, isTrue);
      expect(video.volume.values.single, 0);
      expect(video.playing, isNotEmpty);
    });

    testWidgets("keeps the usual background if the loop can't play", (tester) async {
      video.fail = true;
      await pump(tester, _url);
      await tester.pumpAndSettle();
      expect(find.text('fallback'), findsOneWidget);
      expect(find.byKey(const ValueKey('loop-video')), findsNothing);
    });

    testWidgets('a new session for the same loop does not start it over; a new loop does', (tester) async {
      await pump(tester, _url);
      await tester.pumpAndSettle();
      await pump(tester, _url.replace(queryParameters: {'session': 'two'}));
      await tester.pumpAndSettle();
      expect(video.opened, hasLength(1));
      await pump(tester, Uri.parse('http://server:4534/visuals/other.mp4?session=two'));
      await tester.pumpAndSettle();
      expect(video.opened, hasLength(2));
    });
  });

  group('Now Playing on the TV with a loop', () {
    testWidgets('plays it, and lean-back hands it the screen', (tester) async {
      debugTvOverride = true;
      addTearDown(() => debugTvOverride = null);
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const loop = Loop(id: 'abc', kind: LoopKind.album, target: 'al1');
      final h = await pumpSonar(
        tester,
        size: const Size(1920, 1080),
        devicePixelRatio: 1.6,
        padding: FakeViewPadding.zero,
        extra: (_) => [currentLoopProvider.overrideWithValue((loop, _url))],
      );
      // No moving background, so it's the loop that takes the screen.
      final c = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
      await tester.runAsync(() => c.read(sceneSettingProvider.notifier).set(sceneOff));
      h.router.go('/home');
      await h.settle(4);
      h.router.push('/now-playing');
      await h.settle(4);
      expect(find.byType(LoopBackdrop), findsOneWidget);
      expect(video.opened.single, _url.toString());
      double opacity(String key) => tester.widget<AnimatedOpacity>(find.byKey(ValueKey(key))).opacity;
      expect(opacity('np-loop-lean'), 0);
      await tester.pump(leanBackIdle + const Duration(milliseconds: 100));
      await tester.pump(leanBackFade + const Duration(milliseconds: 100));
      expect(opacity('np-layout'), 0, reason: 'the cover and controls step aside');
      expect(opacity('np-loop-lean'), 1, reason: "the song's name in the corner");
      expect(find.byKey(const ValueKey('np-scene-lean')), findsNothing, reason: 'no lyrics over a loop');
      await h.close();
      debugTvOverride = null;
      debugDefaultTargetPlatformOverride = null;
    });
  });

  test("the playing song's own loop, else its album's, else its artist's", () async {
    MediaItem item(String id, {String? album, String? artist}) =>
        MediaItem(id: id, title: id, extras: {'albumId': album, 'artistId': artist});
    final playing = StreamController<MediaItem?>.broadcast();
    final c = ProviderContainer(
      overrides: [
        mediaItemProvider.overrideWith((_) => playing.stream),
        loopsProvider.overrideWith(
          () => _FakeLoops(const [
            Loop(id: 'by-album', kind: LoopKind.album, target: 'al1'),
            Loop(id: 'by-artist', kind: LoopKind.artist, target: 'ar1'),
          ]),
        ),
      ],
    );
    addTearDown(c.dispose);
    c.listen(playingLoopProvider, (_, _) {});
    await c.read(loopsProvider.future);
    Future<String?> now(MediaItem i) async {
      playing.add(i);
      await Future<void>.delayed(Duration.zero);
      return c.read(playingLoopProvider)?.id;
    }

    expect(await now(item('s1', album: 'al1', artist: 'ar1')), 'by-album');
    expect(await now(item('s2', album: 'al9', artist: 'ar1')), 'by-artist');
    expect(await now(item('s3', album: 'al9', artist: 'ar9')), isNull);
    await playing.close();
  });

  group('the song menu', () {
    Future<void> open(WidgetTester tester, {required bool tv}) async {
      debugTvOverride = tv;
      addTearDown(() => debugTvOverride = null);
      final h = await pumpSonar(
        tester,
        extra: (handler) => [
          connectLinkProvider.overrideWithValue(
            ConnectLink(
              handler: handler,
              client: ConnectClient(
                base: Uri.parse('http://127.0.0.1:9'),
                me: const ConnectDeviceInfo(id: 'x', name: 'Phone', kind: 'phone'),
                loginProof: () => const {},
              ),
            ),
          ),
        ],
      );
      h.router.go('/home');
      await h.settle(4);
      const song = Song(id: 'so1', title: 'Slow Return', artist: 'Juniper Vale');
      unawaited(showSongMenu(tester.element(find.byType(Scaffold).first), song));
      await h.settle(2);
    }

    testWidgets('offers "Loop video" on a phone or PC', (tester) async {
      await open(tester, tv: false);
      expect(find.text('Loop video'), findsOneWidget);
    });

    testWidgets("not on the TV, which can't pick files", (tester) async {
      await open(tester, tv: true);
      expect(find.text('Loop video'), findsNothing);
      debugTvOverride = null;
    });
  });

  group('the loop sheet', () {
    const song = Song(id: 'so1', title: 'Slow Return', artist: 'Juniper Vale', albumId: 'al1', artistId: 'ar1', album: 'Low Tide');

    Future<_FakeLoops> pump(WidgetTester tester, {List<Loop> loops = const []}) async {
      final fake = _FakeLoops(loops);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [loopsProvider.overrideWith(() => fake)],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) =>
                    TextButton(onPressed: () => showLoopSheet(context, song), child: const Text('open')),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return fake;
    }

    testWidgets('adds the picked file for the album', (tester) async {
      final file = File('picked.mp4');
      final before = pickLoopFile;
      pickLoopFile = () async => file;
      addTearDown(() => pickLoopFile = before);
      final fake = await pump(tester);
      expect(find.byKey(const ValueKey('loop-remove')), findsNothing, reason: 'nothing plays for it yet');
      await tester.tap(find.byKey(const ValueKey('loop-add-album')));
      await tester.pumpAndSettle();
      expect(fake.added.single, (LoopKind.album, 'al1', file));
      expect(find.text('Loop added'), findsOneWidget);
    });

    testWidgets('nothing happens when no file is picked', (tester) async {
      final before = pickLoopFile;
      pickLoopFile = () async => null;
      addTearDown(() => pickLoopFile = before);
      final fake = await pump(tester);
      await tester.tap(find.byKey(const ValueKey('loop-add-song')));
      await tester.pumpAndSettle();
      expect(fake.added, isEmpty);
    });

    testWidgets('removes the loop playing for the song', (tester) async {
      final fake = await pump(tester, loops: const [Loop(id: 'ar-loop', kind: LoopKind.artist, target: 'ar1')]);
      expect(find.text('Added for this artist'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('loop-remove')));
      await tester.pumpAndSettle();
      expect(fake.removed, ['ar-loop']);
    });
  });
}

class _FakeLoops extends LoopsNotifier {
  _FakeLoops(this._start);
  final List<Loop> _start;
  final added = <(LoopKind, String, File)>[];
  final removed = <String>[];

  @override
  Future<List<Loop>> build() async => _start;

  @override
  Future<Loop> add(LoopKind kind, String target, File file) async {
    added.add((kind, target, file));
    return Loop(id: 'new', kind: kind, target: target);
  }

  @override
  Future<void> remove(String id) async => removed.add(id);
}
