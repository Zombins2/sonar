// "Made for you" mixes beyond one artist's: the time of day, a genre, a
// decade. Built from the library's own songs (their play counts, when each
// was last played, and when this device played them), plus a few of
// Discover's songs that fit.
import 'dart:async';
import 'dart:math';

import 'db/database.dart';
import 'discovery.dart';
import 'names.dart';
import 'subsonic/models.dart';

/// A mix on Home. [id] is the artist's id for an artist mix, else
/// `time:morning`, `genre:reggae` or `decade:1970`.
class MadeMix {
  const MadeMix({required this.id, required this.name, this.coverArt});
  final String id;

  /// What it's around: "Morning", "Reggae", "1970s", an artist.
  final String name;
  final String? coverArt;

  String get title => '$name mix';
}

// ---- Time of day --------------------------------------------------------------

enum DayPart {
  morning('Morning', 5),
  afternoon('Afternoon', 12),
  evening('Evening', 17),
  lateNight('Late night', 22);

  const DayPart(this.label, this.startHour);
  final String label;
  final int startHour;

  String get mixId => 'time:$name';

  /// The part of the day [t] (local time) falls in.
  static DayPart at(DateTime t) {
    final h = t.hour;
    if (h >= 22 || h < 5) return lateNight;
    if (h >= 17) return evening;
    if (h >= 12) return afternoon;
    return morning;
  }

  /// When the part after [t]'s starts.
  static DateTime nextChange(DateTime t) {
    final starts = [for (final p in values) p.startHour]..sort();
    for (final h in starts) {
      final at = DateTime(t.year, t.month, t.day, h);
      if (at.isAfter(t)) return at;
    }
    return DateTime(t.year, t.month, t.day + 1, starts.first);
  }
}

/// How often this device played each song in each [DayPart], kept in the
/// database. Other devices keep their own; the server's last-played time
/// covers every device, once per song.
class PlayTimes {
  const PlayTimes(this.counts);
  static const _key = 'playTimes';

  /// The most songs kept; the least played go first.
  static const maxSongs = 3000;

  /// Song id to plays per [DayPart] (in [DayPart.values] order).
  final Map<String, List<int>> counts;

  int of(String songId, DayPart part) => counts[songId]?[part.index] ?? 0;

  static Future<PlayTimes> load(AppDatabase db) async {
    final raw = await db.getJson(_key);
    if (raw is! Map) return const PlayTimes({});
    return PlayTimes({
      for (final MapEntry(:key, :value) in raw.entries)
        if (key is String && value is List && value.length == DayPart.values.length)
          key: [for (final n in value) n is int ? n : 0],
    });
  }

  static Future<void> _last = Future.value();

  /// Counts a play of [songId] at [when]. Plays are recorded one at a time.
  static Future<void> record(AppDatabase db, String songId, DateTime when, {int keep = maxSongs}) =>
      _last = _last.then((_) => _record(db, songId, when, keep)).catchError((Object _) {});

  static Future<void> _record(AppDatabase db, String songId, DateTime when, int keep) async {
    final counts = {for (final MapEntry(:key, :value) in (await load(db)).counts.entries) key: List.of(value)};
    (counts[songId] ??= List.filled(DayPart.values.length, 0))[DayPart.at(when).index]++;
    if (counts.length > keep) {
      final least = counts.keys.toList()
        ..sort((a, b) => counts[a]!.fold(0, (t, n) => t + n).compareTo(counts[b]!.fold(0, (t, n) => t + n)));
      for (final id in least.take(counts.length - keep)) {
        counts.remove(id);
      }
    }
    await db.setJson(_key, counts);
  }
}

// ---- Genres -------------------------------------------------------------------

/// Genre tags grouped: "Roots Reggae" and "Dub" are Reggae, "Rap" and
/// "Alternative Hip-Hop" are Hip-hop. Whole words only, so "Dubstep" isn't
/// Dub and "Reggaeton" isn't Reggae. Checked in order.
const _families = <(String, String, List<String>)>[
  ('reggae', 'Reggae', ['reggae', 'dub', 'ska', 'dancehall', 'rocksteady', 'lovers rock']),
  ('hiphop', 'Hip-hop', ['hip hop', 'hiphop', 'rap', 'trap', 'grime', 'drill']),
  ('rnb', 'R&B', ['r&b', 'rnb', 'rhythm and blues', 'soul', 'neo soul', 'funk']),
  ('gospel', 'Gospel', ['gospel', 'christian', 'worship', 'ccm', 'praise']),
  ('latin', 'Latin', ['latin', 'reggaeton', 'salsa', 'bachata', 'cumbia', 'bossa nova']),
  ('afrobeats', 'Afrobeats', ['afrobeats', 'afrobeat', 'afropop', 'amapiano', 'highlife']),
  ('electronic', 'Electronic', ['electronic', 'electronica', 'house', 'techno', 'edm', 'dance', 'trance', 'dubstep']),
  ('metal', 'Metal', ['metal', 'metalcore']),
  ('rock', 'Rock', ['rock', 'punk', 'grunge', 'indie']),
  ('jazz', 'Jazz', ['jazz', 'bebop', 'swing']),
  ('blues', 'Blues', ['blues']),
  ('country', 'Country', ['country', 'bluegrass', 'americana']),
  ('folk', 'Folk', ['folk', 'singer songwriter', 'acoustic']),
  ('classical', 'Classical', ['classical', 'orchestral', 'baroque', 'opera']),
  ('pop', 'Pop', ['pop', 'k pop', 'synthpop']),
];

