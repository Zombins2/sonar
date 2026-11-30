import 'dart:async';
import 'dart:math' as math;

import '../deezer/deezer_client.dart';
import '../musicbrainz/musicbrainz_client.dart';
import 'soulbeet_models.dart';

/// The search is an artist's name: their card, at the top.
class TopArtist {
  const TopArtist(this.name, this.cover, {this.picture});

  /// "Ye (Kanye West)": as MusicBrainz names them, and as searched.
  final String name;

  /// Their most listened album, for its cover.
  final SbAlbum? cover;

  /// Their photo, when Deezer found them.
  final Uri? picture;
}

/// Where a search's results came from.
enum GetMusicSource { deezer, musicBrainz }

/// What a Get music search found, part by part. A search fills in as each
/// part comes back, and is [done] once they all have.
///
/// Each list is in order of how many people listen to it on ListenBrainz.
/// [isFiller] marks what hardly anyone wants next to the best match (the
/// lullaby and string-quartet tributes under "kanye west", compilations and
/// live albums few play), for the screen to keep behind "See all", as a
/// music app does.
class GetMusicResults {
  const GetMusicResults({
    this.query = '',
    this.albums = const [],
    this.songs = const [],
    this.byArtist = const [],
    this.artist,
    this.respelled,
    this.listeners = const {},
    this.done = false,
    this.source = GetMusicSource.musicBrainz,
    this.artistPicture,
    this.latest,
    this.aliases = const {},
    String? typed,
  }) : typed = typed ?? query;

  /// Other names Deezer knows artists by, for [typed]'s words: "ye" is
  /// Kanye West ([deezerAliases]). Plain words to plain artist names.
  final Map<String, Set<String>> aliases;

  /// What was searched for: the album or song name, without "Artist - ".
  final String query;

  /// The whole search, artist and all ("Kanye - Out My Mind" is "Kanye Out
  /// My Mind"): what an artist's name and a title are looked for in.
  final String typed;

  /// [artist]'s newest release, a single too, while it's new.
  final SbAlbum? latest;

  /// Albums with the name searched for.
  final List<SbAlbum> albums;

  /// Songs with the name searched for, each on an album ([SbTrack.onAlbum]).
  final List<SbTrack> songs;

  /// Albums by [artist], when the whole search is an artist's name.
  final List<SbAlbum> byArtist;

  /// The artist [byArtist] are by, as MusicBrainz names them, with the name
  /// searched when that's another of theirs: "Ye (Kanye West)".
  final String? artist;

  /// The search in its other spelling ("pure colour"), searched as well.
  final String? respelled;

  /// Listeners on ListenBrainz, by album release group and by song id.
  final Map<String, int> listeners;

  final bool done;

  /// Deezer, else MusicBrainz ([findMusic]). Deezer's lists come in its own
  /// order, most played and best matched first, with no [listeners].
  final GetMusicSource source;

  /// [artist]'s photo, when Deezer found them.
  final Uri? artistPicture;

  bool get isEmpty => albums.isEmpty && songs.isEmpty && byArtist.isEmpty;

  /// Listeners of an [SbAlbum] or [SbTrack]; 0 when unknown.
  int listenersOf(Object found) =>
      (found is SbAlbum ? listeners[found.groupId] : listeners[(found as SbTrack).id]) ?? 0;

  /// The most listened-to thing found.
  int get top => [
    for (final a in albums) listenersOf(a),
    for (final a in byArtist) listenersOf(a),
    for (final s in songs) listenersOf(s),
  ].fold(0, math.max);

  /// Under 1% of the listeners of the best match: almost certainly not
  /// what was searched for. Nothing is minor until listeners are known.
  bool isMinor(Object found) => listenersOf(found) * 100 < top;

  /// Kept out of the way until asked for: minor, or a compilation, live,
  /// remix or similar album, or one by "Various Artists", under 10% of the
  /// best match's listeners.
  bool isFiller(Object found) {
    if (isMinor(found)) return true;
    if (found is! SbAlbum) return false;
    final side = found.kinds.isNotEmpty || found.artist.toLowerCase() == 'various artists';
    return side && listenersOf(found) * 10 < top;
  }

