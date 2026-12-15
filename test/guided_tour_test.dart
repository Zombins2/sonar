// The guided tour (ui/guided_tour.dart): its stops on each device, pointing
// at the real buttons, moving between pages, and starting once.
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sonar/core/router.dart';
import 'package:sonar/core/theme.dart';
import 'package:sonar/data/db/database.dart';
import 'package:sonar/data/discover/discover.dart';
import 'package:sonar/state/providers.dart';
import 'package:sonar/state/soulbeet_providers.dart';
import 'package:sonar/ui/guided_tour.dart';

import 'visual/fake_discover.dart';
import 'visual/harness.dart';

List<String?> _targets(
  TourLayout l, {
  bool getMusic = false,
  bool connect = false,
  bool playing = false,
  bool discover = false,
}) => tourSteps(
  l,
  getMusic: getMusic,
  connect: connect,
  playing: playing,
  discover: discover,
).map((s) => s.target).toList();

final _bubble = find.byKey(const ValueKey('tour-bubble'));

/// The window cut in the dark layer, or null.
Rect? _hole(WidgetTester tester) {
  final paints = tester.widgetList<CustomPaint>(find.byType(CustomPaint)).map((p) => p.painter);
  return paints.whereType<TourScrimPainter>().single.hole;
}

Future<void> _frames(WidgetTester tester, [int n = 30]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  await tester.pump(const Duration(milliseconds: 400)); // The window's slide.
}

