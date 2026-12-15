// The guided tour on a phone, a PC and the TV, every stop saved as
// build/screens/guide_<device>_<n>_<target>.png.
//
//   flutter test test/visual/guided_tour_screens_test.dart --dart-define=SCREENSHOTS=true
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/core/platform.dart';
import 'package:sonar/core/theme.dart';
import 'package:sonar/ui/guided_tour.dart';

import 'harness.dart';

Future<void> _walk(WidgetTester tester, Harness h, String device) async {
  await h.settle(10); // It starts once the app has looked for Get music.
  final tour = h.container.read(guidedTourProvider.notifier);
  expect(h.container.read(guidedTourProvider), 0);
  final count = tour.steps.length;
  for (var i = 0; i < count; i++) {
    await h.shot('guide_${device}_${i + 1}_${tour.steps[i].target ?? 'tip'}', pixelRatio: 1);
    expect(find.text(tour.steps[i].title), findsWidgets);
    if (i < count - 1) await tester.tap(find.byKey(const ValueKey('tour-next')));
  }
  expect(h.offFont, isEmpty, reason: 'text not in ${SonarFonts.family}');
  await h.close();
}

void main() {
  testWidgets('render the guided tour on a phone', skip: !screenshotsEnabled, (tester) async {
    final h = await pumpSonar(tester, tourSeen: false);
    await _walk(tester, h, 'phone');
  });

  testWidgets('render the guided tour on a PC', skip: !screenshotsEnabled, (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final h = await pumpSonar(
      tester,
      tourSeen: false,
      size: const Size(1440, 900),
      devicePixelRatio: 1,
      padding: FakeViewPadding.zero,
    );
    await _walk(tester, h, 'pc');
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('render the guided tour on the TV', skip: !screenshotsEnabled, (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    debugTvOverride = true;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      debugTvOverride = null;
    });
    final h = await pumpSonar(
      tester,
      tourSeen: false,
      size: const Size(1920, 1080),
      devicePixelRatio: 1.6,
      padding: FakeViewPadding.zero,
    );
    await _walk(tester, h, 'tv');
    debugDefaultTargetPlatformOverride = null;
    debugTvOverride = null;
  });
}