  /// Every album found, by name and by the artist, once each, most listened first.
  List<SbAlbum> get allAlbums {
    final seen = <String>{};
    final all = [
      for (final a in [...albums, ...byArtist])
        if (seen.add(a.groupId ?? a.id)) a,
    ];
    final order = {for (final (i, a) in all.indexed) a: i};
    return all..sort((a, b) {
      final c = listenersOf(b).compareTo(listenersOf(a));
      return c != 0 ? c : order[a]!.compareTo(order[b]!);
    });
  }

  /// The one result most likely wanted, as a music app puts it first: on
  /// Deezer, the most played of the albums and songs by an artist the search
  /// names, with a name it names ([fitsArtistAndTitle]: "kayne out my mind"
  /// is Ye's "OUT OF MY MIND"); else the most listened of those with exactly
  /// the name searched (alone,
  /// or with their artist's: "kirk franklin love theory"; what's in brackets
  /// aside: "BULLY (feat. CeeLo Green)"); and the artist with that name
  /// ([TopArtist], weighed by their most listened album); else the most
  /// listened of all. Null when nothing was found.
  Object? get topResult {
    final want = _plain(query);
    final found = <Object>[...albums, ...songs];
    final fits = [
      for (final x in found)
        if (fitsArtistAndTitle(x, typed, aliases: aliases)) x,
    ];
    final named = [
      for (final x in found)
        if (_isNamed(x, want)) x,
    ];
    // On Deezer an artist named with the title goes first, the most played
    // of those it might mean ("kayne" might be Kaynem); a name alone keeps
    // Deezer's order ("bully" is Ye's, more played Bullys aside).
    // MusicBrainz finds the artist itself, by any name ("kanye" is Ye), and
    // weighs by listeners.
    final best = source == GetMusicSource.deezer && fits.isNotEmpty
        ? _mostPlayed(fits)
        : named.isEmpty
        ? null
        : _most(named);
    if (artist != null && byArtist.isNotEmpty) {
      final cover = _most(byArtist);
      if (best == null || listenersOf(cover) >= listenersOf(best)) {
        return TopArtist(artist!, cover, picture: artistPicture);
      }
    }
    if (best != null) return best;
    return found.isEmpty ? null : _most(found);
  }

  /// Whether [searched] is [found]'s artist and title together, either way
  /// round ("kanye out my mind", "out my mind kanye"): the artist's name, or
  /// its start, one slip allowed ("kayne"); and every other word in the
  /// title, one slip allowed in each, which may have more ("out my mind" is
  /// "OUT OF MY MIND"). What's in brackets is aside. [aliases] are other
  /// names artists go by ("ye" is Kanye West).
  static bool fitsArtistAndTitle(Object found, String searched, {Map<String, Set<String>> aliases = const {}}) {
    final (title, by) = found is SbAlbum ? (found.title, found.artist) : ((found as SbTrack).title, found.artist);
    final words = _words(searched);
    final artist = _plain(by);
    if (artist.isEmpty) return false;
    bool names(Iterable<String> typed) =>
        namesArtist(typed.join(), artist) || (aliases[typed.join()]?.contains(artist) ?? false);
    for (var cut = 1; cut < words.length; cut++) {
      final (lead, tail) = (words.take(cut), words.skip(cut));
      final (head, last) = (words.take(words.length - cut), words.skip(words.length - cut));
      if (names(lead) && titleHas(found, tail)) return true;
      if (names(last) && titleHas(found, head)) return true;
    }
    return false;
  }

  /// Whether every one of [words] is in [found]'s title, one slip allowed in
  /// each. What's in brackets is aside.
  static bool titleHas(Object found, Iterable<String> words) {
    final title = found is SbAlbum ? found.title : (found as SbTrack).title;
    final have = _words(title.replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]'), ''));
    return have.isNotEmpty && words.every((w) => have.any((h) => nearly(w, h)));
  }

