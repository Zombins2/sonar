/// Loops: short videos the owner adds on Sonar Connect, played behind Now
/// Playing (docs/VISUALS_PLAN.md; server/sonar_connect/visuals.py).
enum LoopKind {
  song('This song'),
  album('This album'),
  artist('This artist'),
  pool('Any song');

  const LoopKind(this.label);
  final String label;
}

class Loop {
  const Loop({required this.id, required this.kind, required this.target, this.seconds = 0, this.bytes = 0});
  final String id;
  final LoopKind kind;

  /// The song, album or artist id ('' for the pool).
  final String target;
  final double seconds;
  final int bytes;

  static Loop? fromJson(Object? j) {
    if (j is! Map) return null;
    final kind = LoopKind.values.where((k) => k.name == j['kind']).firstOrNull;
    final id = j['id'];
    if (kind == null || id is! String || id.isEmpty) return null;
    return Loop(
      id: id,
      kind: kind,
      target: '${j['target'] ?? ''}',
      seconds: (j['seconds'] as num?)?.toDouble() ?? 0,
      bytes: (j['bytes'] as num?)?.toInt() ?? 0,
    );
  }
}

/// The loop for a song: its own, else its album's, else its artist's, else
/// one from the general pool. Where several fit, the song picks one, the
/// same one every time, so an album's loops take turns across its songs.
Loop? loopFor(List<Loop> loops, {required String songId, String? albumId, String? artistId}) {
  List<Loop> matching(LoopKind kind, String? target) =>
      target == null ? const [] : [for (final l in loops) if (l.kind == kind && l.target == target) l];
  for (final options in [
    matching(LoopKind.song, songId),
    matching(LoopKind.album, albumId),
    matching(LoopKind.artist, artistId),
    [for (final l in loops) if (l.kind == LoopKind.pool) l],
  ]) {
    if (options.isNotEmpty) return options[_hash(songId) % options.length];
  }
  return null;
}

/// A small stable hash (String.hashCode may change between runs).
int _hash(String s) {
  var h = 0;
  for (final c in s.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return h;
}
