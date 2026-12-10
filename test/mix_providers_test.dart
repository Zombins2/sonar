// "Made for you" as the app wires it: Discover's songs reach the mixes, and
// pulling Home down gives a new round of mixes.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/data/discovery.dart';
import 'package:sonar/data/subsonic/models.dart';
import 'package:sonar/data/subsonic/subsonic_client.dart';
import 'package:sonar/state/mix_providers.dart';
import 'package:sonar/state/providers.dart';

import 'support/fake_server.dart';
import 'visual/harness.dart';

Song _s(String id, String artist, {String? artistId}) => Song(id: id, title: id, artist: artist, artistId: artistId);

/// Every artist's top songs are their own; similar songs are others'.
class _Library implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? _, Future<void>? _) async {
    final q = o.uri.queryParameters;
    Map<String, Object?> songs(String key, List<Song> s) => {
      key: {'song': s.map((x) => x.toJson()).toList()},
    };
    final body = switch (o.uri.pathSegments.last) {
      'getTopSongs' => songs('topSongs', [for (var i = 0; i < 20; i++) _s('${q['artist']}-$i', q['artist']!)]),
      'getSimilarSongs2' => songs('similarSongs2', [
        for (var i = 0; i < 60; i++) _s('o$i', 'Other ${i % 6}', artistId: 'x${i % 6}'),
      ]),
      // A mix from an earlier round: its artist is looked up.
      'getArtist' => {
        'artist': {'id': q['id'], 'name': q['id']!.toUpperCase()},
      },
      _ => <String, Object?>{},
    };
    return ResponseBody.fromString(
      jsonEncode({
        'subsonic-response': {'status': 'ok', ...body},
      }),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  final top = [for (var i = 0; i < 12; i++) MixSeed(artistId: 'a$i', artist: 'A$i')];
  final tried = [_s('d1', 'Fern Hill'), _s('d2', 'Fern Hill'), _s('d3', 'Far Away')];

  ProviderContainer container() {
    final c = ProviderContainer(
      overrides: [
        clientProvider.overrideWithValue(SubsonicClient(testCreds, dio: Dio()..httpClientAdapter = _Library())),
        topArtistsProvider.overrideWith((_) async => top),
        discoverSongsProvider.overrideWithValue(tried),
        mixRelatedProvider.overrideWith((_, artist) async => {'fernhill'}),
        mixRoundProvider.overrideWith((_) => 0),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  test("a mix has Discover's songs by artists like its own", () async {
    final c = container();
    final seed = (await c.read(mixSeedsProvider.future)).first;
    final mix = await c.read(mixProvider(seed.artistId).future);
    expect(mix.map((s) => s.id), containsAll(['d1', 'd2']));
    expect(mix.map((s) => s.id), isNot(contains('d3')), reason: 'Far Away is no one like it');
  });

  test('a new round: other artists, and a new mix for the same artist', () async {
    final c = container();
    final first = await c.read(mixSeedsProvider.future);
    final before = await c.read(mixProvider('a0').future);
    c.read(mixRoundProvider.notifier).state++;
    final next = await c.read(mixSeedsProvider.future);
    expect(next.map((s) => s.artistId).toSet(), isNot(first.map((s) => s.artistId).toSet()));
    final after = await c.read(mixProvider('a0').future);
    expect(after.map((s) => s.id).toList(), isNot(before.map((s) => s.id).toList()));
  });

  test("Discover's songs join a mix when they first arrive; keeping one later doesn't reshuffle it", () async {
    final songs = StateProvider<List<Song>>((_) => const []);
    final c = ProviderContainer(
      overrides: [
        clientProvider.overrideWithValue(SubsonicClient(testCreds, dio: Dio()..httpClientAdapter = _Library())),
        topArtistsProvider.overrideWith((_) async => top),
        discoverSongsProvider.overrideWith((ref) => ref.watch(songs)),
        mixRelatedProvider.overrideWith((_, artist) async => {'fernhill'}),
        mixRoundProvider.overrideWith((_) => 0),
      ],
    );
    addTearDown(c.dispose);
    final sub = c.listen(mixProvider('a0'), (_, _) {});
    addTearDown(sub.close);
    List<String> ids(List<Song> m) => [for (final s in m) s.id];
    final before = ids(await c.read(mixProvider('a0').future));
    expect(before, isNot(contains('d1')));

    c.read(songs.notifier).state = tried;
    final arrived = ids(await c.read(mixProvider('a0').future));
    expect(arrived, containsAll(['d1', 'd2']), reason: 'Discover loads after the mixes');

    c.read(songs.notifier).state = [tried[0], tried[2]]; // d2 kept
    expect(ids(await c.read(mixProvider('a0').future)), arrived, reason: 'the same mix, not a reshuffle');
  });

  testWidgets('pulling Home down moves to a new round of mixes', (tester) async {
    final h = await pumpSonar(tester);
    h.router.go('/home');
    await h.settle(4);
    expect(h.container.read(mixRoundProvider), 0);
    final refresh = tester.state<RefreshIndicatorState>(find.byType(RefreshIndicator).first);
    unawaited(refresh.show());
    await h.settle(4);
    expect(h.container.read(mixRoundProvider), 1);
    await h.close();
  });
}