  /// Whether [typed] (plain) is [artist]'s name (plain), or its start (3
  /// letters or more), with one slip allowed from 4 letters: "kayne" is
  /// Kanye West.
  static bool namesArtist(String typed, String artist) {
    if (typed.isEmpty) return false;
    if (artist == typed || (typed.length >= 3 && artist.startsWith(typed))) return true;
    return typed.length >= 4 && artist.length >= typed.length && nearly(typed, artist.substring(0, typed.length));
  }

  /// Equal, or (from 4 letters) one letter added, dropped, changed, or two
  /// side by side swapped.
  static bool nearly(String a, String b) {
    if (a == b) return true;
    if (a.length < 4 || b.length < 4 || (a.length - b.length).abs() > 1) return false;
    var i = 0;
    while (i < a.length && i < b.length && a[i] == b[i]) {
      i++;
    }
    if (a.length != b.length) {
      final (long, short) = a.length > b.length ? (a, b) : (b, a);
      return long.substring(i + 1) == short.substring(i);
    }
    if (a.substring(i + 1) == b.substring(i + 1)) return true;
    return i + 1 < a.length && a[i] == b[i + 1] && a[i + 1] == b[i] && a.substring(i + 2) == b.substring(i + 2);
  }

  static List<String> _words(String s) =>
      s.toLowerCase().split(RegExp(r'[^\p{L}\p{N}]+', unicode: true)).where((w) => w.isNotEmpty).toList();

  T _most<T extends Object>(List<T> found) => found.reduce((a, b) => listenersOf(b) > listenersOf(a) ? b : a);

  /// The most played on Deezer of [found] ([SbTrack.plays]), an album
  /// counting as its artist's most played song among [found]. Ties go to the
  /// first (an album before its song).
  static Object _mostPlayed(List<Object> found) {
    int plays(Object x) => x is SbTrack
        ? x.plays
        : [
            for (final s in found.whereType<SbTrack>())
              if (_plain(s.artist) == _plain((x as SbAlbum).artist)) s.plays,
          ].fold(0, math.max);
    return found.reduce((a, b) => plays(b) > plays(a) ? b : a);
  }

