// The TV remote: Back, the media keys, and moving around with the arrows.
// Back arrives as Esc (seen on the TV); if nothing takes the key, the TV
// sends "go back" (popRoute), which [back] does the same way.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/core/platform.dart';
import 'package:sonar/core/theme.dart';
import 'package:sonar/ui/desktop_shortcuts.dart';
import 'package:sonar/ui/widgets/common.dart';
import 'package:sonar/ui/widgets/media_tiles.dart';

import 'visual/harness.dart';

/// The remote's Back, as the TV handles it.
Future<void> back(WidgetTester tester) async {
  final taken = await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  if (!taken) {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/navigation',
      const JSONMethodCodec().encodeMethodCall(const MethodCall('popRoute')),
      (_) {},
    );
  }
  // Not pumpAndSettle: the app's playing bars never stop moving.
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

/// The widget the remote's highlight is on.
BuildContext? focused() => FocusManager.instance.primaryFocus?.context;

bool focusedHas(IconData icon) {
  final ctx = focused();
  return ctx != null &&
      find.descendant(of: find.byElementPredicate((e) => e == ctx), matching: find.byIcon(icon)).evaluate().isNotEmpty;
}

void main() {
  group('Back', () {
    Future<List<PlayerShortcut>> pump(WidgetTester tester, {required bool tv, bool panelOpen = false}) async {
      final pressed = <PlayerShortcut>[];
      await tester.pumpWidget(
        MaterialApp(
          builder: (_, child) => DesktopShortcuts(
            tv: tv,
            onShortcut: pressed.add,
            applies: (s) => shortcutApplies(s, tv: tv, panelOpen: panelOpen),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(
                  context,
                ).push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('page 2')))),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return pressed;
    }

    testWidgets('on the TV, goes back a screen', (tester) async {
      final pressed = await pump(tester, tv: true);
      await back(tester);
      expect(find.text('page 2'), findsNothing);
      expect(pressed, isEmpty);
    });

    testWidgets('on the TV, closes the side panel first', (tester) async {
      final pressed = await pump(tester, tv: true, panelOpen: true);
      await back(tester);
      expect(pressed, [PlayerShortcut.close]);
      expect(find.text('page 2'), findsOneWidget);
    });

    testWidgets('on a PC, Esc is still "close"', (tester) async {
      final pressed = await pump(tester, tv: false);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      expect(pressed, [PlayerShortcut.close]);
    });

    testWidgets('goes back from an album to the page it was opened from', (tester) async {
      debugTvOverride = true;
      addTearDown(() => debugTvOverride = null);
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final h = await pumpSonar(tester, size: const Size(1920, 1080), devicePixelRatio: 1.6, padding: FakeViewPadding.zero);
      h.router.go('/home');
      await h.settle(4);
      await tester.tap(find.text('Low Tide Letters').first);
      await h.settle(4);
      expect(h.router.state.matchedLocation, startsWith('/home/album/'));
      await back(tester);
      expect(h.router.state.matchedLocation, '/home');
      await h.close();
      debugDefaultTargetPlatformOverride = null;
    });
  });

  group('the media keys', () {
    Future<List<PlayerShortcut>> pump(WidgetTester tester, {required bool tv}) async {
      final pressed = <PlayerShortcut>[];
      await tester.pumpWidget(
        MaterialApp(
          home: DesktopShortcuts(tv: tv, onShortcut: pressed.add, child: const Scaffold()),
        ),
      );
      return pressed;
    }

    testWidgets("drive the player on the TV", (tester) async {
      final pressed = await pump(tester, tv: true);
      for (final k in [
        LogicalKeyboardKey.mediaPlayPause,
        LogicalKeyboardKey.mediaPause,
        LogicalKeyboardKey.mediaPlay,
        LogicalKeyboardKey.mediaTrackNext,
        LogicalKeyboardKey.mediaTrackPrevious,
        LogicalKeyboardKey.mediaFastForward,
        LogicalKeyboardKey.mediaRewind,
      ]) {
        await tester.sendKeyEvent(k);
      }
      expect(pressed, [
        PlayerShortcut.playPause,
        PlayerShortcut.pause,
        PlayerShortcut.play,
        PlayerShortcut.next,
        PlayerShortcut.previous,
        PlayerShortcut.seekForward,
        PlayerShortcut.seekBack,
      ]);
    });

    testWidgets("are left to the system on a PC", (tester) async {
      final pressed = await pump(tester, tv: false);
      await tester.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);
      expect(pressed, isEmpty);
    });
  });

  test('the TV shows clearly where the highlight is', () {
    Color? iconFocus(ThemeData t) => t.iconButtonTheme.style?.overlayColor?.resolve({WidgetState.focused});
    expect(buildSonarTheme(tv: true).focusColor, tvFocusColor);
    expect(iconFocus(buildSonarTheme(tv: true)), tvFocusColor);
    expect(buildSonarTheme(tv: false).focusColor, isNot(tvFocusColor));
    expect(iconFocus(buildSonarTheme(tv: false)), isNull);
    // Every kind of button rings in white while focused, and only then.
    final tv = buildSonarTheme(tv: true);
    for (final (name, style) in [
      ('text', tv.textButtonTheme.style),
      ('outlined', tv.outlinedButtonTheme.style),
      ('filled', tv.filledButtonTheme.style),
      ('icon', tv.iconButtonTheme.style),
    ]) {
      expect(style?.side?.resolve({WidgetState.focused}), tvFocusRing, reason: name);
      expect(style?.side?.resolve({}), isNull, reason: name);
    }
    expect(buildSonarTheme(tv: false).filledButtonTheme.style?.side, isNull);
  });

  testWidgets("a card's highlight: a white ring, and a soft white lift behind it", (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildSonarTheme(tv: true),
        home: Scaffold(
          body: Column(
            children: [
              TextButton(onPressed: () {}, child: const Text('above')),
              Tappable(tv: true, onTap: () {}, child: const SizedBox.square(dimension: 100, child: Text('card'))),
            ],
          ),
        ),
      ),
    );
    AnimatedContainer box() =>
        tester.widget(find.ancestor(of: find.text('card'), matching: find.byType(AnimatedContainer)));
    Color ring() => ((box().foregroundDecoration! as BoxDecoration).border! as Border).top.color;
    Color? lift() => (box().decoration! as BoxDecoration).color;
    expect(ring().a, 0, reason: 'nothing before it has focus');
    await tester.sendKeyEvent(LogicalKeyboardKey.tab); // The remote: keys, not touch.
    Focus.of(tester.element(find.text('card'))).requestFocus();
    await tester.pumpAndSettle();
    expect(ring(), tvFocusRing.color);
    expect(lift(), tvFocusColor);
  });

  group('the arrows', () {
    Future<List<double>> pumpSlider(WidgetTester tester, {required bool tv}) async {
      final changes = <double>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                TextButton(onPressed: () {}, child: const Text('above')),
                ArrowsLeaveSlider(
                  tv: tv,
                  child: StatefulBuilder(
                    builder: (_, set) => Slider(
                      autofocus: true,
                      value: changes.isEmpty ? 0.5 : changes.last,
                      onChanged: (v) => set(() => changes.add(v)),
                    ),
                  ),
                ),
                TextButton(onPressed: () {}, child: const Text('below')),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      return changes;
    }

    bool focusedIs(String label) =>
        find.descendant(of: find.byElementPredicate((e) => e == focused()), matching: find.text(label)).evaluate().isNotEmpty;

    testWidgets('on the TV, Up and Down leave a slider, Left and Right move it', (tester) async {
      final changes = await pumpSlider(tester, tv: true);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      expect(changes, hasLength(1));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(focusedIs('below'), isTrue);
      expect(changes, hasLength(1), reason: 'Down moved on instead of changing the value');
    });

    testWidgets('a slider keeps every arrow otherwise (why the remote got stuck)', (tester) async {
      final changes = await pumpSlider(tester, tv: false);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(focusedIs('below'), isFalse);
      expect(changes, hasLength(1));
    });

    Future<Harness> pumpTv(WidgetTester tester, {required bool tv}) async {
      debugTvOverride = tv;
      addTearDown(() => debugTvOverride = null);
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final h = await pumpSonar(tester, size: const Size(1920, 1080), devicePixelRatio: 1.6, padding: FakeViewPadding.zero);
      h.router.go('/home');
      await h.settle(4);
      return h;
    }

    /// From the player bar's Next button, Right until Now Playing's (at most 10).
    Future<bool> rightToNowPlaying(WidgetTester tester) async {
      final next = find.byIcon(Icons.skip_next_rounded).last;
      Focus.of(tester.element(next)).requestFocus();
      await tester.pump();
      for (var i = 0; i < 10 && !focusedHas(Icons.open_in_full_rounded); i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
      }
      return focusedHas(Icons.open_in_full_rounded);
    }

    testWidgets("on the TV, Right along the player bar reaches Now Playing, and OK opens it", (tester) async {
      final h = await pumpTv(tester, tv: true);
      expect(find.byTooltip('Mute'), findsNothing, reason: "the remote sets the TV's volume");
      expect(await rightToNowPlaying(tester), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await h.settle(4);
      expect(h.router.state.matchedLocation, '/now-playing');
      await back(tester);
      expect(h.router.state.matchedLocation, '/home');
      await h.close();
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('on the TV, the arrows leave a page for the sidebar and the player bar', (tester) async {
      // 1920x1080 at 1.6 is 1200x675: the sidebar is the left 256, the bar the bottom 88.
      final h = await pumpTv(tester, tv: true);
      Rect at() => FocusManager.instance.primaryFocus!.rect;
      Future<void> press(LogicalKeyboardKey k, bool Function() until, {int max = 40}) async {
        for (var i = 0; i < max && !until(); i++) {
          await tester.sendKeyEvent(k);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300)); // Scrolling into view.
        }
      }

      Focus.of(tester.element(find.text('Low Tide Letters').first)).requestFocus();
      await tester.pump();
      expect(at().left, greaterThan(256), reason: 'starts on the page');
      await press(LogicalKeyboardKey.arrowLeft, () => at().left < 256, max: 8);
      expect(at().left, lessThan(256), reason: 'Left reached the sidebar');
      await press(LogicalKeyboardKey.arrowRight, () => at().left > 256, max: 3);
      expect(at().left, greaterThan(256), reason: 'Right goes back into the page');
      await press(LogicalKeyboardKey.arrowDown, () => at().top > 587);
      expect(at().top, greaterThan(587), reason: 'Down reached the player bar');
      await press(LogicalKeyboardKey.arrowUp, () => at().top < 587, max: 2);
      expect(at().top, lessThan(587), reason: 'Up goes back into the page');
      expect(at().left, greaterThan(256));
      await h.close();
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('on the TV, Right past the page\'s last item jumps to the player bar', (tester) async {
      final h = await pumpTv(tester, tv: true);
      Rect at() => FocusManager.instance.primaryFocus!.rect;
      // A tile at the top of the home page, wholly on screen.
      Focus.of(tester.element(find.text('Low Tide Letters').first)).requestFocus();
      await tester.pump();
      final start = at();
      expect(start.bottom, lessThan(587));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(at().top, start.top, reason: 'the first Right moves along the row, on the page');
      expect(at().left, greaterThan(start.left));
      for (var i = 0; i < 20 && !focusedHas(Icons.open_in_full_rounded); i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
      }
      expect(focusedHas(Icons.open_in_full_rounded), isTrue, reason: 'only Right, and it reached Now Playing');
      await h.close();
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('on the TV, OK on an album card opens it', (tester) async {
      final h = await pumpTv(tester, tv: true);
      // A card (the home page's top tiles could already take focus).
      final card = find.byType(AlbumCard).first;
      expect(card, findsOneWidget);
      Focus.of(tester.element(find.descendant(of: card, matching: find.byType(Text)).first)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await h.settle(4);
      expect(h.router.state.matchedLocation, startsWith('/home/album/'));
      await h.close();
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('on the TV, Down onto the seek bar and Up off it again', (tester) async {
      final h = await pumpTv(tester, tv: true);
      bool onSlider() => focused()?.findAncestorWidgetOfExactType<Slider>() != null;
      Focus.of(tester.element(find.byIcon(Icons.skip_next_rounded).last)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(onSlider(), isTrue, reason: 'Down from the buttons reaches the seek bar');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(onSlider(), isFalse, reason: 'Up leaves it again');
      await h.close();
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('with a volume slider in the bar, Right stops at it', (tester) async {
      final h = await pumpTv(tester, tv: false);
      expect(await rightToNowPlaying(tester), isFalse);
      await h.close();
      debugDefaultTargetPlatformOverride = null;
    });
  });
}
