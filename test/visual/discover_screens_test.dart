// Discover's screens, saved as build/screens/d*.png.
//
//   flutter test test/visual --dart-define=SCREENSHOTS=true
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/data/discover/discover.dart';
import 'package:sonar/state/soulbeet_providers.dart';

import 'fake_discover.dart';
import 'harness.dart';

void main() {
  testWidgets('render Discover on the phone', skip: !screenshotsEnabled, (tester) async {
    final d = seededDiscover();
    final h = await pumpSonar(tester, extra: (_) => discoverOverrides(d));
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    await container.read(discoverSettingsProvider.notifier).set(const DiscoverSettings(on: true));

    h.router.go('/home');
    await h.settle();
    await tester.drag(find.byType(CustomScrollView).first, const Offset(0, -450));
    await h.shot('d01_home_discover_row');
    expect(find.text('Keep or remove'), findsOneWidget);

    h.router.push('/home/discover');
    await h.shot('d02_discover');
    expect(find.text('Country Road'), findsOneWidget);
    expect(find.byTooltip('Keep: add to your library'), findsNWidgets(discoverTracks.length));

    await tester.tap(find.byTooltip('Remove from your server').first);
    await h.shot('d03_discover_removed_undo');
    expect(find.text('Undo'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await h.settle();

    h.router.go('/settings');
    await h.settle();
    await tester.drag(find.byType(ListView).first, const Offset(0, -1400));
    await h.shot('d04_settings_discover');
    expect(find.text('Download songs to try'), findsOneWidget);
    await h.close();
  });

  testWidgets('render Discover on the PC', skip: !screenshotsEnabled, (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final d = seededDiscover();
    final h = await pumpSonar(
      tester,
      size: const Size(1440, 900),
      devicePixelRatio: 1,
      padding: FakeViewPadding.zero,
      extra: (_) => discoverOverrides(d),
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    await container.read(discoverSettingsProvider.notifier).set(const DiscoverSettings(on: true));
    h.router.go('/home');
    await h.settle();
    await tester.tap(find.text('Discover').first);
    await h.shot('d05_pc_discover', pixelRatio: 1);
    expect(find.text('Marcus Garvey'), findsWidgets);
    await h.close();
    debugDefaultTargetPlatformOverride = null; // Checked before tear-downs run.
  });
}
