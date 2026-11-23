// Lyric scenes: moving backgrounds behind Now Playing (widgets/scenes.dart).
import 'dart:math';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/core/platform.dart';
import 'package:sonar/data/db/database.dart';
import 'package:sonar/state/providers.dart';
import 'package:sonar/ui/screens/lean_back.dart';
import 'package:sonar/ui/widgets/living_backdrop.dart';
import 'package:sonar/ui/widgets/scene_lyrics.dart';
import 'package:sonar/ui/widgets/scenes.dart';

import 'visual/harness.dart';

const _glow = [Color(0xFF5A2A20), Color(0xFF2A4A40), Color(0xFF603818), Color(0xFF402050)];

/// Notes blurs and clips; draws nothing.
class _SpyCanvas implements Canvas {
  var blurred = false;
  var clips = 0;

  @override
  void saveLayer(Rect? bounds, Paint paint) => blurred |= paint.imageFilter != null || paint.maskFilter != null;

  @override
  void clipPath(Path path, {bool doAntiAlias = true}) {
    expect(doAntiAlias, isTrue);
    clips++;
  }

  @override
  void drawCircle(Offset c, double radius, Paint paint) => blurred |= paint.maskFilter != null || paint.imageFilter != null;

  @override
  dynamic noSuchMethod(Invocation i) => null;
}