/// Tags that say nothing about how a song sounds.
const _catchAll = {'international', 'world', 'other', 'misc', 'unknown', 'various', 'music', 'genre'};

/// The genre family of one tag, as (key, label); null for catch-alls. A
/// tag no family names is a family of its own.
(String, String)? genreFamily(String tag) {
  final words = ' ${tag.toLowerCase().replaceAll(RegExp(r'[-_/,.]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim()} ';
  if (words.trim().isEmpty || _catchAll.contains(words.trim())) return null;
  for (final (key, label, names) in _families) {
    if (names.any((n) => words.contains(' $n '))) return (key, label);
  }
  final key = plainName(tag);
  return key.isEmpty ? null : (key, tag.trim());
}

/// Every family [song]'s tags fall in, by key.
Set<String> familiesOf(Song song) => {for (final g in song.genres) ?genreFamily(g)?.$1};

// ---- Picking songs ------------------------------------------------------------

/// Songs that fit are drawn at random, likelier the more they're played
/// (but a favorite doesn't crowd out the rest).
double _weight(Song s) => 1 + sqrt(s.playCount);

/// Up to [n] of [songs], drawn by [weight] without repeats.
List<Song> weightedPick(List<Song> songs, double Function(Song) weight, int n, Random random) {
  final keyed = [
    for (final s in songs)
      if (weight(s) > 0) (pow(random.nextDouble(), 1 / weight(s)).toDouble(), s),
  ]..sort((a, b) => b.$1.compareTo(a.$1));
  return [for (final (_, s) in keyed.take(n)) s];
}

/// [own] library songs with up to a fifth of the mix from [discover]'s
/// songs that fit, shuffled and spread out by artist.
List<Song> _blend(List<Song> own, List<Song> discover, Random random, int size) {
  final picks = (List.of(discover)..shuffle(random)).take(size ~/ 5).toList();
  final mix = [...uniqueSongs(own, exclude: picks.map((s) => s.id)).take(size - picks.length), ...picks]..shuffle(random);
  return spreadArtists(mix);
}

/// The fewest songs a mix is made from.
const minMixSongs = 12;

/// How well [song] fits [part]: this device's plays then, and whether the
/// server's last play (any device) was then.
int dayPartScore(Song song, DayPart part, PlayTimes times) {
  final last = song.played;
  return 2 * times.of(song.id, part) + (last != null && DayPart.at(last.toLocal()) == part ? 1 : 0);
}

/// What's played in this part of the day, topped up with songs in the
/// same genres. Empty when too little has been played then to tell.
List<Song> dayPartMix(
  List<Song> library,
  DayPart part,
  PlayTimes times, {
  required Random random,
  List<Song> discover = const [],
  int size = 30,
}) {
  final fits = [for (final s in library) if (dayPartScore(s, part, times) > 0) s];
  if (fits.length < minMixSongs ~/ 2) return const [];
  final core = weightedPick(fits, (s) => dayPartScore(s, part, times) * _weight(s), size * 2 ~/ 3, random);
  final families = _topFamilies(core, 2);
  final ids = {for (final s in core) s.id};
  final more = weightedPick(
    [for (final s in library) if (!ids.contains(s.id) && familiesOf(s).any(families.contains)) s],
    _weight,
    size,
    random,
  );
  final fitting = [for (final s in discover) if (familiesOf(s).any(families.contains)) s];
  return _blend([...core, ...more], fitting, random, size);
}

/// A genre family's songs, likelier the more played.
List<Song> genreMix(
  List<Song> library,
  String family, {
  required Random random,
  List<Song> discover = const [],
  int size = 30,
}) {
  final own = [for (final s in library) if (familiesOf(s).contains(family)) s];
  final fitting = [for (final s in discover) if (familiesOf(s).contains(family)) s];
  return _blend(weightedPick(own, _weight, size, random), fitting, random, size);
}

/// Songs from one decade (1970 is the 1970s).
List<Song> decadeMix(
  List<Song> library,
  int decade, {
  required Random random,
  List<Song> discover = const [],
  int size = 30,
}) {
  bool inIt(Song s) => s.year != null && s.year! ~/ 10 * 10 == decade;
  return _blend(weightedPick(library.where(inIt).toList(), _weight, size, random), discover.where(inIt).toList(), random, size);
}

