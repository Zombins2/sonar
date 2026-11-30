// The remote on Now Playing on the TV: a fixed grid built around Play
// (ui/screens/tv_player_nav.dart).
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/audio/player_controls.dart';
import 'package:sonar/core/platform.dart';
import 'package:sonar/core/theme.dart';
import 'package:sonar/data/subsonic/models.dart';
import 'package:sonar/state/providers.dart';
import 'package:sonar/ui/screens/lean_back.dart';
import 'package:sonar/ui/screens/queue_screen.dart';
import 'package:sonar/ui/screens/tv_player_nav.dart';
import 'package:sonar/ui/widgets/common.dart';

import 'visual/harness.dart';

/// Records seeks; everything else does nothing.
class _Controls implements PlayerControls {
  final seeks = <Duration>[];

  @override
  Future<void> seek(Duration position) async => seeks.add(position);

  @override
  Song? get currentSong => const Song(id: 'so1', title: 'Slow Return', artist: 'Juniper Vale');

  @override
  dynamic noSuchMethod(Invocation i) => i.isGetter ? null : Future<void>.value();
}

FocusNode? get _focus => FocusManager.instance.primaryFocus;

/// Whether the highlight is on [f] or inside it.
bool focusIn(Finder f) {
  final ctx = _focus?.context;
  if (ctx == null) return false;
  final targets = f.evaluate().toSet();
  if (targets.contains(ctx)) return true;
  var found = false;
  ctx.visitAncestorElements((e) => !(found = targets.contains(e)));
  return found;
}

/// Whether the highlighted control shows [f] (a label inside it). A whole
/// screen or popup with focus shows everything, and counts for nothing.
bool focusShows(Finder f) {
  final ctx = _focus?.context;
  return ctx != null &&
      _focus is! FocusScopeNode &&
      find.descendant(of: find.byElementPredicate((e) => e == ctx), matching: f).evaluate().isNotEmpty;
}

bool onIcon(IconData icon) => focusIn(find.ancestor(of: find.byIcon(icon), matching: find.byType(IconButton)));
bool get onPlay => focusIn(find.byType(PlayButton));
bool get onSeekBar => _focus?.debugLabel == 'Seek bar';

