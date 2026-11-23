import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:just_audio_tizen/just_audio_tizen.dart';

import 'fake_tv.dart';

Uri song(int n) => Uri.parse('https://music.test/rest/stream?id=$n');
AudioSource src(int n) => AudioSource.uri(song(n));

/// Every song is 300 ms long, unless it's song 9 (2 s).
Duration lengthOf(String url) => Duration(milliseconds: url.endsWith('id=9') ? 2000 : 300);

Future<void> until(bool Function() ok, {Duration timeout = const Duration(seconds: 3)}) async {
  final end = DateTime.now().add(timeout);
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeTv tv;
  late List<AudioPlayer> made;

  AudioPlayer newPlayer() {
    final p = AudioPlayer(handleInterruptions: false, handleAudioSessionActivation: false);
    made.add(p);
    return p;
  }

  /// The TV player behind [p]. just_audio keeps its player ids private, so
  /// players are matched to TV players in the order they first loaded; call
  /// this after [p]'s first load, in the order the players loaded.
  final matched = <AudioPlayer, FakeTvPlayer>{};
  FakeTvPlayer tvOf(AudioPlayer p) =>
      matched[p] ??= tv.players.values.firstWhere((t) => !matched.values.contains(t));

  setUp(() {
    tv = FakeTv(lengthOf);
    made = [];
    matched.clear();
    JustAudioPlatform.instance = JustAudioTizen(backend: tv);
    TizenAudioPlayer.openTimeout = const Duration(seconds: 2);
    TizenAudioPlayer.positionCheck = const Duration(seconds: 1);
  });

  tearDown(() async {
    for (final p in made) {
      await p.dispose();
    }
  });

  List<String> opens(FakeTvPlayer t) => [for (final l in t.log) if (l.startsWith('open ')) l.substring(5)];

  test('plays a queue through, one item after another, then ends', () async {
    final p = newPlayer();
    await p.setAudioSources([src(1), src(2), src(3)]);
    unawaited(p.play());
    await p.processingStateStream.firstWhere((s) => s == ProcessingState.completed).timeout(const Duration(seconds: 3));
    final t = tvOf(p);
    expect(opens(t), [for (final n in [1, 2, 3]) song(n).toString()]);
    expect(p.currentIndex, 2);
    expect(t.playing, isFalse);
  });

  test('opens the asked item at the asked position, with its length', () async {
    final p = newPlayer();
    final d = await p.setAudioSources(
      [src(1), src(9)],
      initialIndex: 1,
      initialPosition: const Duration(milliseconds: 700),
    );
    final t = tvOf(p);
    expect(opens(t), [song(9).toString()]);
    expect(t.log, contains('seek 700'));
    expect(t.position, const Duration(milliseconds: 700));
    expect(p.currentIndex, 1);
    expect(d, const Duration(seconds: 2));
    expect(p.processingState, ProcessingState.ready);
  });

  test('seeking to another item opens it there; within an item it only seeks', () async {
    final p = newPlayer();
    await p.setAudioSources([src(1), src(9), src(3)]);
    final t = tvOf(p);
    await p.seek(const Duration(milliseconds: 500), index: 1);
    expect(opens(t).last, song(9).toString());
    expect(t.position, const Duration(milliseconds: 500));
    expect(p.currentIndex, 1);

    final openCount = opens(t).length;
    await p.seek(const Duration(milliseconds: 1200));
    expect(opens(t).length, openCount, reason: 'same item: no reopening');
    expect(t.log.last, 'seek 1200');
    expect(p.position, const Duration(milliseconds: 1200));
  });

  test('pause pauses the TV, and play() returns', () async {
    final p = newPlayer();
    await p.setAudioSources([src(9)]);
    var returned = false;
    unawaited(p.play().then((_) => returned = true));
    final t = tvOf(p);
    await until(() => t.playing);
    await p.pause();
    expect(t.playing, isFalse);
    expect(t.log.last, 'pause');
    await until(() => returned);
    expect(p.playing, isFalse);
  });

  test('repeat one plays the same item again', () async {
    final p = newPlayer();
    await p.setAudioSources([src(1), src(2)]);
    await p.setLoopMode(LoopMode.one);
    unawaited(p.play());
    final t = tvOf(p);
    await until(() => opens(t).length >= 3);
    expect(opens(t).take(3), List.filled(3, song(1).toString()));
    expect(p.currentIndex, 0);
  });

  test('repeat all goes back to the first item after the last', () async {
    final p = newPlayer();
    await p.setAudioSources([src(1), src(2)]);
    await p.setLoopMode(LoopMode.all);
    unawaited(p.play());
    final t = tvOf(p);
    await until(() => opens(t).length >= 3);
    expect(opens(t).take(3), [song(1), song(2), song(1)].map((u) => u.toString()));
    expect(p.processingState, isNot(ProcessingState.completed));
  });

  test('queue edits around the playing item keep it playing', () async {
    final p = newPlayer();
    await p.setAudioSources([src(9), src(9), src(9)], initialIndex: 1);
    final t = tvOf(p);
    final openCount = opens(t).length;

    await p.insertAudioSource(0, src(2));
    expect(p.currentIndex, 2, reason: 'an item added before it moves it down');
    await p.removeAudioSourceAt(0);
    expect(p.currentIndex, 1, reason: 'an item removed before it moves it up');
    await p.insertAudioSource(3, src(3));
    expect(p.currentIndex, 1, reason: 'an item added after it changes nothing');
    await p.moveAudioSource(1, 3);
    expect(p.currentIndex, 3, reason: 'moving the item itself follows it');
    await p.moveAudioSource(0, 3);
    expect(p.currentIndex, 2, reason: 'moving an earlier item past it moves it up');
    expect(opens(t).length, openCount, reason: 'nothing reopened');
  });

  test('removing the playing item opens the one now in its place', () async {
    final p = newPlayer();
    await p.setAudioSources([src(1), src(9), src(3)], initialIndex: 1);
    final t = tvOf(p);
    await p.removeAudioSourceAt(1);
    await until(() => opens(t).last == song(3).toString());
    expect(p.currentIndex, 1);
  });

  test("a stream the TV can't open fails the load", () async {
    tv.broken.add(song(2).toString());
    final p = newPlayer();
    await expectLater(p.setAudioSources([src(2)]), throwsA(isA<PlayerException>()));
  });

  test("an item the TV can't open later in the queue is reported as an error", () async {
    tv.broken.add(song(2).toString());
    final p = newPlayer();
    final errors = <PlayerException>[];
    p.errorStream.listen(errors.add);
    await p.setAudioSources([src(1), src(2)]);
    unawaited(p.play().catchError((_) {}));
    await until(() => errors.isNotEmpty);
    expect(errors.single.code, TizenAudioPlayer.errorOpen);
    expect(errors.single.index, 1);
  });

  test('a second skip while the first item is still opening is not lost', () async {
    tv.openDelay = const Duration(milliseconds: 150);
    final p = newPlayer();
    await p.setAudioSources([src(1), src(9), src(9)]);
    final t = tvOf(p);
    final first = p.seek(Duration.zero, index: 1);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await p.seek(Duration.zero, index: 2);
    await first.timeout(const Duration(milliseconds: 500), onTimeout: () => fail('the first skip hung'));
    expect(p.currentIndex, 2);
    expect(opens(t).last, song(9).toString());
    expect(opens(t).length, 3);
    await until(() => p.processingState == ProcessingState.ready);
  });

  test('the TV pausing for another app shows as paused', () async {
    final p = newPlayer();
    await p.setAudioSources([src(9)]);
    unawaited(p.play());
    final t = tvOf(p);
    await until(() => t.playing);
    t.interrupt();
    await until(() => !p.playing);
  });

  test('position is corrected from the TV when it drifts', () async {
    TizenAudioPlayer.positionCheck = const Duration(milliseconds: 30);
    final p = newPlayer();
    await p.setAudioSources([src(9)]);
    unawaited(p.play());
    final t = tvOf(p);
    await until(() => t.playing);
    t.skew = const Duration(milliseconds: 900);
    await until(() => p.position - t.position > const Duration(milliseconds: 700));
  });

  test('a play that comes while an item is opening still starts it', () async {
    tv.openDelay = const Duration(milliseconds: 120);
    final platform = JustAudioTizen(backend: tv);
    final player = await platform.init(InitRequest(id: 'direct'));
    final loading = player.load(
      LoadRequest(
        audioSourceMessage: ProgressiveAudioSourceMessage(id: 'a', uri: song(9).toString()),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 40));
    unawaited(player.play(PlayRequest()));
    await loading;
    await until(() => tv['direct'].playing);
    await platform.disposePlayer(DisposePlayerRequest(id: 'direct'));
    expect(tv['direct'].disposed, isTrue);
  });

  test('two players play side by side, each on its own TV player', () async {
    final a = newPlayer(), b = newPlayer();
    await a.setAudioSources([src(9)]);
    await b.setAudioSources([src(9)]);
    await a.setVolume(0.25);
    await b.setVolume(0.75);
    expect(tvOf(a), isNot(same(tvOf(b))));
    expect(tvOf(a).log, contains('volume 0.25'));
    expect(tvOf(b).log, contains('volume 0.75'));
    expect(tvOf(a).log, isNot(contains('volume 0.75')));
  });

  test('disposing the player frees its TV player', () async {
    final p = newPlayer();
    await p.setAudioSources([src(1)]);
    final t = tvOf(p);
    made.remove(p);
    await p.dispose();
    await until(() => t.disposed);
  });
}