void main() {
  group('which scene a song gets', () {
    test('none when off, the pinned one when pinned', () {
      expect(sceneFor(sceneOff, 'song-1'), isNull);
      expect(sceneFor('aurora', 'song-1'), SceneStyle.aurora);
      expect(sceneFor('nonsense', 'song-1'), isNull);
    });

    test('each song its own, the same every time, and all of them in use', () {
      expect(sceneFor(sceneAuto, 'song-1'), sceneFor(sceneAuto, 'song-1'));
      final seen = {for (var i = 0; i < 60; i++) sceneFor(sceneAuto, 'song-$i')};
      expect(seen, SceneStyle.values.toSet());
    });
  });

  group('the setting', () {
    Future<(ProviderContainer, AppDatabase)> container([AppDatabase? db]) async {
      db ??= AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(overrides: [dbProvider.overrideWithValue(db)]);
      c.read(sceneSettingProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50)); // Loaded.
      return (c, db);
    }

    tearDown(() => debugTvOverride = null);

    test('off on a phone or PC, changing with each song on the TV', () async {
      debugTvOverride = false;
      final (pc, db1) = await container();
      expect(pc.read(sceneSettingProvider), sceneOff);
      pc.dispose();
      await db1.close();
      debugTvOverride = true;
      final (tv, db2) = await container();
      expect(tv.read(sceneSettingProvider), sceneAuto);
      tv.dispose();
      await db2.close();
    });

    test('is remembered', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final (c, _) = await container(db);
      await c.read(sceneSettingProvider.notifier).set('lavaLamp');
      c.dispose();
      final (again, _) = await container(db);
      expect(again.read(sceneSettingProvider), 'lavaLamp');
      again.dispose();
      await db.close();
    });
  });

  group('the scene itself', () {
    Future<void> pump(WidgetTester tester, SceneStyle style, {bool playing = true}) => tester.pumpWidget(
      MaterialApp(
        home: SceneBackdrop(style: style, colors: _glow, playing: playing, child: const SizedBox.expand()),
      ),
    );

    ValueListenable<double> time(WidgetTester tester) => (tester
                .widget<CustomPaint>(
                  find.descendant(of: find.byType(SceneBackdrop), matching: find.byType(CustomPaint)).first,
                )
                .painter!
            as dynamic)
        .time as ValueListenable<double>;

    testWidgets('every style draws', (tester) async {
      for (final s in SceneStyle.values) {
        await pump(tester, s);
        await tester.pump(const Duration(seconds: 1));
        expect(tester.takeException(), isNull, reason: s.name);
      }
    });

    testWidgets('draws at most 30 times a second', (tester) async {
      await pump(tester, SceneStyle.lavaLamp);
      var repaints = 0;
      time(tester).addListener(() => repaints++);
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(microseconds: 16667));
      }
      expect(repaints, inInclusiveRange(25, 31));
    });

    testWidgets('drifts slowly while paused', (tester) async {
      await pump(tester, SceneStyle.aurora);
      await tester.pump(const Duration(seconds: 3));
      final t0 = time(tester).value;
      await tester.pump(const Duration(seconds: 2));
      final playing = time(tester).value - t0;
      await pump(tester, SceneStyle.aurora, playing: false);
      await tester.pump(const Duration(seconds: 3)); // Eases down.
      final t1 = time(tester).value;
      await tester.pump(const Duration(seconds: 2));
      final paused = time(tester).value - t1;
      expect(paused, lessThan(playing * 0.3));
      expect(paused, greaterThan(0), reason: 'it still drifts');
    });

    test('the lava has a crisp edge at TV size, not a soft one', () async {
      // Across each row, count the in-between pixels at every edge between
      // the dark ground and a blob. A drawn edge is about one pixel; the old
      // blur-and-threshold edge was several, and looked blurry on the TV.
      const size = Size(1920, 1080);
      final palette = ScenePalette.from(_glow);
      final recorder = ui.PictureRecorder();
      LavaLampPainter(ValueNotifier(40.0), palette).paint(Canvas(recorder), size);
      final image = await recorder.endRecording().toImage(1920, 1080);
      final px = (await image.toByteData())!;
      double lum(int x, int y) {
        final o = (y * 1920 + x) * 4;
        return (px.getUint8(o) * 0.3 + px.getUint8(o + 1) * 0.59 + px.getUint8(o + 2) * 0.11) / 255;
      }

      var edges = 0, between = 0;
      for (var y = 60; y < 1080; y += 40) {
        // The bottom darkens; measure against this row's own ground.
        final ground = lum(0, y) < lum(1919, y) ? lum(0, y) : lum(1919, y);
        const span = 0.18;
        bool? inside;
        for (var x = 0; x < 1920; x++) {
          final l = lum(x, y) - ground;
          if (l < span * 0.15) {
            if (inside == true) edges++;
            inside = false;
          } else if (l > span * 0.85) {
            if (inside == false) edges++;
            inside = true;
          } else {
            between++;
          }
        }
      }
      expect(edges, greaterThan(10), reason: 'the rows cross blobs');
      expect(between / edges, lessThan(2), reason: '$between in-between pixels over $edges edges');
    });

    test('the lava draws no blur (the TV blurs at low resolution)', () {
      final canvas = _SpyCanvas();
      LavaLampPainter(ValueNotifier(40.0), ScenePalette.from(_glow)).paint(canvas, const Size(1920, 1080));
      expect(canvas.blurred, isFalse);
      expect(canvas.clips, 1, reason: 'the blobs are a drawn shape');
    });

    group('the lava outline', () {
      const size = Size(1920, 1080);
      int shapes(Path p) => p.computeMetrics().length;

      test("a lone blob's outline is its circle", () {
        const c = Offset(600, 500), r = 180.0;
        final p = lavaOutline([(c, r)], size);
        expect(shapes(p), 1);
        for (var a = 0.0; a < 2 * pi; a += 0.2) {
          final dir = Offset(cos(a), sin(a));
          expect(p.contains(c + dir * (r - 3)), isTrue, reason: 'inside at $a');
          expect(p.contains(c + dir * (r + 3)), isFalse, reason: 'outside at $a');
        }
      });

      test('blobs that come close flow into one; far apart they stay two', () {
        final near = lavaOutline([(const Offset(600, 500), 180), (const Offset(960, 500), 180)], size);
        expect(shapes(near), 1);
        expect(near.contains(const Offset(780, 500)), isTrue, reason: 'joined between them');
        final far = lavaOutline([(const Offset(400, 500), 180), (const Offset(1400, 500), 180)], size);
        expect(shapes(far), 2);
        expect(far.contains(const Offset(900, 500)), isFalse);
      });

      test('two blobs meeting corner to corner join only if the middle between them does', () {
        // A square screen of 1080 traces on a 10 px grid, so (505, 505) is the
        // middle of a cell. Two blobs on its diagonal, just far enough apart
        // that the corners nearest them are in and the middle isn't (or just
        // close enough that it is): the cell alone decides.
        const square = Size(1080, 1080), r = 150.0, mid = Offset(505, 505);
        final edge = pow(1 - 1 / (lavaReach * lavaReach), 2);
        double pull(Offset p, double d) {
          var sum = 0.0;
          for (final c in [mid - Offset(d, d), mid + Offset(d, d)]) {
            final q = 1 - (p - c).distanceSquared / pow(r * lavaReach, 2);
            if (q > 0) sum += q * q;
          }
          return sum;
        }

        // Narrow windows (a few thousandths of pull): a cell is small.
        // Apart: the corners on the diagonal in, the middle out.
        final apart = [
          for (var d = 100.0; d < 250; d += 0.005)
            if (pull(mid, d) < edge - 0.0002 && pull(const Offset(500, 500), d) > edge + 0.0002) d,
        ];
        // Joined: the middle in, the other two corners out.
        final joined = [
          for (var d = 100.0; d < 250; d += 0.005)
            if (pull(mid, d) > edge + 0.0002 && pull(const Offset(510, 500), d) < edge - 0.0002) d,
        ];
        expect(apart, isNotEmpty);
        expect(joined, isNotEmpty);
        List<(Offset, double)> blobs(double d) => [(mid - Offset(d, d), r), (mid + Offset(d, d), r)];
        expect(shapes(lavaOutline(blobs(apart.first), square)), 2);
        expect(shapes(lavaOutline(blobs(joined.first), square)), 1);
      });

      test('a blob off the edge still closes, with its part on screen filled', () {
        final p = lavaOutline([(const Offset(-60, 300), 200)], size);
        expect(shapes(p), 1);
        expect(p.contains(const Offset(20, 300)), isTrue);
        expect(p.contains(const Offset(200, 300)), isFalse);
      });
    });

    test('bright tones on a dark ground, from the dark cover colours', () {
      final p = ScenePalette.from(_glow);
      expect(HSLColor.fromColor(p.ground).lightness, lessThan(0.1));
      for (final t in p.tones) {
        expect(HSLColor.fromColor(t).lightness, greaterThan(0.53)); // 0.55, less 8-bit rounding.
      }
    });
  });

  group('Now Playing on the TV', () {
    Future<(Harness, ProviderContainer)> open(WidgetTester tester, String setting) async {
      debugTvOverride = true;
      addTearDown(() => debugTvOverride = null);
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      // Reset even when the test fails, so the next one isn't run as Linux.
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final h = await pumpSonar(tester, size: const Size(1920, 1080), devicePixelRatio: 1.6, padding: FakeViewPadding.zero);
      final c = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
      await tester.runAsync(() => c.read(sceneSettingProvider.notifier).set(setting));
      h.router.go('/home');
      await h.settle(4);
      h.router.push('/now-playing');
      await h.settle(4);
      return (h, c);
    }

    double opacity(WidgetTester tester, String key) =>
        tester.widget<AnimatedOpacity>(find.byKey(ValueKey(key))).opacity;

    Future<void> idle(WidgetTester tester) async {
      await tester.pump(leanBackIdle + const Duration(milliseconds: 100));
      await tester.pump(leanBackFade + const Duration(milliseconds: 100));
    }

    testWidgets('off: the cover glow, no scene', (tester) async {
      final (h, _) = await open(tester, sceneOff);
      expect(find.byType(LivingBackdrop), findsOneWidget);
      expect(find.byType(SceneBackdrop), findsNothing);
      await idle(tester);
      expect(find.byKey(const ValueKey('np-scene-lean')), findsNothing);
      expect(opacity(tester, 'np-layout'), 1, reason: 'lean-back as before: cover and lyrics');
      await h.close();
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('with a scene: lean-back gives the screen to the lyrics, and comes back', (tester) async {
      final (h, _) = await open(tester, 'lavaLamp');
      expect(tester.widget<SceneBackdrop>(find.byType(SceneBackdrop)).style, SceneStyle.lavaLamp);
      expect(find.byType(LivingBackdrop), findsNothing);
      final play = find.byIcon(Icons.pause_rounded).last;
      Focus.of(tester.element(play)).requestFocus();
      await tester.pump();
      final focus = FocusManager.instance.primaryFocus;
      expect(opacity(tester, 'np-scene-lean'), 0);
      await idle(tester);
      expect(opacity(tester, 'np-scene-lean'), 1);
      expect(opacity(tester, 'np-layout'), 0, reason: 'the cover steps aside');
      expect(find.byKey(const ValueKey('np-scene-lyrics')), findsOneWidget);
      expect(find.byType(SceneLyrics), findsOneWidget, reason: 'the lyrics stage, not the plain scroll');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      await tester.pump(leanBackFade + const Duration(milliseconds: 100));
      expect(opacity(tester, 'np-layout'), 1);
      expect(FocusManager.instance.primaryFocus, focus, reason: 'the highlight is where it was');
      await h.close();
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('Settings picks one', (tester) async {
      debugTvOverride = false;
      addTearDown(() => debugTvOverride = null);
      final h = await pumpSonar(tester);
      final c = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
      h.router.go('/settings');
      await h.settle(4);
      await tester.scrollUntilVisible(find.byKey(const ValueKey('scene-setting')), 200);
      await tester.tap(find.byKey(const ValueKey('scene-setting')));
      await h.settle(2);
      await tester.tap(find.byKey(const ValueKey('scene-aurora')));
      await h.settle(2);
      expect(c.read(sceneSettingProvider), 'aurora');
      expect(find.text('Aurora'), findsOneWidget, reason: 'shown under the setting');
      await h.close();
    });
  });
}
