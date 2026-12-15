import 'package:dio/dio.dart';

import '../subsonic/models.dart';

/// What LRCLIB has for one recording: time-synced lyrics, or failing that
/// plain text.
class LrclibMatch {
  const LrclibMatch({this.synced, this.plain});
  final String? synced;
  final String? plain;

  Lyrics? get lyrics =>
      (synced == null ? null : Lyrics.fromLrc(synced!, credit: LrclibClient.credit)) ??
      (plain == null ? null : Lyrics.fromPlain(plain!, credit: LrclibClient.credit));
}

/// Finds lyrics on LRCLIB (lrclib.net), a free public lyrics database, for
/// songs whose files don't carry synced ones. Sends the track's title and
/// artist; nothing about the user or their server.
class LrclibClient {
  LrclibClient({Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              baseUrl: 'https://lrclib.net',
              connectTimeout: const Duration(seconds: 6),
              receiveTimeout: const Duration(seconds: 10),
              headers: {'User-Agent': 'Sonar (Navidrome client; github.com/Zombins2/sonar)'},
            ),
          );

  static const credit = 'LRCLIB';

  /// Timing from a different master (remaster, single edit) drifts, so only
  /// accept a match whose length is this close to the file's.
  static const tolerance = Duration(seconds: 3);

  final Dio _dio;

  static final _extra = RegExp(
    r'\s*[(\[][^)\]]*\b(feat|ft|featuring|with|remaster(ed)?|version|mono|stereo|edit|mix|live|demo|bonus)\b[^)\]]*[)\]]',
    caseSensitive: false,
  );
  static final _trailingFeat = RegExp(r'\s+(feat\.?|ft\.?|featuring)\s.*$', caseSensitive: false);
  static final _dashExtra = RegExp(
    r'\s+-\s+.*\b(remaster(ed)?|version|mono|stereo|edit|mix|live|demo)\b.*$',
    caseSensitive: false,
  );
  static final _moreArtists = RegExp(r'\s*(?:,|;|&|\bfeat\.?|\bft\.?|\bx\b|\band\b)\s+.*$', caseSensitive: false);

  /// The title without what LRCLIB tends not to list: "(feat. …)",
  /// "- 2011 Remaster", "(Single Version)".
  static String bareTitle(String title) {
    final t = title.replaceAll(_extra, '').replaceAll(_trailingFeat, '').replaceAll(_dashExtra, '').trim();
    return t.isEmpty ? title : t;
  }

  /// The first artist of "A & B", "A feat. B", "A, B".
  static String leadArtist(String artist) {
    final a = artist.replaceFirst(_moreArtists, '').trim();
    return a.isEmpty ? artist : a;
  }

  /// The best match for this exact recording: synced if LRCLIB has it, plain
  /// otherwise; null when it has neither. When the title and artist find no
  /// synced lyrics, searches again by free text with the bare title and lead
  /// artist, which finds songs listed under another name ("Ye" as "Kanye
  /// West", "The Wailers" as "Bob Marley & The Wailers"). Throws
  /// [DioException] when LRCLIB can't be reached.
  Future<LrclibMatch?> find({required String title, required String artist, required Duration duration}) async {
    final match = await _search({'track_name': title, 'artist_name': artist}, duration);
    if (match?.synced != null) return match;
    final again = await _search({'q': '${leadArtist(artist)} ${bareTitle(title)}'}, duration);
    return again?.synced != null ? again : match ?? again;
  }

  Future<LrclibMatch?> _search(Map<String, String> query, Duration duration) async {
    final res = await _dio.get<Object>('/api/search', queryParameters: query);
    final results = res.data;
    if (results is! List) return null;
    String? synced, plain;
    var syncedGap = tolerance + const Duration(milliseconds: 1);
    var plainGap = syncedGap;
    for (final r in results) {
      if (r is! Map || r['instrumental'] == true) continue;
      final length = Duration(milliseconds: (((r['duration'] as num?) ?? 0) * 1000).round());
      final gap = duration > Duration.zero ? (length - duration).abs() : Duration.zero;
      final lrc = r['syncedLyrics'];
      if (lrc is String && Lyrics.fromLrc(lrc) != null && gap < syncedGap) {
        synced = lrc;
        syncedGap = gap;
      }
      final text = r['plainLyrics'];
      if (text is String && text.trim().isNotEmpty && gap < plainGap) {
        plain = text;
        plainGap = gap;
      }
      if (duration <= Duration.zero && synced != null) break; // Unknown length: first synced hit.
    }
    return synced == null && plain == null ? null : LrclibMatch(synced: synced, plain: plain);
  }
}