/// The [n] families most of [songs] are in.
Set<String> _topFamilies(List<Song> songs, int n) {
  final counts = <String, int>{};
  for (final s in songs) {
    for (final f in familiesOf(s)) {
      counts[f] = (counts[f] ?? 0) + 1;
    }
  }
  final keys = counts.keys.toList()..sort((a, b) => counts[b]!.compareTo(counts[a]!));
  return keys.take(n).toSet();
}

/// The cover a themed mix shows: one of its most played songs'.
String? _cover(List<Song> songs, Random random) {
  final top = (List.of(songs)..sort((a, b) => b.playCount.compareTo(a.playCount))).take(3).toList();
  return top.isEmpty ? null : top[random.nextInt(top.length)].coverArt;
}

/// This round's themed mixes: the one for [now]'s part of the day (once
/// enough has been played then), [genres] of the most played genre
/// families and [decades] of the decades with enough songs, a different
/// pick each [round].
List<MadeMix> themedMixes(
  List<Song> library,
  PlayTimes times,
  DateTime now, {
  int round = 0,
  int genres = 2,
  int decades = 1,
}) {
  final random = mixRandom('themes', now: now, round: round);
  final mixes = <MadeMix>[];

  final part = DayPart.at(now);
  final fits = [for (final s in library) if (dayPartScore(s, part, times) > 0) s];
  if (fits.length >= minMixSongs ~/ 2) {
    mixes.add(MadeMix(id: part.mixId, name: part.label, coverArt: _cover(fits, random)));
  }

  final members = <String, List<Song>>{};
  final labels = <String, String>{};
  for (final s in library) {
    for (final g in s.genres) {
      final f = genreFamily(g);
      if (f == null) continue;
      labels.putIfAbsent(f.$1, () => f.$2);
      final list = members.putIfAbsent(f.$1, () => []);
      if (list.lastOrNull?.id != s.id) list.add(s);
    }
  }
  int plays(List<Song> songs) => songs.fold(0, (t, s) => t + s.playCount);
  final families = [for (final MapEntry(:key, :value) in members.entries) if (value.length >= minMixSongs) key]
    ..sort((a, b) => plays(members[b]!).compareTo(plays(members[a]!)));
  for (final f in (families.take(genres * 2).toList()..shuffle(random)).take(genres)) {
    mixes.add(MadeMix(id: 'genre:$f', name: labels[f]!, coverArt: _cover(members[f]!, random)));
  }

  final byDecade = <int, List<Song>>{};
  for (final s in library) {
    if (s.year case final y? when y > 0) (byDecade[y ~/ 10 * 10] ??= []).add(s);
  }
  final eras = [for (final MapEntry(:key, :value) in byDecade.entries) if (value.length >= minMixSongs) key]..shuffle(random);
  for (final d in eras.take(decades)) {
    mixes.add(MadeMix(id: 'decade:$d', name: '${d}s', coverArt: _cover(byDecade[d]!, random)));
  }
  return mixes;
}

/// Whether [id] is a time-of-day, genre or decade mix (else an artist's).
bool isThemedMix(String id) => id.startsWith('time:') || id.startsWith('genre:') || id.startsWith('decade:');

/// The songs of themed mix [id] (see [MadeMix.id]); empty for an id it
/// doesn't know.
List<Song> themedMix(
  String id,
  List<Song> library,
  PlayTimes times, {
  required Random random,
  List<Song> discover = const [],
}) {
  final at = id.indexOf(':');
  final kind = at < 0 ? '' : id.substring(0, at);
  final what = id.substring(at + 1);
  switch (kind) {
    case 'time':
      final part = DayPart.values.asNameMap()[what];
      return part == null ? const [] : dayPartMix(library, part, times, random: random, discover: discover);
    case 'genre':
      return genreMix(library, what, random: random, discover: discover);
    case 'decade':
      final decade = int.tryParse(what);
      return decade == null ? const [] : decadeMix(library, decade, random: random, discover: discover);
  }
  return const [];
}

/// "X, Y, Z and more": who a mix leans on, [lead] first when it's an
/// artist's mix.
String mixByline(List<Song> songs, {String? lead}) {
  final counts = <String, int>{};
  for (final s in songs) {
    if (s.artist.isNotEmpty && s.artist != lead) counts[s.artist] = (counts[s.artist] ?? 0) + 1;
  }
  final seen = counts.keys.toList();
  final names = List.of(seen)
    ..sort((a, b) {
      final byCount = counts[b]!.compareTo(counts[a]!);
      return byCount != 0 ? byCount : seen.indexOf(a).compareTo(seen.indexOf(b));
    });
  final shown = [?lead, ...names.take(lead == null ? 3 : 2)];
  if (shown.isEmpty) return '';
  final more = names.length > shown.length - (lead == null ? 0 : 1);
  return '${shown.join(', ')}${more ? ' and more' : ''}';
}
