// "Made for you" as the app wires it: Discover's songs reach the mixes, and
// pulling Home down gives a new round of mixes.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/data/db/database.dart';
import 'package:sonar/data/discovery.dart';
import 'package:sonar/data/made_mixes.dart';
import 'package:sonar/data/subsonic/models.dart';
import 'package:sonar/data/subsonic/subsonic_client.dart';
import 'package:sonar/state/mix_providers.dart';
import 'package:sonar/state/providers.dart';

import 'support/fake_server.dart';
import 'visual/harness.dart';

Song _s(String id, String artist, {String? artistId}) => Song(id: id, title: id, artist: artist, artistId: artistId);

/// The library: reggae last played in the morning, gospel in the evening,
/// all from the 2020s.
final _songs = [
  for (var i = 0; i < 14; i++)
    Song(
      id: 'm$i',
      title: 'm$i',
      artist: 'Morning ${i % 4}',
      genres: const ['Reggae'],
      year: 2021,
      playCount: 3,
      played: DateTime(2026, 12, 9, 8).toUtc(),
    ),
  for (var i = 0; i < 14; i++)
    Song(
      id: 'e$i',
      title: 'e$i',
      artist: 'Evening ${i % 4}',
      genres: const ['Gospel'],
      year: 2022,
      playCount: 2,
      played: DateTime(2026, 12, 9, 19).toUtc(),
    ),
];

/// Every artist's top songs are their own; similar songs are others'.
class _Library implements HttpClientAdapter {
  _Library({this.libraryDown = false});

  /// Searching the library fails (the themed mixes can't be made).
  final bool libraryDown;

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? _, Future<void>? _) async {
    final q = o.uri.queryParameters;
    if (o.uri.pathSegments.last == 'search3' && libraryDown) return ResponseBody.fromString('down', 503);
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
      'search3' => {
        'searchResult3': {
          'song': [
            if (q['songOffset'] == '0') ..._songs.map((s) => s.toJson()),
          ],
        },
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

  ProviderContainer container({bool libraryDown = false}) {
    final c = ProviderContainer(
      overrides: [
        clientProvider.overrideWithValue(
          SubsonicClient(testCreds, dio: Dio()..httpClientAdapter = _Library(libraryDown: libraryDown)),
        ),
        dbProvider.overrideWithValue(AppDatabase(NativeDatabase.memory())),
        clockProvider.overrideWithValue(() => DateTime(2026, 12, 10, 9)),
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

  test("Home's mixes: the morning's first, then genres and a decade, then artists", () async {
    final c = container();
    final ids = [for (final m in await c.read(madeForYouProvider.future)) m.id];
    expect(ids.first, 'time:morning');
    expect(ids.sublist(1, 3), unorderedEquals(['genre:reggae', 'genre:gospel']));
    expect(ids[3], 'decade:2020');
    expect(ids.skip(4), hasLength(5));
    expect(ids.skip(4).every((id) => id.startsWith('a')), isTrue, reason: 'artist ids');

    final morning = await c.read(mixProvider('time:morning').future);
    expect(morning.map((s) => s.id).where((id) => id.startsWith('m')), hasLength(14));
    expect(morning.where((s) => s.id.startsWith('e')), isEmpty, reason: 'gospel is played in the evening');
  });

  test("the library can't be read: the artist mixes still show", () async {
    final c = container(libraryDown: true);
    final ids = [for (final m in await c.read(madeForYouProvider.future)) m.id];
    expect(ids, hasLength(5));
    expect(ids.every((id) => !isThemedMix(id)), isTrue);
  });

  testWidgets("a themed mix opens from Home with its own name", (tester) async {
    final h = await pumpSonar(tester);
    h.router.go('/home');
    await h.settle(4);
    expect(find.text('Morning'), findsOneWidget);
    await tester.tap(find.text('Morning'));
    await h.settle(4);
    expect(find.text('Morning mix'), findsWidgets);
    expect(h.router.state.pathParameters['id'], 'time:morning');
    final songs = await h.container.read(mixProvider('time:morning').future);
    expect(songs, isNotEmpty);
    expect(find.text(songs.first.title), findsWidgets);
    await h.close();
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
