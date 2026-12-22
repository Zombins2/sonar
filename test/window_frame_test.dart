// The Windows app's own window buttons (ui/shell/window_frame.dart). The
// dragging, snapping and resizing are Windows' (windows/runner/window_frame.cpp).
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/core/platform.dart';
import 'package:sonar/state/providers.dart';
import 'package:sonar/ui/guided_tour.dart';
import 'package:sonar/ui/screens/lean_back.dart';
import 'package:sonar/ui/shell/window_frame.dart';

import 'visual/harness.dart';

void main() {
  final calls = <String>[];

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(WindowFrame.channel, (
      call,
    ) async {
      calls.add(call.method);
      return null;
    });
  });
  tearDown(() {
    windowButtonsFaded.value = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      WindowFrame.channel,
      null,
    );
  });

  /// As the window tells the app.
  Future<void> state(WidgetTester tester, {bool maximized = false, bool hover = false, bool pressed = false}) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      WindowFrame.channel.name,
      WindowFrame.channel.codec.encodeMethodCall(
        MethodCall('state', {'maximized': maximized, 'active': true, 'hover': hover, 'pressed': pressed}),
      ),
      (_) {},
    );
    await tester.pump();
  }

  /// Runs [body] as if on [platform].
  void on(TargetPlatform platform, String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(name, (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        try {
          await body(tester);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });

  EdgeInsets? seen;
  Widget app({Widget? child}) => MaterialApp(
    builder: (_, page) => WindowFrame(child: page!),
    home: Builder(
      builder: (context) {
        seen = MediaQuery.paddingOf(context);
        return child ?? const SizedBox.expand();
      },
    ),
  );

  Finder button(String label) => find.bySemanticsLabel(label);

  on(TargetPlatform.windows, 'the buttons sit at the top right and ask the window', (tester) async {
    await tester.pumpWidget(app());
    expect(calls, ['ready'], reason: 'it asks for the state it opened in');
    expect(tester.getTopRight(button('Close')), const Offset(800, 0));
    // The sizes window_frame.cpp counts on to place the maximize button.
    for (final (i, label) in ['Close', 'Maximize', 'Minimize'].indexed) {
      expect(tester.getRect(button(label)), Rect.fromLTWH(800 - (i + 1) * 46, 0, 46, 32));
    }
    for (final label in ['Minimize', 'Maximize', 'Close']) {
      await tester.tap(button(label));
    }
    expect(calls, ['ready', 'minimize', 'toggleMaximized', 'close']);
    expect(seen!.top, windowStripHeight, reason: 'pages keep clear of the strip');
  });

  on(TargetPlatform.windows, 'a screen reader gets named buttons it can press', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(app());
    for (final label in ['Minimize', 'Maximize', 'Close']) {
      expect(tester.getSemantics(button(label)), matchesSemantics(label: label, isButton: true, hasTapAction: true));
    }
    tester.semantics.tap(find.semantics.byLabel('Close'));
    expect(calls.last, 'close');
    semantics.dispose();
  });

  on(TargetPlatform.windows, 'maximize turns into restore, and back', (tester) async {
    await tester.pumpWidget(app());
    await state(tester, maximized: true);
    expect(button('Restore'), findsOneWidget);
    expect(button('Maximize'), findsNothing);
    await state(tester);
    expect(button('Maximize'), findsOneWidget);
  });

  on(TargetPlatform.windows, 'the maximize button lights up when the window says so', (tester) async {
    await tester.pumpWidget(app());
    Color back(String label) =>
        tester.widget<ColoredBox>(find.descendant(of: button(label), matching: find.byType(ColoredBox))).color;
    expect(back('Maximize').a, 0);
    await state(tester, hover: true);
    expect(back('Maximize').a, greaterThan(0));
    expect(back('Close').a, 0);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(button('Close')));
    await tester.pump();
    expect(back('Close'), const Color(0xFFC42B1C));
  });

  on(TargetPlatform.windows, 'the buttons work over a dialog', (tester) async {
    await tester.pumpWidget(app());
    showDialog<void>(context: tester.element(find.byType(SizedBox).first), builder: (_) => const Dialog()).ignore();
    await tester.pumpAndSettle();
    await tester.tap(button('Close'));
    await tester.pumpAndSettle();
    expect(calls.last, 'close');
    expect(find.byType(Dialog), findsOneWidget, reason: 'the click was the button\'s, not the dialog\'s barrier');
  });

  on(TargetPlatform.windows, 'lean-back fades them, and leaving it brings them back', (tester) async {
    Widget screen(bool open) => app(
      child: open
          ? LeanBack(active: true, idle: const Duration(seconds: 1), builder: (_, _) => const SizedBox.expand())
          : null,
    );
    double opacity() => tester
        .widget<AnimatedOpacity>(find.descendant(of: button('Close'), matching: find.byType(AnimatedOpacity)))
        .opacity;
    await tester.pumpWidget(screen(true));
    expect(opacity(), 1);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(opacity(), 0);
    await tester.tap(button('Close'));
    expect(calls.last, 'close', reason: 'still a button');

    await tester.pumpWidget(screen(false)); // Closed while lean.
    await tester.pump();
    expect(opacity(), 1);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.linux]) {
    on(platform, 'nothing changes on ${platform.name}', (tester) async {
      await tester.pumpWidget(app());
      expect(button('Close'), findsNothing);
      expect(seen!.top, 0);
      expect(calls, isEmpty);
    });
  }

  on(TargetPlatform.windows, 'nor on the TV', (tester) async {
    debugTvOverride = true;
    addTearDown(() => debugTvOverride = null);
    await tester.pumpWidget(app());
    expect(button('Close'), findsNothing);
    expect(seen!.top, 0);
  });

  group('in the app', () {
    Future<Harness> pump(WidgetTester tester, {Size size = const Size(1440, 900), bool tourSeen = true}) =>
        pumpSonar(tester, size: size, devicePixelRatio: 1, padding: FakeViewPadding.zero, tourSeen: tourSeen);

    /// Nothing to click on the page is under the strip.
    void expectClear(WidgetTester tester, String screen) {
      final buttons = find.byWidgetPredicate((w) => w is IconButton || w is InkWell || w is TextField);
      for (final e in buttons.hitTestable().evaluate()) {
        final box = e.renderObject! as RenderBox;
        final top = box.localToGlobal(Offset.zero).dy;
        expect(top, greaterThanOrEqualTo(windowStripHeight), reason: '$screen: ${e.widget}');
      }
    }

    for (final (name, size) in [('wide', const Size(1440, 900)), ('narrow', const Size(420, 800))]) {
      on(TargetPlatform.windows, 'every screen keeps its controls clear of the strip ($name)', (tester) async {
        final h = await pump(tester, size: size);
        for (final at in [
          '/home',
          '/search',
          '/library',
          '/home/settings',
          '/home/album/al1',
          '/home/artist/ar1',
          '/home/genre/Rock',
          '/queue',
          '/now-playing',
        ]) {
          h.router.go(at);
          await h.settle(4);
          expectClear(tester, at);
        }
        await h.close();
      });
    }

    on(TargetPlatform.windows, 'lean-back over a scene darkens the strip like the rest, until it closes', (
      tester,
    ) async {
      final h = await pump(tester);
      await tester.runAsync(() => h.container.read(sceneSettingProvider.notifier).set('lavaLamp'));
      h.router.push('/now-playing');
      await h.settle(4);
      await tester.pump(leanBackIdle + const Duration(milliseconds: 100));
      await tester.pump(leanBackFade + const Duration(milliseconds: 100));
      expect(windowButtonsFaded.value, isTrue);
      final wash = find.byKey(const ValueKey('np-scene-wash'));
      expect(tester.getRect(wash), const Rect.fromLTWH(0, 0, 1440, 900));
      expect(
        tester.widget<AnimatedOpacity>(find.ancestor(of: wash, matching: find.byType(AnimatedOpacity)).first).opacity,
        1,
      );
      h.router.pop();
      await h.settle(4);
      expect(windowButtonsFaded.value, isFalse);
      await h.close();
    });

    on(TargetPlatform.windows, 'they work during the guided tour', (tester) async {
      final h = await pump(tester, tourSeen: false);
      await h.settle(10);
      expect(find.byKey(const ValueKey('tour-bubble')), findsOneWidget);
      final step = h.container.read(guidedTourProvider);
      await tester.tap(button('Minimize'));
      await tester.pump();
      expect(calls.last, 'minimize');
      expect(h.container.read(guidedTourProvider), step, reason: 'the tour stays where it was');
      await h.close();
    });
  });
}