  static String _plain(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

  static bool _isNamed(Object x, String want) {
    final (title, by) = x is SbAlbum ? (x.title, x.artist) : ((x as SbTrack).title, x.artist);
    final t = _plain(title.replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]'), '')), a = _plain(by);
    return t.isNotEmpty && (t == want || '$a$t' == want || '$t$a' == want);
  }

  GetMusicResults _with({
    List<SbAlbum>? albums,
    List<SbTrack>? songs,
    List<SbAlbum>? byArtist,
    String? artist,
    Map<String, int>? listeners,
    bool? done,
  }) => GetMusicResults(
    query: query,
    albums: albums ?? this.albums,
    songs: songs ?? this.songs,
    byArtist: byArtist ?? this.byArtist,
    artist: artist ?? this.artist,
    respelled: respelled,
    listeners: listeners ?? this.listeners,
    done: done ?? this.done,
    source: source,
    artistPicture: artistPicture,
    latest: latest,
    aliases: aliases,
    typed: typed,
  );

  /// Adds listener counts, and puts every list in their order.
  GetMusicResults _ranked(Map<String, int> more) {
    final all = {...listeners, ...more};
    List<T> rank<T>(List<T> found) {
      int of(T x) => (x is SbAlbum ? all[x.groupId] : all[(x as SbTrack).id]) ?? 0;
      final order = {for (final (i, x) in found.indexed) x: i};
      return [...found]..sort((a, b) {
        final c = of(b).compareTo(of(a));
        return c != 0 ? c : order[a]!.compareTo(order[b]!);
      });
    }

    return _with(albums: rank(albums), songs: rank(songs), byArtist: rank(byArtist), listeners: all);
  }
}

/// Searches Deezer for [raw] ([searchDeezer]), else MusicBrainz
/// ([searchGetMusic]) when Deezer finds nothing or doesn't answer: Deezer
/// forgives typos and other names ("kayne bully"), and answers in well under
/// a second; MusicBrainz has music no shop sells. [now] says what's new
/// (default: now).
Stream<GetMusicResults> findMusic(
  DeezerClient deezer,
  MusicBrainzClient mb,
  String raw, {
  MbCancel? cancel,
  DateTime? now,
}) async* {
  final c = cancel ?? MbCancel();
  var found = false;
  try {
    await for (final r in searchDeezer(deezer, raw, mb: mb, cancel: c, now: now)) {
      if (r.isEmpty) continue;
      found = true;
      yield r;
    }
  } on Object {
    if (found) rethrow;
  }
  if (found || c.cancelled) return;
  yield* searchGetMusic(mb, raw, cancel: c);
}

/// Searches Deezer for [raw] ("Album", "Song", "Artist", "Artist - Album",
/// or any of them run together: "kirk franklin love theory"), in Deezer's
/// order, most played and best matched first:
///
/// - the albums and songs Deezer finds;
/// - when the search is an artist's name, or the start of it ("kanye" is
///   Kanye West), and the best songs found are theirs, their latest release
///   while it's new (by [now]: a single out on Friday), all their albums,
///   most followed first, and their most played songs.
///
/// Once done, the likeliest albums are looked up on MusicBrainz ahead of
/// time ([mb], when nothing else waits there), so opening one is quicker.
/// Fails when Deezer doesn't answer.
Stream<GetMusicResults> searchDeezer(
  DeezerClient dz,
  String raw, {
  MusicBrainzClient? mb,
  MbCancel? cancel,
  DateTime? now,
}) async* {
  final (query, typedArtist) = splitArtistQuery(raw);
  const source = GetMusicSource.deezer;
  if (query.isEmpty) {
    yield const GetMusicResults(done: true, source: source);
    return;
  }
  final words = typedArtist == null ? query : '$typedArtist $query';
  final artistsAsked = typedArtist == null ? _orNone(dz.searchArtists(words)) : Future.value(const <DeezerArtist>[]);
  final List<SbTrack> songs;
  final List<SbAlbum> albums;
  try {
    (songs, albums) = await (dz.searchSongs(words), dz.searchAlbums(words)).wait;
  } on ParallelWaitError<(List<SbTrack>?, List<SbAlbum>?), (AsyncError?, AsyncError?)> catch (e) {
    throw e.errors.$1?.error ?? e.errors.$2!.error;
  }
  if (cancel?.cancelled ?? false) return;
  final aliases = await deezerAliases(dz, words, [...albums, ...songs]);
  if (cancel?.cancelled ?? false) return;
  var r = GetMusicResults(query: query, typed: words, albums: albums, songs: songs, source: source, aliases: aliases);
  final artist = deezerArtistFor(words, await artistsAsked, songs);
  if (artist != null) {
    final (byArtist, top) = await (_orNone(dz.albumsBy(artist)), _orNone(dz.topSongs(artist))).wait;
    // After their albums: the same reply, kept.
    final latest = await dz.latestBy(artist, now: now).then((a) => a, onError: (_) => null);
    if (cancel?.cancelled ?? false) return;
    final want = GetMusicResults._plain(query);
    final named = [
      for (final a in albums)
        if (GetMusicResults._plain(a.title) == want) a,
    ];
    r = GetMusicResults(
      query: query,
      typed: words,
      albums: named,
      byArtist: _notIn(_merge(byArtist, albums), named),
      songs: _merge(top, songs),
      artist: byArtist.isEmpty ? null : artist.name,
      artistPicture: artist.picture,
      latest: latest,
      aliases: aliases,
      source: source,
    );
  }
  r = r._with(done: true);
  yield r;
  if (mb == null) return;
  final top = r.topResult;
  final likely = <SbAlbum>{
    if (top is SbAlbum) top,
    if (top is SbTrack && top.onAlbum != null) top.onAlbum!,
    ...r.allAlbums.take(2),
  };
  for (final a in likely) {
    unawaited(mb.songsOf(a, turn: MbTurn.spare, cancel: cancel).then((_) {}, onError: (_) {}));
  }
}

/// Other names Deezer knows artists by, for a search of an artist and a
/// title ([words]) when nothing [found] is by an artist named as typed: "out
/// my mind ye" found Kanye West's "OUT OF MY MIND", but nothing says "ye" is
/// him. Deezer does: the best songs it finds for "ye" alone are his. So for
/// the fewest words, at the start or the end, whose other words are a title
/// found, the artists of the best songs Deezer finds for those words alone.
/// One or two words, two searches at most; none when Deezer doesn't answer.
Future<Map<String, Set<String>>> deezerAliases(DeezerClient dz, String words, List<Object> found) async {
  if (found.any((x) => GetMusicResults.fitsArtistAndTitle(x, words))) return const {};
  final w = GetMusicResults._words(words);
  final tries = <List<String>>[];
  for (var cut = 1; cut <= 2 && cut < w.length; cut++) {
    for (final (name, title) in [(w.take(cut), w.skip(cut)), (w.skip(w.length - cut), w.take(w.length - cut))]) {
      if (found.any((x) => GetMusicResults.titleHas(x, title))) tries.add(name.toList());
    }
  }
  for (final name in tries.take(2)) {
    final List<SbTrack> songs;
    try {
      songs = await dz.searchSongs(name.join(' '));
    } on Object {
      continue;
    }
    final aliases = {
      name.join(): {for (final s in songs.take(5)) GetMusicResults._plain(s.artist)},
    };
    if (found.any((x) => GetMusicResults.fitsArtistAndTitle(x, words, aliases: aliases))) return aliases;
  }
  return const {};
}

/// The artist [words] name, or start the name of ("kanye" is Kanye West), the
/// most followed of those: when one of the best songs found ([songs]) is
/// theirs. Else null: "bully" is a band, but those searching it want Ye's
/// "BULLY". One slip is allowed ("kayne" is Kanye West, whose songs Deezer
/// finds for it).
DeezerArtist? deezerArtistFor(String words, List<DeezerArtist> artists, List<SbTrack> songs) {
  final want = GetMusicResults._plain(words);
  if (want.isEmpty) return null;
  final fits = [
    for (final a in artists)
      if (GetMusicResults.namesArtist(want, GetMusicResults._plain(a.name))) a,
  ]..sort((a, b) => b.fans.compareTo(a.fans));
  final theirs = {for (final s in songs.take(3)) GetMusicResults._plain(s.artist)};
  return fits.where((a) => theirs.contains(GetMusicResults._plain(a.name))).firstOrNull;
}

/// Searches MusicBrainz for [raw] ("Album", "Song", "Artist", or "Artist -
/// Album") and ranks what it finds by listeners on ListenBrainz:
///
/// - albums with that name;
/// - songs with that name, each on the album it's best found on ("Pure
///   Colour" is a song on Steve Lacy's "Oh yeah?");
/// - a name alone is also looked up as an artist, by any name they go by,
///   ignoring spaces ("jpeg mafia" is JPEGMAFIA, "kanye west" is Ye), and
///   all their albums listed, and their popular songs: the most listened on
///   their most listened albums;
/// - "X - Y" is read both ways round, artist first or song first;
/// - several words are also searched as a song or album and its artist
///   together, in either order ("sky is the limit rebelution");
/// - an artist is found by any name they go by ("kanye bully" and "Kanye -
///   Bully" are Ye's "BULLY");
/// - words spelled differently in US and UK English are searched both ways
///   ("pure color" also finds "pure colour").
///
/// Every request is put in line at once, the albums and the artist first,
/// so MusicBrainz's one-a-second pace never waits on anything else, and each
/// part is yielded as it lands. Once done, the likeliest albums' songs are
/// fetched ahead, when nothing else waits, so opening one is instant.
///
/// [cancel] drops what's still waiting (the user typed on, or left). Only
/// the album search failing fails the search; a later part that fails is
/// left out.
Stream<GetMusicResults> searchGetMusic(MusicBrainzClient mb, String raw, {MbCancel? cancel}) async* {
  final (query, artist) = splitArtistQuery(raw);
  if (query.isEmpty) {
    yield const GetMusicResults(done: true);
    return;
  }
  final c = cancel ?? MbCancel();
  Future<GetMusicResults> ranked(
    GetMusicResults r, {
    List<SbAlbum> albums = const [],
    List<SbTrack> songs = const [],
  }) async =>
      r._ranked(await mb.listeners(albums: albums.map((a) => a.groupId).nonNulls, songs: songs.map((s) => s.id)));

  final other = respell(query);
  const soon = MbTurn.soon;
  final albumsAsked = mb.searchAlbums(query, artist: artist, cancel: c);
  final artistsAsked = artist == null ? _orNone(mb.findArtists(query, cancel: c)) : Future.value(const <MbArtist>[]);
  final loose = artist == null && query.contains(RegExp(r'\s'));
  // The songs, and more ways of reading what was typed, each merged in as
  // it lands, in the order asked: several words as a song (or album) and
  // its artist together ("kanye bully", "sky is the limit rebelution"),
  // first, as the likeliest way a song is typed; the song by name; "Song -
  // Artist" as well as "Artist - Song", by the artist's name as credited and
  // by whoever goes by it; the other spelling. (Mostly asked "soon": an
  // artist's albums and popular songs, asked "now" once they're known, go
  // first.)
  final more = <(Future<List<SbTrack>>?, Future<List<SbAlbum>>?)>[
    if (loose) _pair(_withArtistTyped(mb, query, artistsAsked, c)),
    (_orNone(mb.searchSongs(query, artist: artist, turn: soon, cancel: c)), null),
    if (artist != null) ...[
      _pair(_byArtistNamed(mb, artist, query, MbTurn.now, c)),
      (
        _orNone(mb.searchSongs(artist, artist: query, turn: soon, cancel: c)),
        _orNone(mb.searchAlbums(artist, artist: query, turn: soon, cancel: c)),
      ),
      _pair(_byArtistNamed(mb, query, artist, soon, c)),
    ],
    if (other != null)
      (
        _orNone(mb.searchSongs(other, artist: artist, turn: soon, cancel: c)),
        _orNone(mb.searchAlbums(other, artist: artist, turn: soon, cancel: c)),
      ),
  ];

  final List<SbAlbum> albums;
  try {
    albums = await albumsAsked;
  } on Object {
    c.cancel();
    rethrow;
  }
  var r = await ranked(
    GetMusicResults(
      query: query,
      albums: albums,
      respelled: other == null ? null : (artist == null ? other : '$artist - $other'),
    ),
    albums: albums,
  );
  yield r;

  // A name alone: the artist next, as the likeliest thing wanted.
  if (artist == null) {
    final artists = await artistsAsked;
    final first = artists.firstOrNull;
    var byArtist = <SbAlbum>[];
    for (final a in artists) {
      byArtist = _merge(byArtist, await _orNone(mb.albumsBy(a, cancel: c)));
    }
    if (c.cancelled) return;
    final name = first == null ? null : (first.matchedAs == null ? first.name : '${first.name} (${first.matchedAs})');
    r = await ranked(
      r._with(byArtist: _notIn(byArtist, r.albums), artist: byArtist.isEmpty ? null : name),
      albums: byArtist,
    );
    yield r;

    // Their popular songs: the most listened on their most listened albums,
    // listed as each album's songs land. (Those albums are the likeliest
    // opened, so this also fetches them ahead.)
    final onTop = <SbTrack>[];
    for (final album in r.byArtist.take(popularFrom)) {
      final SbAlbumDetail detail;
      try {
        detail = await mb.songsOf(album, cancel: c);
      } on Object {
        if (c.cancelled) return;
        continue;
      }
      onTop.addAll(detail.tracks);
      final listened = await mb.listeners(songs: onTop.map((s) => s.id));
      if (c.cancelled) return;
      final popular = pickPopular(onTop, listened);
      if (popular.isEmpty) continue;
      r = await ranked(r._with(songs: popular), songs: popular);
      yield r;
    }
  }

  for (final (songsAsked, albumsAsked) in more) {
    final moreSongs = songsAsked == null ? const <SbTrack>[] : _songs(await songsAsked);
    if (c.cancelled) return;
    if (moreSongs.isNotEmpty) {
      r = await ranked(r._with(songs: _merge(r.songs, moreSongs)), songs: moreSongs);
      yield r;
    }
    final moreAlbums = albumsAsked == null ? const <SbAlbum>[] : await albumsAsked;
    if (c.cancelled) return;
    if (moreAlbums.isNotEmpty) {
      final albums = _merge(r.albums, moreAlbums);
      r = await ranked(
        r._with(albums: albums, byArtist: _notIn(r.byArtist, albums)),
        albums: moreAlbums,
      );
      yield r;
    }
  }

  r = r._with(done: true);
  // The albums likeliest to be opened: their songs, ahead of time.
  final top = r.topResult;
  final likely = <SbAlbum>{
    if (top is SbAlbum) top,
    if (top is SbTrack && top.onAlbum != null) top.onAlbum!,
    ...r.allAlbums.where((a) => !r.isFiller(a)).take(3),
  };
  for (final a in likely) {
    unawaited(mb.songsOf(a, turn: MbTurn.spare, cancel: c).then((_) {}, onError: (_) {}));
  }
  yield r;
}

/// How many of an artist's most listened albums their popular songs are
/// picked from, and how many popular songs are listed.
const popularFrom = 3, popularSongs = 10;

/// The [popularSongs] most listened of [songs], one of each title (an album
/// and its deluxe pressing both have "Stronger"), none nobody has listened
/// to (ListenBrainz not answering means none are known).
List<SbTrack> pickPopular(List<SbTrack> songs, Map<String, int> listened) {
  final ranked = [
    for (final s in songs)
      if ((listened[s.id] ?? 0) > 0) s,
  ]..sort((a, b) => listened[b.id]!.compareTo(listened[a.id]!));
  final titles = <String>{};
  return [
    for (final s in ranked)
      if (titles.add(s.title.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), ''))) s,
  ].take(popularSongs).toList();
}

