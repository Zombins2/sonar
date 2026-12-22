import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/connect/connect_client.dart';
import 'package:sonar/data/soulbeet/download_server.dart';
import 'package:sonar/data/soulbeet/soulbeet_client.dart';
import 'package:sonar/data/soulbeet/soulbeet_downloads.dart';
import 'package:sonar/data/soulbeet/soulbeet_models.dart';
import 'package:sonar/ui/screens/get_music_screen.dart' show phaseLine;

import 'support/fake_soulbeet.dart';

// Get music downloads run by the home server (docs/SOULBEET_PLAN.md): what
// the app hands over, and how it shows them. The server's own tests are
// server/sonar_connect/test_getmusic.py.

typedef Json = Map<String, Object?>;

class FakeServer implements DownloadServer {
  @override
  final ValueNotifier<List<Json>?> jobs = ValueNotifier(null);
  @override
  bool offered = true;
  final asks = <Json>[];
  final looks = <Json>[];
  final cancelled = <String>[];
  final imports = <(String, Object, String)>[];
  int cleared = 0;

  /// How many of the next starts and cancels get lost on the way.
  int lost = 0;
  bool takes = true;
  bool importsAgain = true;

  /// The id answered with, when another device is getting it already.
  String? already;

  @override
  Future<Json?> start(Json ask) async {
    asks.add(ask);
    if (lost > 0) {
      lost--;
      throw const ConnectUnavailable('Not connected to Sonar Connect.');
    }
    return takes ? job(already ?? ask['id']! as String, 'finding') : null;
  }

  @override
  Future<void> look(Json ask) async => looks.add(ask);
  @override
  Future<bool> importAgain(String id, Object choice, String token) async {
    imports.add((id, choice, token));
    return importsAgain;
  }

  @override
  Future<void> cancel(String id) async {
    if (lost > 0) {
      lost--;
      throw const ConnectUnavailable('Not connected to Sonar Connect.');
    }
    cancelled.add(id);
  }

  @override
  Future<void> clear() async => cleared++;
}

Json file(String id, Object state, {String? batch = 'b1', int sent = 0}) => {
  'id': id,
  'source': 'peer1',
  'item': 'x\\$id.flac',
  'size': 1000,
  'transferred': sent,
  'state': state,
  'percent': sent / 10,
  'speed': 10.0,
  'batch_id': batch,
};

Json job(String id, String phase, {List<Json> files = const [], Json more = const {}}) => {
  'id': id,
  'phase': phase,
  'source': 'peer1',
  'quality': 'flac',
  'error': null,
  'other_music': false,
  'retried_release': false,
  'no_answer': 0,
  'started': DateTime(2026, 12, 22).millisecondsSinceEpoch,
  'show': legalizeIt().saved,
  'songs': const <Object>[],
  'release': legalizeIt().mbid,
  'files': files,
  ...more,
};

SbAlbum legalizeIt() =>
    SbAlbum.fromJson(((soulbeetFixture('search_album')['response']! as Map)['results']! as List).first as SbJson);

