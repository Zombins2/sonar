// Taking over another device's queue: when it can't be loaded, what's
// playing here carries on, and the queue shown is still the one playing.
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/audio/playback_source.dart';

import 'support/player_harness.dart';

void main() {
  final harness = PlayerHarness();
  setUp(harness.setUp);
  tearDown(harness.tearDown);

  test("a queue that can't be loaded leaves the one playing as it was", () async {
    final here = [testSong('a'), testSong('b'), testSong('c')];
    final h = await harness.start(here, source: const PlaybackSource(SourceKind.album, 'al1', 'Here'));
    h.bitrateResolver = () async => throw StateError('no stream settings');

    await h.loadQueueSnapshot({
      'songs': [testSong('x').toJson(), testSong('y').toJson()],
      'index': 1,
      'source': const PlaybackSource(SourceKind.album, 'al2', 'There').toJson(),
    }, play: true);

    expect(h.queue.value.map((m) => m.id), ['a', 'b', 'c']);
    expect(h.mediaItem.value?.id, 'a');
    expect(h.queueSnapshot()!['songs'], [for (final s in here) s.toJson()], reason: 'what another device would take');
    expect(h.customState.value, const PlaybackSource(SourceKind.album, 'al1', 'Here'));
  });

  test('a queue that loads replaces it', () async {
    final h = await harness.start([testSong('a'), testSong('b')]);
    await h.loadQueueSnapshot({
      'songs': [testSong('x').toJson(), testSong('y').toJson()],
      'index': 1,
    }, play: false);
    expect(h.queue.value.map((m) => m.id), ['x', 'y']);
  });
}