typedef _Found = (List<SbTrack>, List<SbAlbum>);

(Future<List<SbTrack>>, Future<List<SbAlbum>>) _pair(Future<_Found> found) =>
    (found.then((f) => f.$1, onError: (_) => <SbTrack>[]), found.then((f) => f.$2, onError: (_) => <SbAlbum>[]));

/// Several words as a song or album and its artist, before or after it:
/// searched by that artist, whatever name they were typed by ("kanye bully"
/// is Ye's "BULLY"); else, or if that finds nothing, searched as free text
/// for songs and albums whose artist and title were both typed. Nothing when
/// the words are an artist's whole name ([named]): their albums and popular
/// songs say it better.
Future<_Found> _withArtistTyped(MusicBrainzClient mb, String words, Future<List<MbArtist>> named, MbCancel c) async {
  if ((await named).isNotEmpty) return (const <SbTrack>[], const <SbAlbum>[]);
  final cut = await mb.findArtistIn(words, cancel: c).then((v) => v, onError: (_) => null);
  if (cut != null) {
    final ids = [for (final a in cut.artists) a.id];
    final songs = _orNone(mb.searchSongs(cut.title, artistIds: ids, cancel: c));
    final albums = _orNone(mb.searchAlbums(cut.title, artistIds: ids, cancel: c));
    final found = (await songs, await albums);
    if (found.$1.isNotEmpty || found.$2.isNotEmpty) return found;
  }
  if (c.cancelled) return (const <SbTrack>[], const <SbAlbum>[]);
  final songs = _orNone(mb.searchSongsLoosely(words, cancel: c));
  final albums = _orNone(mb.searchAlbumsLoosely(words, cancel: c));
  return (await songs, await albums);
}