void main() {
  late _Controls controls;
  late Harness h;

  Future<void> key(WidgetTester tester, LogicalKeyboardKey k, {int times = 1}) async {
    for (var i = 0; i < times; i++) {
      await tester.sendKeyEvent(k);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> open(WidgetTester tester, {bool tv = true}) async {
    debugTvOverride = tv;
    addTearDown(() => debugTvOverride = null);
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    controls = _Controls();
    h = await pumpSonar(
      tester,
      size: const Size(1920, 1080),
      devicePixelRatio: 1.6,
      padding: FakeViewPadding.zero,
      extra: (_) => [
        controlsProvider.overrideWithValue(controls),
        positionProvider.overrideWith(
          (_) => Stream.value(const PositionData(Duration(seconds: 30), Duration(minutes: 3))),
        ),
      ],
    );
    h.router.go('/home');
    await h.settle(4);
    h.router.push('/now-playing');
    await h.settle(4);
  }

  Future<void> done() async {
    await h.close();
    debugTvOverride = null;
    debugDefaultTargetPlatformOverride = null;
  }

  testWidgets('opens with the highlight on Play', (tester) async {
    await open(tester);
    expect(onPlay, isTrue);
    await done();
  });

  testWidgets('Left and Right move along the buttons, the heart last, and stop at the ends', (tester) async {
    await open(tester);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(onIcon(Icons.skip_next_rounded), isTrue);
    await key(tester, LogicalKeyboardKey.arrowRight, times: 2);
    expect(onIcon(Icons.favorite_border_rounded), isTrue, reason: 'the heart is in the row on the TV');
    await key(tester, LogicalKeyboardKey.arrowRight, times: 2);
    expect(onIcon(Icons.favorite_border_rounded), isTrue, reason: "doesn't wander off the end into the list");
    await key(tester, LogicalKeyboardKey.arrowLeft, times: 8);
    expect(onIcon(Icons.shuffle_rounded), isTrue);
    await done();
  });

  testWidgets('Up is the seek bar, where Left and Right jump 10 seconds, then the top row', (tester) async {
    await open(tester);
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(onSeekBar, isTrue);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(controls.seeks, [const Duration(seconds: 40), const Duration(seconds: 20)]);
    expect(onSeekBar, isTrue, reason: 'seeking, not moving');
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(onIcon(Icons.keyboard_arrow_down_rounded), isTrue, reason: 'the top row, from its start');
    await key(tester, LogicalKeyboardKey.arrowRight, times: 10);
    expect(onIcon(Icons.more_vert_rounded), isTrue, reason: 'along the top row to the menu');
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(onIcon(Icons.more_vert_rounded), isTrue, reason: 'nothing above it');
    await key(tester, LogicalKeyboardKey.arrowDown, times: 2);
    expect(onPlay, isTrue, reason: 'back down to Play');
    await done();
  });

  testWidgets('comes back to where it was in a row', (tester) async {
    await open(tester);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.arrowUp);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(onIcon(Icons.skip_next_rounded), isTrue);
    await done();
  });

  testWidgets('Down is the Lyrics / Up next switch; Right from Up next goes into the list and Back comes out', (
    tester,
  ) async {
    await open(tester);
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.arrowRight, times: 3);
    expect(focusShows(find.text('Up next')), isTrue);
    await key(tester, LogicalKeyboardKey.enter);
    await h.settle(2);
    expect(find.byType(QueueList), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focusIn(find.byType(QueueList)), isTrue, reason: 'into the list');
    await key(tester, LogicalKeyboardKey.arrowDown, times: 2);
    expect(focusIn(find.byType(QueueList)), isTrue, reason: 'Down moves within the list');
    await key(tester, LogicalKeyboardKey.escape);
    expect(focusShows(find.text('Up next')), isTrue, reason: 'Back leaves the list, not the screen');
    expect(h.router.state.matchedLocation, '/now-playing');
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(focusShows(find.text('Up next')), isTrue, reason: 'and so does Left');
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.arrowUp, times: 3);
    expect(focusShows(find.text('Up next')), isTrue, reason: 'and Up past the top of the list');
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(onPlay, isTrue);
    await done();
  });

  testWidgets('waking from lean-back puts the highlight on Play, and the key only wakes', (tester) async {
    await open(tester);
    await key(tester, LogicalKeyboardKey.arrowLeft, times: 2);
    expect(onIcon(Icons.shuffle_rounded), isTrue);
    await tester.pump(leanBackIdle + const Duration(milliseconds: 100));
    await tester.pump(leanBackFade);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(onPlay, isTrue);
    await done();
  });

  testWidgets('a button that shows up later still takes its place in the row', (tester) async {
    // Like the devices button, which appears once Connect links up: Flutter
    // lists it last, but Right must still reach it in screen order.
    final nav = TvPlayerNav(onSeekBy: (_) {});
    addTearDown(nav.dispose);
    final showB = ValueNotifier(false);
    addTearDown(showB.dispose);
    Widget button(String label) => TextButton(key: ValueKey(label), onPressed: () {}, child: Text(label));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: nav.scope(
            Builder(
              builder: (context) => TvPlayerNav.row(
                context,
                TvRow.controls,
                ValueListenableBuilder<bool>(
                  valueListenable: showB,
                  builder: (_, b, _) => Row(children: [button('A'), if (b) button('B'), button('C')]),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    showB.value = true;
    await tester.pump();
    Focus.of(tester.element(find.text('A'))).requestFocus();
    await tester.pump();
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focusShows(find.text('B')), isTrue, reason: 'B, next on screen, not C');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focusShows(find.text('C')), isTrue);
  });

  group('the highlight shows from the couch', () {
    ShapeBorder? shapeOf(WidgetTester tester, IconData icon) => tester
        .widget<Material>(
          find
              .descendant(
                of: find.ancestor(of: find.byIcon(icon), matching: find.byType(IconButton)),
                matching: find.byType(Material),
              )
              .first,
        )
        .shape;
    BorderSide? sideOf(WidgetTester tester, IconData icon) => (shapeOf(tester, icon) as OutlinedBorder?)?.side;
    CustomPaint playRing(WidgetTester tester) => tester.widget(find.byKey(const ValueKey('play-ring')));
    double playScale(WidgetTester tester) =>
        tester.widget<AnimatedScale>(find.ancestor(of: find.byKey(const ValueKey('play-ring')), matching: find.byType(AnimatedScale))).scale;

    testWidgets('Play: a white ring a little apart, and a touch bigger', (tester) async {
      await open(tester);
      expect(playRing(tester).foregroundPainter, isNotNull);
      expect(playScale(tester), PlayButton.focusGrow);
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(playRing(tester).foregroundPainter, isNull, reason: 'gone once the highlight moves on');
      expect(playScale(tester), 1);
      await done();
    });

    testWidgets('a button: a white ring, and only on the one with focus', (tester) async {
      await open(tester);
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(sideOf(tester, Icons.skip_next_rounded), tvFocusRing);
      expect(sideOf(tester, Icons.skip_previous_rounded), BorderSide.none);
      await done();
    });

    testWidgets('the switch: a white pill with dark letters', (tester) async {
      await open(tester);
      Color? letters() => tester.renderObject<RenderParagraph>(find.text('Up next')).text.style?.color;
      final scheme = Theme.of(tester.element(find.text('Up next'))).colorScheme;
      expect(letters(), scheme.onSurface, reason: "SegmentedButton's usual look, not picked");
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.arrowRight, times: 3);
      expect(focusShows(find.text('Up next')), isTrue);
      await tester.pump(const Duration(milliseconds: 400)); // The colour fades over.
      expect(letters(), SonarColors.background);
      await key(tester, LogicalKeyboardKey.enter); // Picked, and still focused.
      await tester.pump(const Duration(milliseconds: 400));
      expect(letters(), SonarColors.background);
      await key(tester, LogicalKeyboardKey.arrowUp);
      await tester.pump(const Duration(milliseconds: 400));
      expect(letters(), scheme.onSecondaryContainer, reason: "SegmentedButton's usual picked look once it moves on");
      await done();
    });

    testWidgets('the seek bar: the same ring', (tester) async {
      await open(tester);
      await key(tester, LogicalKeyboardKey.arrowUp);
      final box = tester.widget<Container>(find.byKey(const ValueKey('tv-seek'))).decoration! as BoxDecoration;
      expect((box.border! as Border).top, tvFocusRing);
      expect(box.color, tvFocusColor);
      await done();
    });
  });

  testWidgets('on a PC the heart stays by the title and the seek bar is the plain slider', (tester) async {
    await open(tester, tv: false);
    expect(find.byKey(const ValueKey('np-favorite')), findsOneWidget);
    expect(find.byKey(const ValueKey('tv-seek')), findsNothing);
    expect(onPlay, isFalse, reason: 'no grid off the TV');
    await done();
  });
}