void main() {
  group('stops', () {
    test('a phone with nothing playing: the tabs, Settings, and tips for the rest', () {
      expect(_targets(TourLayout.phone), ['nav-home', 'settings', 'nav-search', 'nav-library', null, null]);
      final steps = tourSteps(TourLayout.phone, getMusic: false, connect: false, playing: false);
      expect(steps.last.title, 'Now Playing');
      expect(steps[4].body, isNot(contains('Loop video')), reason: 'loops need Connect');
    });

    test('a phone playing, with Get music and Connect, visits Now Playing', () {
      expect(_targets(TourLayout.phone, getMusic: true, connect: true, playing: true), [
        'nav-home',
        'settings',
        'get-music',
        'nav-library',
        null,
        'mini-player',
        'lyrics',
        'devices',
      ]);
      final steps = tourSteps(TourLayout.phone, getMusic: true, connect: true, playing: true);
      expect(steps.firstWhere((s) => s.target == 'lyrics').location, '/now-playing');
      expect(steps.firstWhere((s) => s.target == 'get-music').location, '/search');
      expect(steps[4].body, contains('Loop video'));
    });

    test('a PC: the sidebar and the player bar', () {
      expect(_targets(TourLayout.desktop), [
        'nav-home',
        'nav-search',
        'nav-library',
        null,
        'lyrics',
        'now-playing',
        'settings',
      ]);
      expect(_targets(TourLayout.desktop, getMusic: true, connect: true), [
        'nav-home',
        'nav-search',
        'nav-library',
        'get-music',
        null,
        'lyrics',
        'devices',
        'now-playing',
        'settings',
      ]);
    });

    test("Discover, while it's on, after Settings on a phone and Get music on a PC", () {
      expect(_targets(TourLayout.phone, getMusic: true, discover: true).take(4), [
        'nav-home',
        'settings',
        'discover-shelf',
        'get-music',
      ]);
      expect(_targets(TourLayout.desktop, getMusic: true, discover: true).take(5), [
        'nav-home',
        'nav-search',
        'nav-library',
        'get-music',
        'discover',
      ]);
      expect(_targets(TourLayout.tv, getMusic: true, discover: true), contains('discover'));
      String getMusic(bool discover) => tourSteps(
        TourLayout.desktop,
        getMusic: true,
        connect: false,
        playing: false,
        discover: discover,
      ).firstWhere((s) => s.target == 'get-music').body;
      expect(getMusic(false), contains('in Settings'), reason: 'off, it says where to turn it on');
      expect(getMusic(true), isNot(contains('Discover')), reason: 'on, it has its own stop');
      // Discover comes from Get music's server.
      expect(_targets(TourLayout.phone, discover: true), isNot(contains('discover-shelf')));
      expect(_targets(TourLayout.desktop, discover: true), isNot(contains('discover')));
    });

    test('the TV: no song menu and no keyboard', () {
      expect(_targets(TourLayout.tv), ['nav-home', 'nav-search', 'nav-library', 'lyrics', 'now-playing', 'settings']);
      final settings = tourSteps(TourLayout.tv, getMusic: false, connect: false, playing: false).last;
      expect(settings.body, isNot(contains('keyboard')));
    });
  });

  group('the overlay', () {
    late int taps;

    Future<ProviderContainer> pumpApp(WidgetTester tester, {Size size = const Size(800, 600)}) async {
      taps = 0;
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final router = GoRouter(
        initialLocation: '/home',
        routes: [
          GoRoute(
            path: '/home',
            builder: (_, _) => Scaffold(
              body: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 40),
                  Center(
                    child: TourTarget(
                      'top',
                      child: TextButton(
                        key: const ValueKey('top-button'),
                        onPressed: () => taps++,
                        child: const Text('top button'),
                      ),
                    ),
                  ),
                  const SizedBox(height: 40),
                  const TourTarget('left', child: Text('left thing')),
                  const Spacer(),
                  const Center(child: TourTarget('bottom', child: Text('bottom thing'))),
                  const SizedBox(height: 20),
                ],
              ),
            ),
          ),
          GoRoute(
            path: '/other',
            builder: (_, _) => const Scaffold(
              body: Center(child: TourTarget('other', child: Text('other page'))),
            ),
          ),
        ],
      );
      addTearDown(router.dispose);
      final container = ProviderContainer(overrides: [routerProvider.overrideWithValue(router)]);
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            theme: buildSonarTheme(),
            routerConfig: router,
            builder: (_, child) => GuidedTourLayer(child: child!),
          ),
        ),
      );
      return container;
    }

    void start(ProviderContainer c, List<TourStep> steps) => c.read(guidedTourProvider.notifier).start(steps);

    testWidgets('opens a window around its target, with the tip below it', (tester) async {
      final c = await pumpApp(tester);
      start(c, const [TourStep('top', 'Top', 'The one at the top.')]);
      await _frames(tester);
      final target = tester.getRect(find.byKey(const ValueKey('top-button')));
      expect(_hole(tester), target);
      expect(find.text('Top'), findsOneWidget);
      expect(tester.getRect(_bubble).top, greaterThan(target.bottom));
    });

    testWidgets('the tip goes above a target at the bottom', (tester) async {
      final c = await pumpApp(tester);
      start(c, const [TourStep('bottom', 'Bottom', 'Down here.')]);
      await _frames(tester);
      final target = tester.getRect(find.text('bottom thing'));
      expect(_hole(tester), target);
      expect(tester.getRect(_bubble).bottom, lessThan(target.top));
    });

    testWidgets('the tip goes beside a target at the left edge (the sidebar)', (tester) async {
      final c = await pumpApp(tester, size: const Size(1400, 800));
      start(c, const [TourStep('left', 'Left', 'At the edge.')]);
      await _frames(tester);
      final target = tester.getRect(find.text('left thing'));
      expect(_hole(tester), target);
      expect(tester.getRect(_bubble).left, greaterThan(target.right));
    });

    testWidgets("opens the stop's page first", (tester) async {
      final c = await pumpApp(tester);
      start(c, const [TourStep('other', 'Other', 'Elsewhere.', location: '/other')]);
      await _frames(tester);
      expect(find.text('other page'), findsOneWidget);
      expect(_hole(tester), tester.getRect(find.text('other page')));
    });

    testWidgets("a target that isn't there: no window, and the tip in the middle", (tester) async {
      final c = await pumpApp(tester);
      start(c, const [TourStep('missing', 'Missing', 'Not on screen.')]);
      await _frames(tester, 120);
      expect(_hole(tester), isNull);
      expect(find.text('Missing'), findsOneWidget);
      final shown = find.ancestor(of: _bubble, matching: find.byType(AnimatedOpacity));
      expect(tester.widget<AnimatedOpacity>(shown).opacity, 1, reason: 'it stops looking and shows the tip');
      expect(tester.getRect(_bubble).center.dx, closeTo(400, 1));
    });

    testWidgets('Next, Back and Done; no Skip on the last stop', (tester) async {
      final c = await pumpApp(tester);
      start(c, const [TourStep('top', 'First', 'a'), TourStep('bottom', 'Second', 'b'), TourStep(null, 'Third', 'c')]);
      await _frames(tester);
      expect(find.text('1 of 3'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('tour-next')));
      await _frames(tester);
      expect(find.text('2 of 3'), findsOneWidget);
      expect(_hole(tester), tester.getRect(find.text('bottom thing')));
      await tester.tap(find.byKey(const ValueKey('tour-back')));
      await _frames(tester);
      expect(find.text('First'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('tour-next')));
      await _frames(tester);
      await tester.tap(find.byKey(const ValueKey('tour-next')));
      await _frames(tester);
      expect(find.text('Third'), findsOneWidget);
      expect(find.byKey(const ValueKey('tour-skip')), findsNothing);
      await tester.tap(find.text('Done'));
      await _frames(tester);
      expect(c.read(guidedTourProvider), isNull);
      expect(_bubble, findsNothing);
    });

    testWidgets('Skip ends it, back Home', (tester) async {
      final c = await pumpApp(tester);
      start(c, const [TourStep('other', 'Other', 'x', location: '/other'), TourStep(null, 'More', 'y')]);
      await _frames(tester);
      await tester.tap(find.byKey(const ValueKey('tour-skip')));
      await _frames(tester);
      expect(c.read(guidedTourProvider), isNull);
      expect(find.text('top button'), findsOneWidget);
    });

    testWidgets("the arrows move, and Esc (the remote's Back) ends it", (tester) async {
      final c = await pumpApp(tester);
      start(c, const [TourStep('top', 'First', 'a'), TourStep(null, 'Second', 'b')]);
      await _frames(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await _frames(tester);
      expect(find.text('Second'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await _frames(tester);
      expect(find.text('First'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(tester);
      expect(c.read(guidedTourProvider), isNull);
    });

    testWidgets('keeps taps off the app underneath', (tester) async {
      final c = await pumpApp(tester);
      start(c, const [TourStep('top', 'Top', 'a')]);
      await _frames(tester);
      await tester.tapAt(tester.getCenter(find.byKey(const ValueKey('top-button'))));
      await tester.pump();
      expect(taps, 0);
    });

    testWidgets('the remote goes back to where it was', (tester) async {
      final c = await pumpApp(tester);
      final button = Focus.of(tester.element(find.text('top button')));
      button.requestFocus();
      await tester.pump();
      start(c, const [TourStep('top', 'Top', 'a')]);
      await _frames(tester);
      expect(button.hasFocus, isFalse, reason: 'the tour takes the keys');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(tester);
      expect(button.hasFocus, isTrue);
    });
  });

  group('seen', () {
    test('due on a new device, not once seen, and again for a newer tour', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      Future<bool> due() async {
        final c = ProviderContainer(overrides: [dbProvider.overrideWithValue(db)]);
        addTearDown(c.dispose);
        return c.read(tourDueProvider.future);
      }

      expect(await due(), isTrue);
      await markTourSeen(db);
      expect(await due(), isFalse);
      await db.setJson('tour_seen', tourVersion - 1);
      expect(await due(), isTrue);
    });
  });

  group('in the app', () {
    testWidgets('a new phone starts it at Home, and it reaches the lyrics in Now Playing', (tester) async {
      final h = await pumpSonar(tester, tourSeen: false);
      await h.settle(6);
      expect(h.container.read(guidedTourProvider), 0, reason: 'a new device gets the tour');
      expect(await h.container.read(dbProvider).getJson('tour_seen'), tourVersion);
      await h.settle(4);
      expect(_hole(tester), TourTarget.rectOf('nav-home'));

      while (h.container.read(guidedTourProvider.notifier).current?.target != 'lyrics') {
        await tester.tap(find.byKey(const ValueKey('tour-next')));
        await h.settle(4);
      }
      expect(h.router.state.matchedLocation, '/now-playing');
      expect(h.router.canPop(), isTrue, reason: 'Now Playing opens over the tabs, which keep their place');
      await h.settle(2);
      expect(_hole(tester), TourTarget.rectOf('lyrics'));

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await h.settle(4);
      expect(h.container.read(guidedTourProvider), isNull);
      await h.close();
    });

    testWidgets('Settings starts it again; a device that has seen it stays quiet', (tester) async {
      final h = await pumpSonar(tester);
      await h.settle(4);
      expect(h.container.read(guidedTourProvider), isNull);
      h.router.go('/settings');
      await h.settle(4);
      await tester.scrollUntilVisible(find.byKey(const ValueKey('tour-again')), 300);
      await tester.tap(find.byKey(const ValueKey('tour-again')));
      await h.settle(6);
      expect(h.container.read(guidedTourProvider), 0);
      expect(h.router.state.matchedLocation, '/home');
      await h.close();
    });

    Future<Harness> pumpDiscover(WidgetTester tester, {bool pc = false}) async {
      final h = pc
          ? await pumpSonar(
              tester,
              size: const Size(1440, 900),
              devicePixelRatio: 1,
              padding: FakeViewPadding.zero,
              extra: (_) => discoverOverrides(seededDiscover()),
            )
          : await pumpSonar(tester, extra: (_) => discoverOverrides(seededDiscover()));
      await h.container.read(discoverSettingsProvider.notifier).set(const DiscoverSettings(on: true));
      await h.settle(4);
      h.router.go('/settings');
      await h.settle(4);
      await tester.scrollUntilVisible(find.byKey(const ValueKey('tour-again')), 300);
      await tester.tap(find.byKey(const ValueKey('tour-again')));
      await h.settle(4);
      return h;
    }

    Future<void> nextTo(WidgetTester tester, Harness h, String target) async {
      while (h.container.read(guidedTourProvider.notifier).current?.target != target) {
        expect(h.container.read(guidedTourProvider), isNotNull, reason: 'the tour ended before $target');
        await tester.tap(find.byKey(const ValueKey('tour-next')));
        await h.settle(4);
      }
      await h.settle(2);
    }

    testWidgets("with Discover on, a phone's tour scrolls Home to its shelf", (tester) async {
      final h = await pumpDiscover(tester);
      await nextTo(tester, h, 'discover-shelf');
      final shelf = TourTarget.rectOf('discover-shelf');
      expect(shelf, isNotNull);
      expect(_hole(tester), shelf);
      expect(tester.view.physicalSize.height / tester.view.devicePixelRatio, greaterThan(shelf!.bottom));
      await h.close();
    });

    testWidgets("with Discover on, a PC's tour points at it in the sidebar", (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final h = await pumpDiscover(tester, pc: true);
      await nextTo(tester, h, 'discover');
      final item = TourTarget.rectOf('discover');
      expect(item, isNotNull);
      expect(_hole(tester), item);
      expect(item!.left, lessThan(248), reason: 'the sidebar, not the Home shelf');
      await h.close();
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('on a PC the tip sits beside the sidebar', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final h = await pumpSonar(
        tester,
        tourSeen: false,
        size: const Size(1440, 900),
        devicePixelRatio: 1,
        padding: FakeViewPadding.zero,
      );
      await h.settle(10);
      final home = TourTarget.rectOf('nav-home')!;
      expect(_hole(tester), home);
      expect(tester.getRect(_bubble).left, greaterThan(home.right));
      await h.close();
      debugDefaultTargetPlatformOverride = null;
    });
  });
}
