import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/audio/audio_handler.dart';
import 'package:sonar/data/lyrics/lrclib_client.dart';
import 'package:sonar/data/subsonic/models.dart';
import 'package:sonar/data/subsonic/subsonic_client.dart';
import 'package:sonar/state/providers.dart';
import 'package:sonar/ui/widgets/track_swipe.dart';


/// Answers every LRCLIB request with what [reply] gives for its address.
class _LrclibFake implements HttpClientAdapter {
  _LrclibFake(this.reply);
  final List<Object> Function(Uri uri) reply;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async =>
      ResponseBody.fromString(
        jsonEncode(reply(options.uri)),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );

  @override
  void close({bool force = false}) {}
}

void main() {
  group('queueInsertIndex', () {
    test('goes straight after the current track when nothing is queued', () {
      expect(queueInsertIndex([false, false, false, false], 1), 2);
    });

    test('goes after songs already queued, ahead of the rest of the album', () {
      // album, CURRENT, queued, queued, album, album
      expect(queueInsertIndex([false, false, true, true, false, false], 1), 4);
    });

    test('queued songs that already played do not count', () {
      expect(queueInsertIndex([true, true, false, false], 2), 3);
    });

    test('appends when the current track is last', () {
      expect(queueInsertIndex([false, false, true], 1), 3);
    });
  });

  group('Lyrics.fromLrc', () {
    test('parses stamps, skips metadata, splits repeated lines, sorts', () {
      final l = Lyrics.fromLrc(
        '[ar:Bob Marley]\n'
        '[00:08.89] Buffalo Soldier\r\n'
        '[01:00.00][00:30.5]Chorus <00:31.00>line\n'
        'no stamp here\n',
      )!;
      expect(l.synced, isTrue);
      expect(l.lines.map((x) => x.text), ['Buffalo Soldier', 'Chorus line', 'Chorus line']);
      expect(l.lines.map((x) => x.start), [
        const Duration(milliseconds: 8890),
        const Duration(milliseconds: 30500),
        const Duration(minutes: 1),
      ]);
    });

    test('is null without any timed line', () {
      expect(Lyrics.fromLrc('just words\nmore words'), isNull);
    });
  });

  group('LrclibClient', () {
    Map<String, Object> hit(double seconds, {String? lrc, String? plain, bool instrumental = false}) => {
      'trackName': 'Mix Up, Mix Up',
      'duration': seconds,
      'instrumental': instrumental,
      'syncedLyrics': ?lrc,
      'plainLyrics': ?plain,
    };

    /// LRCLIB answering [byFields] to a title + artist search and [byText] to
    /// a free-text one.
    (LrclibClient, List<Uri>) lrclib(List<Object> byFields, [List<Object> byText = const []]) {
      final asked = <Uri>[];
      final client = LrclibClient(
        dio: Dio(BaseOptions(baseUrl: 'https://lrclib.net'))
          ..httpClientAdapter = _LrclibFake((uri) {
            asked.add(uri);
            return uri.queryParameters.containsKey('q') ? byText : byFields;
          }),
      );
      return (client, asked);
    }

    Future<LrclibMatch?> find(LrclibClient c, {String title = 'Mix Up, Mix Up', String artist = 'Bob Marley'}) =>
        c.find(title: title, artist: artist, duration: const Duration(milliseconds: 302640));

    test('picks the synced result whose length matches the file', () async {
      final (client, _) = lrclib([
        hit(287, lrc: '[00:01.00] single edit'),
        hit(302, plain: 'plain only'),
        hit(303, lrc: '[00:01.00] album cut'),
        hit(302.5, instrumental: true, lrc: '[00:01.00] instrumental'),
      ]);
      expect((await find(client))!.synced, '[00:01.00] album cut');
    });

    test('rejects matches from a different-length recording', () async {
      final (client, _) = lrclib([hit(287, lrc: '[00:01.00] single edit', plain: 'single edit')]);
      expect(await find(client), isNull);
    });

    test('takes plain text when no synced lyrics fit', () async {
      final (client, _) = lrclib([hit(287, lrc: '[00:01.00] single edit'), hit(302, plain: 'the words\nmore')]);
      final match = (await find(client))!;
      expect(match.synced, isNull);
      expect(match.lyrics!.synced, isFalse);
      expect(match.lyrics!.lines.map((l) => l.text), ['the words', 'more']);
      expect(match.lyrics!.credit, 'LRCLIB');
    });

    test('searches by free text with the bare title when the fields find nothing synced', () async {
      final (client, asked) = lrclib([hit(302, plain: 'plain')], [hit(303, lrc: '[00:01.00] found')]);
      final match = await find(client, title: 'Yikes (feat. Someone)', artist: 'Ye & Friends');
      expect(match!.synced, '[00:01.00] found');
      expect(asked.last.queryParameters['q'], 'Ye Yikes');
    });

    test('keeps the first plain hit when the free-text search has nothing synced either', () async {
      final (client, asked) = lrclib([hit(302, plain: 'first')], [hit(302, plain: 'second')]);
      expect((await find(client))!.plain, 'first');
      expect(asked, hasLength(2));
    });

    test('asks once when the fields find synced lyrics', () async {
      final (client, asked) = lrclib([hit(302, lrc: '[00:01.00] here')], [hit(302, lrc: '[00:01.00] not asked')]);
      expect((await find(client))!.synced, '[00:01.00] here');
      expect(asked, hasLength(1));
    });

    test('bare titles and lead artists', () {
      expect(LrclibClient.bareTitle('No Sympathy (remastered 2001)'), 'No Sympathy');
      expect(LrclibClient.bareTitle('Witness feat. WHATUPRG & Anike'), 'Witness');
      expect(LrclibClient.bareTitle('Exodus - 2013 Remaster'), 'Exodus');
      expect(LrclibClient.bareTitle('(Feat. only)'), '(Feat. only)');
      expect(LrclibClient.leadArtist('Bob Marley & The Wailers'), 'Bob Marley');
      expect(LrclibClient.leadArtist('nobigdyl. feat. Sarah Juers'), 'nobigdyl.');
      expect(LrclibClient.leadArtist('Ye'), 'Ye');
    });
  });

  group('resolveLyrics', () {
    const plain = Lyrics(synced: false, lines: [LyricLine('words')]);
    const synced = Lyrics(synced: true, lines: [LyricLine('words', Duration.zero)]);
    const online = Lyrics(synced: true, lines: [LyricLine('online', Duration.zero)], credit: 'LRCLIB');

    test('keeps synced server lyrics without going online', () async {
      var asked = false;
      final l = await resolveLyrics(() async => synced, () async {
        asked = true;
        return online;
      });
      expect(l, same(synced));
      expect(asked, isFalse);
    });

    test('upgrades plain server lyrics to synced online ones', () async {
      expect(await resolveLyrics(() async => plain, () async => online), same(online));
    });

    test('falls back to plain when the lookup misses or fails', () async {
      expect(await resolveLyrics(() async => plain, () async => null), same(plain));
      expect(
        await resolveLyrics(() async => plain, () async => throw DioException(requestOptions: RequestOptions())),
        same(plain),
      );
    });

    test('still goes online when the server has none or is unreachable', () async {
      expect(await resolveLyrics(() async => null, () async => online), same(online));
      expect(
        await resolveLyrics(
          () async => throw const SubsonicException(SubsonicErrorKind.unreachable, 'x'),
          () async => online,
        ),
        same(online),
      );
    });

    test('stays with the server when the online lookup is off', () async {
      expect(await resolveLyrics(() async => plain, null), same(plain));
    });

    test("plain text online doesn't replace the server's own, but fills in for none", () async {
      const onlinePlain = Lyrics(synced: false, lines: [LyricLine('online')], credit: 'LRCLIB');
      expect(await resolveLyrics(() async => plain, () async => onlinePlain), same(plain));
      expect(await resolveLyrics(() async => null, () async => onlinePlain), same(onlinePlain));
    });
  });

  group('TrackSwipe', () {
    Future<List<String>> swipe(WidgetTester tester, Offset by) async {
      final calls = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 300,
              height: 60,
              child: TrackSwipe(
                onNext: () => calls.add('next'),
                onPrevious: () => calls.add('previous'),
                child: const ColoredBox(key: Key('content'), color: Colors.red, child: Text('Song')),
              ),
            ),
          ),
        ),
      );
      await tester.timedDrag(find.byType(TrackSwipe), by, const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      return calls;
    }

    testWidgets('swipe left skips to the next track', (tester) async {
      expect(await swipe(tester, const Offset(-150, 0)), ['next']);
    });

    testWidgets('swipe right goes to the previous track', (tester) async {
      expect(await swipe(tester, const Offset(150, 0)), ['previous']);
    });

    testWidgets('a short drag springs back without changing track', (tester) async {
      expect(await swipe(tester, const Offset(-40, 0)), isEmpty);
      expect(tester.getTopLeft(find.byKey(const Key('content'))).dx, tester.getTopLeft(find.byType(TrackSwipe)).dx);
    });
  });
}
