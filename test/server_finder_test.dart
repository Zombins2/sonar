// Finding a music server on the home network (the TV's sign-in), with a real
// HTTP server standing in for Navidrome where it matters.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/data/subsonic/server_finder.dart';

const navidromePing =
    '{"subsonic-response":{"status":"failed","version":"1.16.1","type":"navidrome",'
    '"serverVersion":"0.64.2 (10114574)","openSubsonic":true,'
    '"error":{"code":10,"message":"missing parameter: \'u\'"}}}';

void main() {
  group('neighbours', () {
    test('every address in each home network this device is on', () {
      final n = ServerFinder.neighbours(['192.168.1.60', '10.0.0.7']);
      expect(n.length, 508);
      expect(n.first, '192.168.1.1');
      expect(n, contains('192.168.1.254'));
      expect(n, contains('10.0.0.1'));
      expect(n, isNot(contains('192.168.1.0')));
      expect(n, isNot(contains('192.168.1.255')));
    });

    test('never outside a home network', () {
      expect(ServerFinder.neighbours(['8.8.8.8', '127.0.0.1', '100.64.1.2']), isEmpty);
    });

    test('two addresses in one network are looked through once', () {
      expect(ServerFinder.neighbours(['192.168.1.5', '192.168.1.6']).length, 254);
    });
  });

  group('parsePing', () {
    test("Navidrome's answer without a login names it", () {
      final s = ServerFinder.parsePing('http://192.168.1.40:4533', navidromePing)!;
      expect(s.url, 'http://192.168.1.40:4533');
      expect(s.kind, 'navidrome');
      expect(s.version, '0.64.2');
      expect(s.label, 'navidrome 0.64.2 at http://192.168.1.40:4533');
    });

    test('a plain Subsonic answer counts too', () {
      final s = ServerFinder.parsePing('http://h:4040', '{"subsonic-response":{"status":"failed"}}')!;
      expect(s.kind, 'subsonic');
      expect(s.version, isNull);
    });

    test('anything else does not', () {
      for (final body in ['<html>router</html>', '{"status":"ok"}', '[]', '']) {
        expect(ServerFinder.parsePing('http://h:4533', body), isNull, reason: body);
      }
    });
  });

  group('find', () {
    test('asks every neighbour on every port and lists what answered, in address order', () async {
      final asked = <String>{};
      final finder = ServerFinder(
        ownAddresses: () async => ['192.168.1.60'],
        probe: (host, port) async {
          asked.add('$host:$port');
          // The lower address answers last: the list must still be in address order.
          if (host == '192.168.1.9') await Future<void>.delayed(const Duration(milliseconds: 30));
          if (host == '192.168.1.40' && port == 4533) {
            return const FoundServer(url: 'http://192.168.1.40:4533', kind: 'navidrome');
          }
          if (host == '192.168.1.9' && port == 4040) {
            return const FoundServer(url: 'http://192.168.1.9:4040', kind: 'subsonic');
          }
          if (host == '192.168.1.50') throw const SocketException('refused');
          return null;
        },
      );
      final found = await finder.find();
      expect(asked.length, 254 * 2);
      expect(found.map((s) => s.url), ['http://192.168.1.9:4040', 'http://192.168.1.40:4533']);
    });

    test('no home network: nothing to ask', () async {
      var probes = 0;
      final finder = ServerFinder(
        ownAddresses: () async => ['100.101.102.103'],
        probe: (_, _) async {
          probes++;
          return null;
        },
      );
      expect(await finder.find(), isEmpty);
      expect(probes, 0);
    });
  });

  group('pingProbe (real HTTP)', () {
    late HttpServer server;
    var body = navidromePing;
    final paths = <String>[];

    setUp(() async {
      paths.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((rq) {
        paths.add(rq.uri.toString());
        rq.response
          ..write(body)
          ..close();
      });
    });
    tearDown(() => server.close(force: true));

    test('finds a Navidrome, asking only a ping with no login', () async {
      body = navidromePing;
      final s = await ServerFinder.pingProbe('127.0.0.1', server.port);
      expect(s?.kind, 'navidrome');
      expect(s?.url, 'http://127.0.0.1:${server.port}');
      expect(paths.single, startsWith('/rest/ping?'));
      expect(paths.single, isNot(contains('u=')), reason: 'no username sent');
      expect(paths.single, isNot(contains('t=')), reason: 'no token sent');
    });

    test('something else answering is not a music server', () async {
      body = '<html>router login</html>';
      expect(await ServerFinder.pingProbe('127.0.0.1', server.port), isNull);
    });

    test('nothing listening fails, and find() skips it', () async {
      final port = server.port;
      await server.close(force: true);
      await expectLater(ServerFinder.pingProbe('127.0.0.1', port), throwsA(anything));
    });
  });
}
