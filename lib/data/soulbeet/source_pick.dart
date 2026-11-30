import 'soulbeet_models.dart';

/// Lowest Soulbeet match score a copy needs before Sonar picks it itself.
const minPickScore = 0.9;

/// The copy of an album Sonar downloads: a lossless one with every track,
/// from someone who can send it soonest, that is the album ([isCopyOf]
/// [songs], when known). Null when no copy qualifies; the app then lets
/// Soulbeet choose, which may pick a lossy copy.
///
/// [tracks] is how many songs the album has (0 when unknown).
SbSource? pickSource(Iterable<SbSource> sources, {required int tracks, List<SbTrack> songs = const []}) {
  final complete = [
    for (final s in sources)
      if (s.lossless &&
          s.score >= minPickScore &&
          s.files.isNotEmpty &&
          (tracks <= 0 || s.itemCount >= tracks) &&
          isCopyOf(s, songs))
        s,
  ];
  if (complete.isEmpty) return null;
  complete.sort(compareSources);
  return complete.first;
}

/// Best first: a free upload slot now, then a short queue, then speed, then
/// how well it matches, then no extra files (bonus tracks, other discs).
int compareSources(SbSource a, SbSource b) {
  if (a.freeSlot != b.freeSlot) return a.freeSlot ? -1 : 1;
  final queue = a.queueLength.compareTo(b.queueLength);
  if (queue != 0) return queue;
  final speed = b.uploadSpeed.compareTo(a.uploadSpeed);
  if (speed != 0) return speed;
  final score = b.score.compareTo(a.score);
  if (score != 0) return score;
  return a.itemCount.compareTo(b.itemCount);
}

/// Whether [copy] is an album with [songs] (none: can't tell, so yes): it
/// has one of them by name or more (a search lists only some of a copy's
/// files), and each it has plays about as long (within 15 seconds, or a
/// tenth). Soulbeet's score alone can't tell:
/// "Ye OUT OF MY MIND" scored John Mayer Trio's "Out of My Mind", 7
/// minutes against the single's 90 seconds ("Ye" is in "John_Mayer").
bool isCopyOf(SbSource copy, List<SbTrack> songs) {
  if (songs.isEmpty) return true;
  var found = 0;
  for (final song in songs) {
    final title = _plain(song.title);
    final file =
        copy.files.where((f) => _plain(f.title) == title).firstOrNull ??
        copy.files.where((f) => _sameName(_plain(f.title), title)).firstOrNull;
    if (file == null) continue;
    final (want, have) = (song.duration, file.length);
    if (want != null && have != null) {
      final off = (want - have).abs();
      if (off > const Duration(seconds: 15) && off * 10 > want) return false;
    }
    found++;
  }
  return found > 0;
}

/// Whether beets' [match] for what downloaded is [album], in any pressing:
/// the same name and artist (or a longer form of either, "BULLY (Deluxe)").
bool matchIsAlbum(SbMatch match, SbAlbum album) =>
    _sameName(_plain(match.title), _plain(album.title)) && _sameName(_plain(match.artist), _plain(album.artist));

String _plain(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

/// The same name, or one a longer form of the other ("BULLY" and "BULLY
/// (Deluxe)", "Chase the Devil" and "Chase the Devil feat. ..."). Names too
/// short to tell must match whole.
bool _sameName(String a, String b) =>
    a == b || (a.length >= 4 && b.length >= 4 && (a.startsWith(b) || b.startsWith(a)));

/// Where to download [songs] (titles) of [album] (a title) from: one person's
/// copy of that album with every song asked for, best first (lossless, then
/// [compareSources]). Never a compilation or another album that has the
/// songs too: beets files a song as whatever album its copy's tags say, so
/// a copy from "Reggae Hits" gets filed as "Reggae Hits". Null when nobody
/// shares one.
({SbSource source, List<SbSourceFile> files})? pickSongs(
  Iterable<SbSource> sources, {
  required String album,
  required List<String> songs,
}) {
  final want = _plain(album);
  final picks = <({SbSource source, List<SbSourceFile> files})>[];
  for (final s in sources) {
    if (want.isEmpty || !_sameName(_plain(s.title), want)) continue;
    final files = <SbSourceFile>[];
    for (final song in songs) {
      final title = _plain(song);
      final f =
          s.files.where((f) => _plain(f.title) == title).firstOrNull ??
          s.files.where((f) => _sameName(_plain(f.title), title)).firstOrNull;
      if (f == null) break;
      files.add(f);
    }
    if (songs.isNotEmpty && files.length == songs.length) picks.add((source: s, files: files));
  }
  if (picks.isEmpty) return null;
  picks.sort((a, b) {
    if (a.source.lossless != b.source.lossless) return a.source.lossless ? -1 : 1;
    return compareSources(a.source, b.source);
  });
  return picks.first;
}
