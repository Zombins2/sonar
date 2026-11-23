// Loops: which one plays, and the Connect client's calls end to end against
// the real relay (server/sonar_connect, run with Python) with real ffmpeg.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/connect/connect_client.dart';
import 'package:sonar/connect/loops.dart';

import 'support/player_harness.dart';

const _user = 'tester';
const _password = 'loops-test-only-pw';

Map<String, String> _proof() {
  final salt = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
  return {'u': _user, 't': md5.convert(utf8.encode(_password + salt)).toString(), 's': salt};
}

Future<HttpServer> _fakeNavidrome() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((r) {
    final q = r.uri.queryParameters;
    final ok = q['u'] == _user && q['t'] == md5.convert(utf8.encode(_password + (q['s'] ?? ''))).toString();
    r.response
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'subsonic-response': {'status': ok ? 'ok' : 'failed'}}))
      ..close();
  });
  return server;
}

Loop _l(String id, LoopKind kind, [String target = '']) => Loop(id: id, kind: kind, target: target);

void main() {
  group('which loop plays', () {
    final loops = [
      _l('s', LoopKind.song, 'song-1'),
      _l('a', LoopKind.album, 'album-1'),
      _l('r', LoopKind.artist, 'artist-1'),
      _l('p', LoopKind.pool),
    ];
    String? pick(String song, {String? album, String? artist, List<Loop>? from}) =>
        loopFor(from ?? loops, songId: song, albumId: album, artistId: artist)?.id;

    test('the most particular one', () {
      expect(pick('song-1', album: 'album-1', artist: 'artist-1'), 's');
      expect(pick('song-2', album: 'album-1', artist: 'artist-1'), 'a');
      expect(pick('song-2', album: 'album-9', artist: 'artist-1'), 'r');
      expect(pick('song-2', album: 'album-9', artist: 'artist-9'), 'p', reason: 'the general pool last');
      expect(pick('song-2', from: loops.take(3).toList()), isNull);
    });

    test("an album's loops take turns across its songs, the same one each time for a song", () {
      final two = [_l('a1', LoopKind.album, 'album-1'), _l('a2', LoopKind.album, 'album-1')];
      final picks = {for (var i = 0; i < 20; i++) pick('song-$i', album: 'album-1', from: two)};
      expect(picks, {'a1', 'a2'});
      expect(pick('song-3', album: 'album-1', from: two), pick('song-3', album: 'album-1', from: two));
    });

    test('reads what the server sends, and skips what it should not', () {
      final l = Loop.fromJson({'id': 'x1', 'kind': 'album', 'target': 'al', 'seconds': 12.5, 'bytes': 9});
      expect((l!.kind, l.target, l.seconds, l.bytes), (LoopKind.album, 'al', 12.5, 9));
      expect(Loop.fromJson({'id': 'x', 'kind': 'playlist'}), isNull);
      expect(Loop.fromJson({'kind': 'song'}), isNull);
      expect(Loop.fromJson('nonsense'), isNull);
    });
  });

  group('on the real relay', () {
    late HttpServer navidrome;
    late Process relay;
    late int port;
    late Directory state;
    late ConnectClient client;
    final log = StringBuffer();

    setUpAll(() async {
      navidrome = await _fakeNavidrome();
      state = await Directory.systemTemp.createTemp('sonar-loops-');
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
          'STATE_DIR': state.path,
        },
      );
      relay.stderr.transform(utf8.decoder).listen(log.write);
      relay.stdout.drain<void>();
      client = ConnectClient(
        base: Uri.parse('http://127.0.0.1:$port'),
        me: const ConnectDeviceInfo(id: 'loops-pc', name: 'PC', kind: 'pc'),
        loginProof: _proof,
        retryDelays: const [Duration(milliseconds: 200)],
      )..start();
      await waitFor(() => client.status.value == ConnectStatus.online, timeout: const Duration(seconds: 20));
    });

    tearDownAll(() async {
      await client.dispose();
      relay.kill();
      await navidrome.close(force: true);
      await state.delete(recursive: true);
    });

    Future<File> clip(String name, List<String> args) async {
      final f = File('${state.path}/$name');
      final r = await Process.run('ffmpeg', ['-nostdin', '-y', '-v', 'error', ...args, f.path]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      return f;
    }

    test('add a loop, see it listed, fetch it, remove it', () async {
      final f = await clip('c.mp4', ['-f', 'lavfi', '-i', 'testsrc2=size=320x180:rate=10:duration=2', '-c:v', 'libx264']);
      final loop = await client.addLoop(LoopKind.album, 'album-1', f);
      expect((loop.kind, loop.target), (LoopKind.album, 'album-1'));
      expect(loop.seconds, closeTo(2, 0.3));
      expect((await client.loops()).map((l) => l.id), [loop.id]);

      final url = client.loopUrl(loop.id)!;
      expect(url.queryParameters['session'], isNotEmpty, reason: 'players get the session in the address');
      final http = HttpClient();
      final r = await (await http.getUrl(url)).close();
      final bytes = await r.fold<int>(0, (n, b) => n + b.length);
      expect(r.statusCode, 200);
      expect(r.headers.contentType?.mimeType, 'video/mp4');
      expect(bytes, greaterThan(1000));
      final still = await (await http.getUrl(client.loopUrl(loop.id, still: true)!)).close();
      await still.drain<void>();
      expect(still.statusCode, 200);
      http.close();

      await client.removeLoop(loop.id);
      expect(await client.loops(), isEmpty);
    });

    test("a file that isn't a video says so", () async {
      final junk = File('${state.path}/junk.mp4')..writeAsBytesSync(List.generate(5000, (i) => i * 7 % 256));
      await expectLater(
        client.addLoop(LoopKind.song, 'song-1', junk),
        throwsA(isA<ConnectUnavailable>().having((e) => e.message, 'message', contains("isn't a video"))),
      );
    });
  });
}
