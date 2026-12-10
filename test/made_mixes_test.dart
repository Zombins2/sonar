// Time-of-day, genre and decade mixes: what each picks from the library.
import 'dart:math';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/data/db/database.dart';
import 'package:sonar/data/made_mixes.dart';
import 'package:sonar/data/subsonic/models.dart';

import 'support/player_harness.dart';

/// A song last played at [hour] today (local time), if given.
Song _s(String id, {List<String> genres = const [], int plays = 0, int? hour, int? year, String? artist}) => Song(
  id: id,
  title: id,
  artist: artist ?? 'Artist $id',
  genres: genres,
  playCount: hour != null && plays == 0 ? 1 : plays,
  played: hour == null ? null : DateTime(2026, 12, 10, hour).toUtc(),
  year: year,
);

List<String> _ids(Iterable<Song> songs) => [for (final s in songs) s.id];

void main() {
  group('parts of the day', () {
    test('each hour falls in one', () {
      DayPart at(int h, [int m = 0]) => DayPart.at(DateTime(2026, 12, 10, h, m));
      expect([at(4, 59), at(5), at(11, 59), at(12), at(16, 59), at(17), at(21, 59), at(22), at(0)], [
        DayPart.lateNight,
        DayPart.morning,
        DayPart.morning,
        DayPart.afternoon,
        DayPart.afternoon,
        DayPart.evening,
        DayPart.evening,
        DayPart.lateNight,
        DayPart.lateNight,
      ]);
    });

    test('the next one starts on the hour, tomorrow morning after late night', () {
      expect(DayPart.nextChange(DateTime(2026, 12, 10, 10, 30)), DateTime(2026, 12, 10, 12));
      expect(DayPart.nextChange(DateTime(2026, 12, 10, 17)), DateTime(2026, 12, 10, 22));
      expect(DayPart.nextChange(DateTime(2026, 12, 10, 23)), DateTime(2026, 12, 11, 5));
      expect(DayPart.nextChange(DateTime(2026, 12, 10, 2)), DateTime(2026, 12, 10, 5));
    });
  });

  group('genres', () {
    test('tags written different ways are one family', () {
      String? key(String tag) => genreFamily(tag)?.$1;
      expect(key('Roots Reggae'), 'reggae');
      expect(key('Dub'), 'reggae');
      expect(key('Alternative Hip-Hop'), 'hiphop');
      expect(key('Rap'), 'hiphop');
      expect(key('Contemporary R&B'), 'rnb');
      expect(key('Christian Contemporary Music'), 'gospel');
      expect(key('K-Pop'), 'pop');
    });

    test('whole words only: Dubstep is not Dub, Reggaeton is not Reggae', () {
      expect(genreFamily('Dubstep')?.$1, 'electronic');
      expect(genreFamily('Reggaeton')?.$1, 'latin');
    });

    test("a song's genres and plays as Navidrome sends them, and back", () {
      final s = Song.fromJson({
        'id': 'x',
        'title': 'x',
        'genre': 'Reggae',
        'genres': [
          {'name': 'Reggae'},
          {'name': 'Roots Reggae'},
        ],
        'playCount': 7,
        'played': '2026-12-09T15:04:05.123Z',
      });
      expect(s.genres, ['Reggae', 'Roots Reggae']);
      expect(s.playCount, 7);
      expect(s.played, DateTime.utc(2026, 12, 9, 15, 4, 5, 123));
      final back = Song.fromJson(s.toJson());
      expect([back.genres, back.playCount, back.played], [s.genres, 7, s.played]);
      // An older server: one genre, no plays.
      final old = Song.fromJson({'id': 'y', 'title': 'y', 'genre': 'Dub'});
      expect([old.genres, old.playCount, old.played], [
        ['Dub'],
        0,
        null,
      ]);
    });

    test("catch-alls are no family; a tag no family names is its own", () {
      expect(genreFamily('International'), isNull);
      expect(genreFamily(''), isNull);
      expect(genreFamily('Shoegaze'), ('shoegaze', 'Shoegaze'));
    });
  });

  group('play times', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('counted by part of the day, and kept', () async {
      await PlayTimes.record(db, 'a', DateTime(2026, 12, 10, 8));
      await PlayTimes.record(db, 'a', DateTime(2026, 12, 11, 9));
      await PlayTimes.record(db, 'a', DateTime(2026, 12, 11, 20));
      final t = await PlayTimes.load(db);
      expect(t.of('a', DayPart.morning), 2);
      expect(t.of('a', DayPart.evening), 1);
      expect(t.of('a', DayPart.afternoon), 0);
      expect(t.of('b', DayPart.morning), 0);
    });

    test('plays recorded at once all count', () async {
      await Future.wait([for (var i = 0; i < 5; i++) PlayTimes.record(db, 'a', DateTime(2026, 12, 10, 8))]);
      expect((await PlayTimes.load(db)).of('a', DayPart.morning), 5);
    });

    test('past the limit, the least played song goes', () async {
      for (final id in ['a', 'a', 'b', 'c', 'c']) {
        await PlayTimes.record(db, id, DateTime(2026, 12, 10, 8), keep: 2);
      }
      expect((await PlayTimes.load(db)).counts.keys, unorderedEquals(['a', 'c']));
    });
  });

  group('the player', () {
    final harness = PlayerHarness();
    setUp(harness.setUp);
    tearDown(harness.tearDown);

    test("counts a song's play by the time of day, once it has played half", () async {
      final db = AppDatabase(NativeDatabase.memory());
      final h = await harness.start([testSong('a'), testSong('b')], db: db);
      h.now = () => DateTime(2026, 12, 10, 20);
      await h.seek(const Duration(seconds: 4));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect((await PlayTimes.load(db)).counts, isEmpty, reason: 'not half played yet');
      await h.seek(const Duration(seconds: 12));
      final clock = Stopwatch()..start();
      while ((await PlayTimes.load(db)).of('a', DayPart.evening) == 0) {
        if (clock.elapsed > const Duration(seconds: 5)) fail('never counted');
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect((await PlayTimes.load(db)).counts.keys, ['a']);
    });
  });

  group('the time-of-day mix', () {
    // Reggae is played in the morning, hip-hop in the evening.
    final library = [
      for (var i = 0; i < 8; i++) _s('am$i', genres: ['Roots Reggae'], hour: 8),
      for (var i = 0; i < 10; i++) _s('reggae$i', genres: ['Reggae']),
      for (var i = 0; i < 8; i++) _s('pm$i', genres: ['Hip-Hop'], hour: 19),
      for (var i = 0; i < 10; i++) _s('rap$i', genres: ['Rap']),
    ];

    test("what's played then, topped up with its genres, none of the evening's", () {
      final mix = dayPartMix(library, DayPart.morning, const PlayTimes({}), random: Random(1));
      expect(_ids(mix), containsAll([for (var i = 0; i < 8; i++) 'am$i']));
      expect(mix.where((s) => s.id.startsWith('reggae')), isNotEmpty, reason: 'topped up with reggae');
      expect(mix.where((s) => s.id.startsWith('pm') || s.id.startsWith('rap')), isEmpty);
    });

    test("this device's plays count too", () {
      final times = PlayTimes({
        for (var i = 0; i < 6; i++) 'rap$i': [3, 0, 0, 0],
      });
      final mix = dayPartMix(library, DayPart.morning, times, random: Random(1));
      expect(_ids(mix), containsAll([for (var i = 0; i < 6; i++) 'rap$i']));
    });

    test('none until enough has been played then', () {
      final few = [...library.where((s) => !s.id.startsWith('am')), ...library.where((s) => s.id.startsWith('am')).take(5)];
      expect(dayPartMix(few, DayPart.morning, const PlayTimes({}), random: Random(1)), isEmpty);
      expect(themedMixes(few, const PlayTimes({}), DateTime(2026, 12, 10, 9)).map((m) => m.id), isNot(contains('time:morning')));
    });

    test('Discover songs in its genres join, up to a fifth', () {
      final discover = [
        for (var i = 0; i < 10; i++) _s('dr$i', genres: ['Dancehall']),
        _s('dh', genres: ['Trap']),
      ];
      final mix = dayPartMix(library, DayPart.morning, const PlayTimes({}), random: Random(2), discover: discover);
      expect(mix.where((s) => s.id.startsWith('dr')), hasLength(6), reason: 'a fifth of 30');
      expect(_ids(mix), isNot(contains('dh')), reason: "hip-hop isn't the morning's");
    });
  });

  group('genre and decade mixes', () {
    final library = [
      for (var i = 0; i < 40; i++) _s('r$i', genres: [i.isEven ? 'Reggae' : 'Roots Reggae'], year: 1975, plays: i),
      for (var i = 0; i < 20; i++) _s('g$i', genres: ['Gospel', 'International'], year: 2021),
      _s('both', genres: ['Reggae', 'Gospel'], year: 1985),
    ];

    test('a genre mix: only that family, up to 30', () {
      final mix = genreMix(library, 'gospel', random: Random(3));
      expect(mix, hasLength(21));
      expect(mix.every((s) => s.id.startsWith('g') || s.id == 'both'), isTrue);
      expect(genreMix(library, 'reggae', random: Random(3)), hasLength(30));
    });

    test('the more played are likelier', () {
      var top = 0, bottom = 0;
      for (var seed = 0; seed < 40; seed++) {
        final ids = _ids(genreMix(library, 'reggae', random: Random(seed), size: 10));
        top += ids.where((id) => ['r39', 'r38', 'r37'].contains(id)).length;
        bottom += ids.where((id) => ['r0', 'r1', 'r2'].contains(id)).length;
      }
      expect(top, greaterThan(bottom * 1.5));
    });

    test('a decade mix: only songs from it, Discover ones too', () {
      final mix = decadeMix(library, 2020, random: Random(4), discover: [_s('d21', year: 2024), _s('d99', year: 1999)]);
      expect(mix.every((s) => (s.year ?? 0) >= 2020), isTrue);
      expect(_ids(mix), contains('d21'));
    });

    test('Home gets genres and a decade with enough songs, never a catch-all, and they change by round', () {
      final seen = <String>{};
      for (var round = 0; round < 20; round++) {
        final mixes = themedMixes(library, const PlayTimes({}), DateTime(2026, 12, 10, 14), round: round);
        seen.addAll(mixes.map((m) => m.id));
        expect(mixes.where((m) => m.id.startsWith('genre:')), hasLength(2));
        expect(mixes.where((m) => m.id.startsWith('decade:')), hasLength(1));
      }
      expect(seen, containsAll(['genre:reggae', 'genre:gospel', 'decade:1970', 'decade:2020']));
      expect(seen, isNot(contains('decade:1980')), reason: 'one song');
      expect(seen.where((id) => id.contains('international')), isEmpty);
      expect(seen.where((id) => id.startsWith('time:')), isEmpty, reason: 'nothing played this afternoon');
    });

    test('names and titles', () {
      final mixes = {
        for (final m in themedMixes(library, const PlayTimes({}), DateTime(2026, 12, 10, 14), round: 3)) m.id: m,
      };
      for (final m in mixes.values) {
        expect(m.title, '${m.name} mix');
      }
      expect(mixes['decade:1970']?.name ?? mixes['decade:2020']!.name, anyOf('1970s', '2020s'));
    });

    test('opened by id; one it doesn\'t know is empty', () {
      const times = PlayTimes({});
      expect(_ids(themedMix('genre:gospel', library, times, random: Random(5))), _ids(genreMix(library, 'gospel', random: Random(5))));
      expect(themedMix('time:brunch', library, times, random: Random(5)), isEmpty);
      expect(themedMix('decade:soon', library, times, random: Random(5)), isEmpty);
      expect(isThemedMix('genre:gospel'), isTrue);
      expect(isThemedMix('ar-123'), isFalse);
    });
  });
}