/// [title] by whoever goes by [artist] ("Kanye - Bully" is Ye's "BULLY",
/// credited to Ye, not Kanye); nothing when no artist goes by it.
Future<_Found> _byArtistNamed(MusicBrainzClient mb, String artist, String title, MbTurn turn, MbCancel c) async {
  final artists = await _orNone(mb.findArtists(artist, turn: turn, cancel: c));
  if (artists.isEmpty) return (const <SbTrack>[], const <SbAlbum>[]);
  final ids = [for (final a in artists) a.id];
  final songs = _orNone(mb.searchSongs(title, artistIds: ids, turn: turn, cancel: c));
  final albums = _orNone(mb.searchAlbums(title, artistIds: ids, turn: turn, cancel: c));
  return (await songs, await albums);
}

/// An artist's albums less those already listed by name (one album, any pressing).
List<SbAlbum> _notIn(List<SbAlbum> byArtist, List<SbAlbum> listed) {
  final groups = {for (final a in listed) a.groupId ?? a.id};
  return [
    for (final a in byArtist)
      if (!groups.contains(a.groupId ?? a.id)) a,
  ];
}

/// [asked], or nothing if it fails (or was dropped).
Future<List<T>> _orNone<T>(Future<List<T>> asked) => asked.then((v) => v, onError: (_) => <T>[]);

