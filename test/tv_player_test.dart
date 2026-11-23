// The player on the TV: leaving the screen pauses the music.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/core/platform.dart';

import 'support/player_harness.dart';

void main() {
  group('leaving the screen', () {
    final p = PlayerHarness();
    // What the TV sends when Sonar leaves the screen or comes back; Flutter
    // fills in the steps between (inactive, hidden).
    Future<void> lifecycle(String state) => TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage('flutter/lifecycle', const StringCodec().encodeMessage(state), (_) {});
    Future<void> leave() => lifecycle('AppLifecycleState.paused');

    tearDown(() async {
      await lifecycle('AppLifecycleState.resumed'); // Back in front for the next test.
      debugTvOverride = null;
      await p.tearDown();
    });

    test('on the TV, pauses (Home, another app, closing Sonar)', () async {
      p.setUp();
      debugTvOverride = true;
      await lifecycle('AppLifecycleState.resumed'); // Sonar on screen, as it starts on the TV.
      await p.start([testSong('a'), testSong('b')]);
      final player = p.platform.players.first;
      expect(player.playing, isTrue);
      await leave();
      await waitFor(() => !player.playing, timeout: const Duration(seconds: 2));
    });

    test('on the TV, also when the TV closes Sonar outright', () async {
      p.setUp();
      debugTvOverride = true;
      await lifecycle('AppLifecycleState.resumed');
      await p.start([testSong('a'), testSong('b')]);
      final player = p.platform.players.first;
      await lifecycle('AppLifecycleState.detached');
      await waitFor(() => !player.playing, timeout: const Duration(seconds: 2));
    });

    test('on the TV, no crossfade: one player, and each song plays into the next', () async {
      p.setUp();
      debugTvOverride = true;
      await lifecycle('AppLifecycleState.resumed');
      final h = await p.start([testSong('a'), testSong('b')], crossfade: 4);
      // Inside the window where a crossfade would load the next song on a
      // second player (a Samsung TV stops the first when that happens).
      await h.seek(const Duration(seconds: 13, milliseconds: 400));
      await waitFor(() => h.currentSong?.id == 'b', timeout: const Duration(seconds: 10));
      expect(p.platform.players, hasLength(1), reason: 'never a second player');
      expect(p.platform.players.first.playing, isTrue);
    });

    test('on a PC, the same song crossfades on a second player', () async {
      p.setUp();
      debugTvOverride = false;
      final h = await p.start([testSong('a'), testSong('b')], crossfade: 4);
      await h.seek(const Duration(seconds: 13, milliseconds: 400));
      await waitFor(() => h.currentSong?.id == 'b', timeout: const Duration(seconds: 10));
      expect(p.platform.players.length, greaterThan(1));
    });

    test('on a phone or PC, keeps playing (lock screen and media keys stop it there)', () async {
      p.setUp();
      debugTvOverride = false;
      await lifecycle('AppLifecycleState.resumed');
      await p.start([testSong('a'), testSong('b')]);
      final player = p.platform.players.first;
      await leave();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(player.playing, isTrue);
    });
  });
}