Future<void> until(bool Function() ok, String what) async {
  for (var i = 0; i < 400; i++) {
    if (ok()) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('timed out waiting for: $what');
}

void main() {
  late FakeSoulbeet soulbeet;
  late SoulbeetClient client;
  late FakeServer server;
  late SoulbeetDownloads downloads;
  var rescans = 0;

  setUp(() async {
    soulbeet = await FakeSoulbeet.start();
    client = SoulbeetClient(base: soulbeet.base, username: FakeSoulbeet.username, password: FakeSoulbeet.password);
    server = FakeServer()..jobs.value = const [];
    rescans = 0;
    downloads = SoulbeetDownloads(
      client: client,
      server: server,
      rescan: () async {
        rescans++;
        return true;
      },
      findInLibrary: (_, _) async => 'nd-1',
      pollEvery: const Duration(milliseconds: 10),
      searchFor: const Duration(seconds: 1),
      handOverAgain: const Duration(milliseconds: 20),
    );
  });

  tearDown(() async {
    downloads.dispose();
    client.close();
    await soulbeet.close();
  });

  test('an album is handed over, with nothing run here', () async {
    final d = await downloads.download(legalizeIt());
    final ask = server.asks.single;
    expect((ask['id'], ask['token']), (d.key, soulbeet.token));
    expect(ask['album'], legalizeIt().request);
    expect(ask['names'], ['Peter Tosh', 'Peter']);
    expect(ask['tracks']! as List, hasLength(9));
    expect(ask['release'], legalizeIt().mbid);
    expect(ask.containsKey('chosen'), isFalse);
    expect((d.onServer, d.phase), (true, AlbumPhase.finding));
    expect(soulbeet.bodiesFor('/api/download/search/start'), isEmpty);
    expect(soulbeet.bodiesFor('/api/downloads/queue'), isEmpty);
    expect(soulbeet.sockets, isEmpty);
  });

  test('...songs and a chosen copy too', () async {
    final tracks = SbAlbumDetail.fromJson(soulbeetFixture('album')['response']! as SbJson).tracks;
    final poll = soulbeetFixture('download_search_poll_done')['response']! as SbJson;
    final copy = SbSourceSearch.fromJson(poll).sources.first;
    final d = await downloads.download(legalizeIt(), tracks: tracks, songs: [tracks[1]], chosen: copy);
    expect(server.asks.single['songs'], [tracks[1].raw]);
    final chosen = server.asks.single['chosen']! as Json;
    expect(chosen['items'], [for (final f in copy.files) f.raw]);
    expect((chosen['source'], chosen['quality']), (copy.user, 'flac'));
    expect(d.label, 'Legalize It · 1 song');
  });

  test('its progress shows as the server tells it, and Open album at the end', () async {
    final d = await downloads.download(legalizeIt());
    server.jobs.value = [
      job(d.key, 'downloading', files: [file('f1', 'InProgress', sent: 500)], more: {'no_answer': 2, 'source': 'bob'}),
    ];
    expect((d.phase, d.fraction, d.source, d.noAnswer), (AlbumPhase.downloading, 0.5, 'bob', 2));
    server.jobs.value = [
      job(d.key, 'downloading', files: [file('f1', 'Queued')], more: {'no_answer': 1, 'source': 'bob'}),
    ];
    expect(phaseLine(d), "Asking bob · FLAC · 1 didn't answer");
    server.jobs.value = [
      job(d.key, 'imported', files: [file('f1', 'Imported', sent: 1000)]),
    ];
    await until(() => d.libraryAlbumId == 'nd-1', 'found in the library');
    expect(rescans, 0, reason: 'the server had Navidrome scan');
    expect(downloads.albums.single, same(d));
  });

  test('those from before the app opened, or another device, show with their album', () async {
    final album = SbAlbum.found(pressing: 'p1', groupId: 'g1', title: 'A', artist: 'B');
    server.jobs.value = [
      job('other-1', 'importing', more: {'show': album.saved}),
    ];
    final d = downloads.albums.single;
    expect((d.phase, d.title, d.onServer), (AlbumPhase.importing, 'A', true));
    expect(downloads.forFound(SbAlbum.found(groupId: 'g1', title: 'A', artist: 'B')), same(d));
    expect(album.request.keys.where((k) => k.startsWith('sonar_')), isEmpty);
    expect(downloads.activeCount, 1);
    // Already known when the screens are made.
    final later = SoulbeetDownloads(client: client, server: server);
    expect(later.albums.single.key, 'other-1');
    later.dispose();
  });

  test("the server's files on Soulbeet's own feed aren't shown twice", () async {
    await downloads.watch();
    await until(() => soulbeet.sockets.isNotEmpty, 'the feed');
    // The feed can be first with it.
    soulbeet.push({
      'Progress': [file('f1', 'Queued')],
    });
    await until(() => downloads.albums.length == 1, 'a stray');
    server.jobs.value = [
      job('job-1', 'downloading', files: [file('f1', 'Queued')]),
    ];
    expect(downloads.albums.map((a) => a.key), ['job-1']);
    // Left for another sharer: the old file's end isn't an album either.
    server.jobs.value = [
      job('job-1', 'downloading', files: [file('f2', 'Queued', batch: 'b2')]),
    ];
    soulbeet.push({
      'Progress': [file('f1', 'Cancelled', batch: null), file('f9', 'InProgress', batch: 'b2')],
    });
    soulbeet.push({
      'Progress': [file('web', 'InProgress', batch: 'web')],
    });
    await until(() => downloads.albums.length == 2, 'the one from the web page');
    expect(downloads.albums.map((a) => a.key), unorderedEquals(['job-1', 'web']));
    expect(downloads.albums.firstWhere((a) => a.key == 'job-1').phase, AlbumPhase.downloading);
  });

  test('a start lost on the way is sent again under the same id', () async {
    server.lost = 2;
    final d = await downloads.download(legalizeIt());
    expect({for (final a in server.asks) a['id']}, {d.key});
    expect((server.asks.length, d.phase), (3, AlbumPhase.finding));
  });

  test('never getting through fails it, and Try again hands it over anew', () async {
    server.lost = 4;
    final d = await downloads.download(legalizeIt());
    expect((d.phase, d.error), (AlbumPhase.failed, 'Not connected to Sonar Connect.'));
    await downloads.tryAgain(d);
    expect(server.asks, hasLength(5));
    expect(server.asks.last['id'], isNot(d.key));
  });

  test('one the server turns down fails', () async {
    server.takes = false;
    final d = await downloads.download(legalizeIt());
    expect((d.phase, d.error), (AlbumPhase.failed, "The server can't take on this download now."));
  });

  test("one another device is getting becomes that one", () async {
    server.already = 'other-1';
    final d = await downloads.download(legalizeIt());
    expect(d.key, 'other-1');
    expect(downloads.albums, hasLength(1));
  });

  test('cancelling asks the server, and says so when it could not', () async {
    final d = await downloads.download(legalizeIt());
    server.jobs.value = [
      job(d.key, 'downloading', files: [file('f1', 'InProgress')]),
    ];
    server.lost = 1;
    await downloads.cancel(d);
    expect(d.phase, AlbumPhase.downloading, reason: 'it goes on');
    await downloads.cancel(d);
    expect(d.phase, AlbumPhase.cancelled);
    expect(server.cancelled, [d.key]);
    server.jobs.value = [job(d.key, 'downloading')];
    expect(d.phase, AlbumPhase.cancelled, reason: 'news from just before');
    expect(soulbeet.bodiesFor('/api/downloads/cancel'), isEmpty);
  });

  test('picking a match goes to the server, with the login', () async {
    final d = await downloads.download(legalizeIt());
    server.jobs.value = [
      job(d.key, 'needsMatch', files: [file('f1', 'ImportSkipped')], more: {'error': 'No close match'}),
    ];
    expect((d.phase, d.error), (AlbumPhase.needsMatch, 'No close match'));
    await downloads.importWith(d, const SbChooseAsIs());
    expect(server.imports, [(d.key, 'AsIs', soulbeet.token)]);
    expect(d.phase, AlbumPhase.importing);
    expect(soulbeet.bodiesFor('/api/downloads/retry-import'), isEmpty);
    server.importsAgain = false;
    await downloads.importWith(d, const SbChooseAsIs());
    expect((d.phase, d.error), (AlbumPhase.needsMatch, 'The server no longer has this download.'));
  });

  test('forgotten by the server: finished ones go, one under way has failed', () async {
    final d = await downloads.download(legalizeIt());
    server.jobs.value = [job(d.key, 'downloading'), job('old', 'imported')];
    expect(downloads.albums, hasLength(2));
    server.jobs.value = const [];
    expect(downloads.albums, [d]);
    expect((d.phase, d.error), (AlbumPhase.failed, 'The server restarted while this was downloading.'));
    downloads.clearFinished();
    expect(server.cleared, 1);
    expect(downloads.albums, isEmpty);
  });

  test('looking ahead asks the server once the album is known, and only then', () async {
    await downloads.lookFor(SbAlbum.found(groupId: 'g', title: 'A', artist: 'B'), const []);
    expect(server.looks, isEmpty, reason: 'no pressing yet');
    await downloads.lookFor(legalizeIt(), const []);
    expect(server.looks.single['album'], legalizeIt().request);
    await downloads.download(legalizeIt());
    await downloads.lookFor(legalizeIt(), const []);
    expect(server.looks, hasLength(1), reason: 'already on its way');
  });

  test('without a server that runs them, and for Discover, downloads run here', () async {
    await downloads.download(legalizeIt(), forDiscover: true);
    server.offered = false;
    final d = await downloads.download(legalizeIt());
    await downloads.lookFor(SbAlbum.fromJson({...legalizeIt().raw, 'id': 'z'}), const []);
    expect([...server.asks, ...server.looks], isEmpty);
    expect(d.onServer, isFalse);
    expect(soulbeet.bodiesFor('/api/downloads/queue'), hasLength(2));
  });

  // ---- With the real relay -------------------------------------------------------

  group('the real relay', () {
    late HttpServer navidrome;
    late Process relay;
    late int port;
    final log = StringBuffer();

    setUp(() async {
      navidrome = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      navidrome.listen((r) {
        r.response.write(
          jsonEncode({
            'subsonic-response': {'status': 'ok'},
          }),
        );
        r.response.close();
      });
      final free = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      port = free.port;
      await free.close();
      relay = await Process.start(
        Platform.isWindows ? 'python' : 'python3',
        ['relay.py'],
        workingDirectory: 'server/sonar_connect',
        environment: {
          'PORT': '$port',
          'HOST': '127.0.0.1',
          'NAVIDROME_URL': 'http://127.0.0.1:${navidrome.port}',
          'SOULBEET_URL': '${soulbeet.base}',
          'STATE_DIR': Directory.systemTemp.path,
        },
      );
      relay.stderr.transform(utf8.decoder).listen(log.write);
      relay.stdout.drain<void>().ignore();
      // Its log is written before it listens: a phone connecting in between
      // is refused.
      var up = false;
      final http = HttpClient();
      final asking = Stopwatch()..start();
      while (!up && asking.elapsed < const Duration(seconds: 20)) {
        try {
          final r = await (await http.getUrl(Uri.parse('http://127.0.0.1:$port/health'))).close();
          await r.drain<void>();
          up = r.statusCode == 200;
        } on IOException {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
      http.close();
      expect(up, isTrue, reason: 'the relay never answered: $log');
      await until(() => '$log'.contains('get music downloads on'), 'the relay to run downloads');
    });

    tearDown(() async {
      relay.kill();
      await relay.exitCode;
      await navidrome.close(force: true);
    });

    ConnectClient connect(String id, {int? via}) => ConnectClient(
      base: Uri.parse('http://127.0.0.1:${via ?? port}'),
      me: ConnectDeviceInfo(id: id, name: id, kind: 'phone'),
      loginProof: () => {'u': 'me', 't': 't', 's': 's'},
      retryDelays: const [Duration(milliseconds: 50)],
    )..start();

    test('goes on with the app closed, and is there when it is opened again', () async {
      // The PC, open all along.
      final pc = connect('pc');
      addTearDown(pc.dispose);
      final onPc = SoulbeetDownloads(client: client, server: pc.downloads);
      addTearDown(onPc.dispose);
      await until(() => pc.downloads.offered, 'the PC connected');

      // The app: opened, an album asked for, closed.
      final phone = connect('phone');
      await until(() => phone.downloads.offered, 'the server to offer it');
      final app = SoulbeetDownloads(client: client, server: phone.downloads);
      final d = await app.download(legalizeIt());
      expect(d.phase, isNot(AlbumPhase.failed), reason: '${d.error}');
      app.dispose();
      await phone.dispose();

      await until(() => soulbeet.bodiesFor('/api/downloads/queue').isNotEmpty, 'the server to ask a sharer');
      final items = ((soulbeet.bodiesFor('/api/downloads/queue').single! as Map)['req'] as Map)['items'] as List;
      Json row(int i, Object state) => {...file('transfer-$i', state, sent: 1000), 'item': (items[i] as Map)['id']};
      void push(Object state) => soulbeet.push({
        'Progress': [for (var i = 0; i < items.length; i++) row(i, state)],
      });
      await until(() => soulbeet.sockets.isNotEmpty, "the server's feed");
      push('Completed');
      // beets isn't sure: this is where it used to need the app.
      push('ImportSkipped');
      await until(() => soulbeet.bodiesFor('/api/downloads/retry-import').isNotEmpty, 'the retry');
      expect((soulbeet.bodiesFor('/api/downloads/retry-import').single! as Map)['choice'], {
        'MusicBrainz': legalizeIt().mbid,
      });
      push('Importing');
      push('Imported');
      await until(() => onPc.albums.any((a) => a.phase == AlbumPhase.imported), 'the PC to see it through');

      final again = connect('phone');
      addTearDown(again.dispose);
      final reopened = SoulbeetDownloads(client: client, server: again.downloads);
      addTearDown(reopened.dispose);
      await until(() => reopened.albums.any((a) => a.phase == AlbumPhase.imported), 'it, imported');
      expect((reopened.albums.single.key, reopened.albums.single.title), (d.key, 'Legalize It'));
      expect('$log', isNot(contains(soulbeet.token)));
      reopened.clearFinished();
      await until(() => again.downloads.jobs.value!.isEmpty, 'cleared on the server');
    });

    test('back in front after a dead connection, it connects again at once', () async {
      // Like a phone in the background: the connection stays up, silent.
      final sockets = <Socket>[];
      final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(proxy.close);
      var frozen = false;
      var connections = 0;
      proxy.listen((a) async {
        connections++;
        final b = await Socket.connect('127.0.0.1', port);
        sockets.addAll([a, b]);
        a.listen(b.add, onDone: b.destroy, onError: (_) => b.destroy());
        b.listen((x) => frozen ? null : a.add(x), onDone: a.destroy, onError: (_) => a.destroy());
      });
      final phone = connect('phone', via: proxy.port)..quietAtMost = const Duration(milliseconds: 300);
      addTearDown(phone.dispose);
      await until(() => phone.status.value == ConnectStatus.online, 'online');
      final before = connections;
      phone.wake();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect((connections, phone.status.value), (before, ConnectStatus.online), reason: 'heard from just now');
      frozen = true;
      await Future<void>.delayed(const Duration(milliseconds: 400));
      frozen = false;
      phone.wake();
      await until(() => connections > before && phone.status.value == ConnectStatus.online, 'online again');
    });

    test('over plain HTTP to another computer it is never offered', () async {
      final far = ConnectClient(
        base: Uri.parse('http://192.0.2.1:4534'),
        me: const ConnectDeviceInfo(id: 'x', name: 'x', kind: 'pc'),
        loginProof: () => const {},
      );
      expect(far.downloads.offered, isFalse);
      await far.dispose();
    });
  });
}