/// The songs that can be opened: those on an album.
List<SbTrack> _songs(List<SbTrack> songs) => [
  for (final s in songs)
    if (s.onAlbum != null) s,
];

List<T> _merge<T>(List<T> first, List<T> more) {
  String id(T x) => x is SbAlbum ? x.id : (x as SbTrack).id;
  final seen = {for (final x in first) id(x)};
  return [
    ...first,
    for (final x in more)
      if (seen.add(id(x))) x,
  ];
}

/// "Peter Tosh - Legalize It" searches Legalize It by Peter Tosh; anything
/// else is the name alone.
(String query, String? artist) splitArtistQuery(String raw) {
  final s = raw.trim();
  final m = RegExp(r'^(.+?)\s+[-–—]\s+(.+)$').firstMatch(s);
  if (m == null) return (s, null);
  return (m.group(2)!.trim(), m.group(1)!.trim());
}

/// [text] with its words in the other of US and UK spelling ("pure color"
/// becomes "pure colour", "Grey Skies" becomes "Gray Skies"), or null when
/// no word is spelled differently. MusicBrainz has each name one way only.
String? respell(String text) {
  var changed = false;
  final out = text.replaceAllMapped(RegExp(r'\p{L}+', unicode: true), (m) {
    final word = m[0]!;
    final lower = word.toLowerCase();
    for (final (us, uk) in _usUk) {
      // The UK form first: "catalogue" starts with "catalog" too.
      final (from, to) = lower.startsWith(uk)
          ? (uk, us)
          : lower.startsWith(us)
          ? (us, uk)
          : (null, null);
      if (from == null || to == null) continue;
      changed = true;
      return _sameCase(word, to + lower.substring(from.length));
    }
    return word;
  });
  return changed ? out : null;
}

