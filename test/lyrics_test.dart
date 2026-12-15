// Lyrics: lead and backing vocals split apart, lyrics found online saved on
// the device, and downloaded songs keeping theirs for offline.
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/data/db/database.dart';
import 'package:sonar/data/lyrics/lrclib_client.dart';
import 'package:sonar/data/subsonic/models.dart';
import 'package:sonar/downloads/download_manager.dart';
import 'package:sonar/state/providers.dart';

import 'support/fake_server.dart';

/// LRCLIB that answers with [next] (or throws [error]) and counts the asks.
class _Lrclib extends LrclibClient {
  LrclibMatch? next;
  Object? error;
  int asked = 0;

  @override
  Future<LrclibMatch?> find({required String title, required String artist, required Duration duration}) async {
    asked++;
    if (error != null) throw error!;
    return next;
  }
}

List<(String, String)> _split(List<String> lines) =>
    LyricVoices.of([for (final l in lines) LyricLine(l)]).map((v) => (v.lead, v.backing)).toList();

const _q = LyricsQuery(id: 's1', title: 'Trench Town', artist: 'Bob Marley', duration: Duration(minutes: 3));

void main() {
  group('lead and backing vocals', () {
    test('brackets hold the backing vocals, wherever they are in the line', () {
      expect(
        _split([
          'We come from Trench Town (Trench Town)',
          'So (Trenchtown) they keep us in chains:',
          '(Jump, jump, jump,) Nyabinghi!',
          'No backing here',
        ]),
        [
          ('We come from Trench Town', 'Trench Town'),
          ('So they keep us in chains:', 'Trenchtown'),
          ('Nyabinghi!', 'Jump, jump, jump'),
          ('No backing here', ''),
        ],
      );
    });

    test('several adlibs in a line are kept in order, and the lead is tidied up after them', () {
      expect(_split(["That's what they say, (Trenchtown); (Trench - Trenchtown)"]), [
        ("That's what they say,", 'Trenchtown · Trench - Trenchtown'),
      ]);
      expect(_split(['"Pay (Trench - Trenchtown) - pay - pay tribute to" (Trenchtown).']), [
        ('"Pay - pay - pay tribute to".', 'Trench - Trenchtown · Trenchtown'),
      ]);
    });

    test('a line all in brackets is the backing singers alone', () {
      expect(_split(['(Yeah, yeah)']), [('', 'Yeah, yeah')]);
    });

    test('a bracket left open runs into the next line only when that line closes it', () {
      expect(_split(['(I was sinking, sinking deep in sin', 'But yet at the last minute)', 'Love lifted me']), [
        ('', 'I was sinking, sinking deep in sin'),
        ('', 'But yet at the last minute'),
        ('Love lifted me', ''),
      ]);
      expect(_split(['(Over and over', 'Another line (oh)', 'Next']), [
        ('', 'Over and over'),
        ('Another line', 'oh'),
        ('Next', ''),
      ]);
    });

    test('a stray closing bracket and other brackets are left as words', () {
      expect(_split(['Words) here (oh)', '[Incomprehensible]']), [('Words here', 'oh'), ('[Incomprehensible]', '')]);
    });

    test('lyrics split their lines once', () {
      const lyrics = Lyrics(synced: false, lines: [LyricLine('a (b)')]);
      expect(identical(lyrics.voices, lyrics.voices), isTrue);
      expect(lyrics.voices.single.backing, 'b');
    });
  });

  group('saved lyrics', () {
    test('plain text: blank lines kept inside, trimmed off the ends', () {
      final l = Lyrics.fromPlain('\n\n first \n\nsecond\n\n')!;
      expect(l.synced, isFalse);
      expect(l.lines.map((x) => x.text), ['first', '', 'second']);
      expect(Lyrics.fromPlain(' \n '), isNull);
    });

    test('survive being saved and read back', () {
      const lyrics = Lyrics(
        synced: true,
        lines: [LyricLine('one', Duration(milliseconds: 1500)), LyricLine('', Duration(seconds: 4))],
        credit: 'LRCLIB',
      );
      final back = Lyrics.fromJson(jsonDecode(jsonEncode(lyrics.toJson())))!;
      expect(back.synced, isTrue);
      expect(back.credit, 'LRCLIB');
      expect(back.lines.map((l) => (l.text, l.start)), [
        ('one', const Duration(milliseconds: 1500)),
        ('', const Duration(seconds: 4)),
      ]);
      expect(Lyrics.fromJson({'missedAt': 1}), isNull);
      expect(Lyrics.fromJson(null), isNull);
    });
  });

  group('lyrics found on LRCLIB', () {
    late AppDatabase db;
    late _Lrclib lrclib;
    final day0 = DateTime(2026, 12, 1);
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      lrclib = _Lrclib();
    });
    tearDown(() => db.close());

    Future<Lyrics?> look(DateTime now) => savedLrclibLyrics(db, lrclib, _q, now: now);

    test('synced ones are kept for good', () async {
      lrclib.next = const LrclibMatch(synced: '[00:01.00] hi');
      expect((await look(day0))!.synced, isTrue);
      expect((await look(day0.add(const Duration(days: 400))))!.lines.single.text, 'hi');
      expect(lrclib.asked, 1);
    });

    test('plain ones show at once, and LRCLIB is asked again after a week for synced', () async {
      lrclib.next = const LrclibMatch(plain: 'words');
      expect((await look(day0))!.lines.single.text, 'words');
      expect((await look(day0.add(const Duration(days: 6))))!.lines.single.text, 'words');
      expect(lrclib.asked, 1);
      lrclib.next = const LrclibMatch(synced: '[00:01.00] now synced');
      final later = await look(day0.add(const Duration(days: 8)));
      expect(later!.synced, isTrue);
      expect(lrclib.asked, 2);
    });

    test("a saved plain hit still shows when LRCLIB can't be reached to ask again", () async {
      lrclib.next = const LrclibMatch(plain: 'words');
      await look(day0);
      lrclib.error = Exception('offline');
      expect((await look(day0.add(const Duration(days: 8))))!.lines.single.text, 'words');
    });

    test('a miss is asked again only after a week', () async {
      expect(await look(day0), isNull);
      expect(await look(day0.add(const Duration(days: 6))), isNull);
      expect(lrclib.asked, 1);
      await look(day0.add(const Duration(days: 8)));
      expect(lrclib.asked, 2);
    });

    test('a miss saved by an older version, which skipped plain text, is asked again now', () async {
      await db.setJson('lrclib:${_q.id}', {'missedAt': day0.millisecondsSinceEpoch});
      lrclib.next = const LrclibMatch(plain: 'words');
      expect((await look(day0))!.lines.single.text, 'words');
      expect(lrclib.asked, 1);
    });
  });

  group('downloaded songs keep their lyrics', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    final lyricsReply = ok({
      'lyricsList': {
        'structuredLyrics': [
          {
            'synced': true,
            'line': [
              {'start': 1000, 'value': 'From the server (oh)'},
            ],
          },
        ],
      },
    });
    const song = Song(id: 's1', title: 'Trench Town', album: 'Confrontation', artist: 'Bob Marley');

    test('saved when downloaded, shown offline even with the cache cleared', () async {
      final server = fakeServer({'getLyricsBySongId': lyricsReply});
      final lrclib = _Lrclib();
      await saveLyricsForDownload(server.client, db, lrclib, song, online: true);
      server.adapter.offline = true;
      server.cache.store.clear();
      final offline = await loadLyrics(server.client, db, lrclib, _q, online: true);
      expect(offline!.lines.single.text, 'From the server (oh)');
      expect(offline.voices.single.backing, 'oh');
    });

    test("songs downloaded before lyrics were kept get theirs, once", () async {
      final downloads = DownloadManager(db);
      final saved = <String>[];
      downloads.saveLyrics = (s) async {
        saved.add(s.id);
        await db.setJson(DownloadManager.lyricsKey(s.id), const Lyrics(synced: false, lines: [LyricLine('x')]).toJson());
      };
      for (final id in ['a', 'b']) {
        await db
            .into(db.downloadedSongs)
            .insert(
              DownloadedSongsCompanion.insert(
                songId: id,
                songJson: jsonEncode(Song(id: id, title: id, album: 'A', artist: 'B').toJson()),
                filename: '$id.mp3',
                status: 'done',
              ),
            );
      }
      await downloads.saveMissingLyrics();
      await downloads.saveMissingLyrics();
      expect(saved, ['a', 'b']);
    });
  });
}
