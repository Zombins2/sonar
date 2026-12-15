// Discover with songs to try, for tests that need it switched on.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sonar/connect/connect_client.dart';
import 'package:sonar/data/deezer/deezer_client.dart';
import 'package:sonar/data/discover/discover.dart';
import 'package:sonar/data/musicbrainz/musicbrainz_client.dart';
import 'package:sonar/data/soulbeet/soulbeet_client.dart';
import 'package:sonar/data/soulbeet/soulbeet_downloads.dart';
import 'package:sonar/data/subsonic/models.dart';
import 'package:sonar/state/soulbeet_providers.dart';

import 'fake_library.dart';

const discoverTracks = [
  ('Country Road', 'Toots & The Maytals', 'Funky Kingston'),
  ('No Weapon', 'Fred Hammond', 'Pages of Life'),
  ('Never Would Have Made It', 'Marvin Sapp', 'Thirsty'),
  ('Police and Thieves', 'Junior Murvin', 'Police and Thieves'),
  ('Satta Massagana', 'The Abyssinians', 'Satta Massagana'),
  ('Marcus Garvey', 'Burning Spear', 'Marcus Garvey'),
];

/// Discover with six songs to try, as the server would list them.
Discover seededDiscover() {
  final dl = SoulbeetDownloads(
    client: SoulbeetClient(base: Uri.parse('http://127.0.0.1:9'), username: 'me', password: 'x'),
  );
  final d = Discover(
    library: () => throw UnimplementedError(),
    server: () async => throw const ConnectUnavailable('not here'),
    keepSongs: (ids) async => DiscoverResult(ids, const {}),
    removeSongs: (ids) async => DiscoverResult(ids, const {}),
    downloads: dl,
    deezer: DeezerClient(base: 'http://127.0.0.1:9'),
    musicBrainz: MusicBrainzClient(),
    played: () async => const [],
    read: () async => null,
    write: (_) async {},
    onFolders: (_) {},
    hidden: {},
  );
  d
    ..available = true
    ..libraryId = '2'
    ..note = DiscoverNote.added
    ..songs = [
      for (final (i, (title, artist, album)) in discoverTracks.indexed)
        Song.fromJson({
          ...FakeLibrary.song(i, 0),
          'id': 'd$i',
          'title': title,
          'artist': artist,
          'album': album,
          'size': (28 + i * 3) << 20,
        }),
    ];
  return d;
}

List<Override> discoverOverrides(Discover d) => [
  soulbeetAvailableProvider.overrideWithValue(true),
  discoverProvider.overrideWith((_) => d),
];