String _sameCase(String like, String word) {
  if (like.length > 1 && like == like.toUpperCase()) return word.toUpperCase();
  if (like[0] != like[0].toLowerCase()) return word[0].toUpperCase() + word.substring(1);
  return word;
}

/// Starts of words spelled differently (US, UK). A start also catches the
/// longer words ("colorful", "favorite").
const _usUk = [
  ('color', 'colour'),
  ('favor', 'favour'),
  ('honor', 'honour'),
  ('neighbor', 'neighbour'),
  ('harbor', 'harbour'),
  ('flavor', 'flavour'),
  ('labor', 'labour'),
  ('humor', 'humour'),
  ('rumor', 'rumour'),
  ('armor', 'armour'),
  ('savior', 'saviour'),
  ('behavior', 'behaviour'),
  ('vapor', 'vapour'),
  ('valor', 'valour'),
  ('splendor', 'splendour'),
  ('endeavor', 'endeavour'),
  ('odor', 'odour'),
  ('parlor', 'parlour'),
  ('gray', 'grey'),
  ('center', 'centre'),
  ('theater', 'theatre'),
  ('fiber', 'fibre'),
  ('somber', 'sombre'),
  ('specter', 'spectre'),
  ('defense', 'defence'),
  ('offense', 'offence'),
  ('catalog', 'catalogue'),
  ('dialog', 'dialogue'),
  ('jewelry', 'jewellery'),
  ('pajama', 'pyjama'),
  ('aluminum', 'aluminium'),
  ('mustache', 'moustache'),
];
