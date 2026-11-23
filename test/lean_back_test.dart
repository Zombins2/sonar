// Lean-back on big screens: with music playing and nothing pressed, Now
// Playing shows only the music; any key, mouse move or touch brings the
// controls back.
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/core/platform.dart';
import 'package:sonar/ui/screens/lean_back.dart';

import 'visual/harness.dart';

/// The remote's Back, as the TV handles it (see tv_remote_test.dart).
Future<void> back(WidgetTester tester) async {
  final taken = await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  if (!taken) {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/navigation',
      const JSONMethodCodec().encodeMethodCall(const MethodCall('popRoute')),
      (_) {},
    );
  }
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  group('Now Playing on the TV', () {
    Future<Harness> open(WidgetTester tester) async {
      debugTvOverride = true;
      addTearDown(() => debugTvOverride = null);
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final h = await pumpSonar(
        tester,
        size: const Size(1920, 1080),
        devicePixelRatio: 1.6,
        padding: FakeViewPadding.zero,
      );
      h.router.go('/home');
      await h.settle(4);
      h.router.push('/now-playing');
      await h.settle(4);
      return h;
    }

    double shown(WidgetTester tester) => tester
        .widget<Opacity>(find.descendant(of: find.byKey(const ValueKey('np-controls')), matching: find.byType(Opacity)))
        .opacity;
    double art(WidgetTester tester) => tester.getSize(find.byKey(const ValueKey('np-art'))).width;
    double side(WidgetTester tester) => tester.getSize(find.byKey(const ValueKey('np-side'))).width;

    Future<void> idle(WidgetTester tester) async {
      await tester.pump(leanBackIdle + const Duration(milliseconds: 100));
      await tester.pump(leanBackFade + const Duration(milliseconds: 100));
    }

    testWidgets('leans back after a while: controls gone, a bigger cover', (tester) async {
      final h = await open(tester);
      expect(shown(tester), 1);
      final before = art(tester);
      expect(side(tester), greaterThan(0), reason: 'what is up next, beside the cover');
      await idle(tester);
      expect(shown(tester), 0);
      // More than the top bar's room: the seek bar's and buttons' too.
      expect(art(tester), greaterThan(before + 120), reason: 'the cover takes the room');
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('np-controls')),
          matching: find.byIcon(Icons.favorite_border_rounded),
        ),
        findsOneWidget,
        reason: 'the heart is a control too: on the TV it sits with the buttons, folded away with them',
      );
      expect(side(tester), greaterThan(0), reason: 'the lyrics stay, larger');
      await h.close();
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('with "Up next" showing, the side folds away and the cover moves to the middle', (tester) async {
      final h = await open(tester);
      await tester.tap(find.text('Up next'));
      await tester.pump();
      final wide = tester.getCenter(find.byKey(const ValueKey('np-art'))).dx;
      await idle(tester);
      expect(side(tester), 0);
      expect(tester.getCenter(find.byKey(const ValueKey('np-art'))).dx, greaterThan(wide + 100));
      await h.close();
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('the key that wakes it does only that', (tester) async {
      final h = await open(tester);
      final play = find.byIcon(Icons.pause_rounded).last;
      Focus.of(tester.element(play)).requestFocus();
      await tester.pump();
      final focus = FocusManager.instance.primaryFocus;
      await idle(tester);
      expect(shown(tester), 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.pump(leanBackFade + const Duration(milliseconds: 100));
      expect(shown(tester), 1);
      expect(FocusManager.instance.primaryFocus, focus, reason: 'Right only woke it; the highlight is where it was');
      expect(h.router.state.matchedLocation, '/now-playing');
      await h.close();
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('Back still goes back while leaning back', (tester) async {
      final h = await open(tester);
      await idle(tester);
      await back(tester);
      expect(h.router.state.matchedLocation, '/home');
      await h.close();
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('not while a menu is open over it', (tester) async {
      final h = await open(tester);
      await tester.tap(find.byIcon(Icons.bedtime_outlined).first); // The sleep timer's sheet.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await idle(tester);
      expect(shown(tester), 1);
      await h.close();
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('pressing keys keeps the controls up', (tester) async {
      final h = await open(tester);
      for (var i = 0; i < 3; i++) {
        await tester.pump(leanBackIdle - const Duration(seconds: 2));
        await tester.pump(leanBackFade);
        expect(shown(tester), 1, reason: 'never faded, press ${i + 1}');
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      }
      await h.close();
      debugDefaultTargetPlatformOverride = null;
    });
  });

  group('lean-back on its own', () {
    Future<ValueNotifier<bool>> pump(WidgetTester tester, {required bool active}) async {
      final lean = ValueNotifier(false);
      await tester.pumpWidget(
        MaterialApp(
          home: LeanBack(
            active: active,
            builder: (_, l) {
              lean.value = l;
              return const Scaffold(body: SizedBox.expand());
            },
          ),
        ),
      );
      return lean;
    }

    testWidgets('never while paused', (tester) async {
      final lean = await pump(tester, active: false);
      await tester.pump(leanBackIdle * 2);
      expect(lean.value, isFalse);
    });

    testWidgets('a mouse move brings the controls back', (tester) async {
      final lean = await pump(tester, active: true);
      await tester.pump(leanBackIdle + const Duration(milliseconds: 100));
      expect(lean.value, isTrue);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(10, 10));
      await mouse.moveTo(const Offset(40, 40));
      await tester.pump();
      expect(lean.value, isFalse);
      await mouse.removePointer();
    });

    testWidgets('the media keys act without waking it', (tester) async {
      final lean = await pump(tester, active: true);
      await tester.pump(leanBackIdle + const Duration(milliseconds: 100));
      final taken = await tester.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);
      await tester.pump();
      expect(taken, isFalse, reason: 'left for the player');
      expect(lean.value, isTrue);
    });
  });
}
