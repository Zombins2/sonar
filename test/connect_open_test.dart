// Opening Sonar Connect's event stream when the server takes the request and
// says nothing: the app used to wait forever, showing "connecting".
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/connect/connect_client.dart';

/// A relay on plain sockets, to see when the app hangs up. It answers every
/// hello; /events gets an answer only while [healthy].
class _Relay {
  _Relay(this._server) {
    _server.listen(_serve);
  }
  static Future<_Relay> start() async => _Relay(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));

  final ServerSocket _server;
  final _sockets = <Socket>[];
  bool healthy = false;

  /// Each /events asked for, and whether the app has hung up on it.
  final events = <Socket>[];
  final hungUp = <Socket>{};

  Uri get base => Uri.parse('http://127.0.0.1:${_server.port}');

  void _serve(Socket socket) {
    _sockets.add(socket);
    socket.done.ignore();
    final got = StringBuffer();
    var answered = false;
    void gone() {
      hungUp.add(socket);
      socket.destroy();
    }

    socket.listen(
      (bytes) {
        got.write(latin1.decode(bytes));
        final text = '$got';
        final head = text.indexOf('\r\n\r\n');
        if (answered || head < 0) return;
        final length = RegExp(r'content-length: (\d+)', caseSensitive: false).firstMatch(text)?.group(1) ?? '0';
        if (text.length < head + 4 + int.parse(length)) return;
        answered = true;
        if (text.startsWith('POST /hello ')) {
          const body = '{"session":"s"}';
          socket.write('HTTP/1.1 200 OK\r\nContent-Length: ${body.length}\r\nConnection: close\r\n\r\n$body');
          unawaited(socket.close().catchError((Object _) {}));
        } else {
          events.add(socket);
          if (healthy) open(socket);
        }
      },
      onDone: gone,
      onError: (Object _) => gone(),
    );
  }

  void open(Socket socket) =>
      socket.write('HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n');

  Future<void> close() async {
    for (final s in _sockets) {
      s.destroy();
    }
    await _server.close();
  }
}

Future<void> _until(bool Function() ok, String what) async {
  for (var i = 0; i < 250; i++) {
    if (ok()) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('timed out waiting for: $what');
}

void main() {
  late _Relay relay;
  late ConnectClient app;
  var onlines = 0;

  setUp(() async {
    relay = await _Relay.start();
    onlines = 0;
    app = ConnectClient(
      base: relay.base,
      me: const ConnectDeviceInfo(id: 'phone', name: 'Phone', kind: 'phone'),
      loginProof: () => const {},
      retryDelays: const [Duration(milliseconds: 50)],
      openLimit: const Duration(milliseconds: 500),
    )..onOnline = () => onlines++;
  });

  tearDown(() async {
    await app.dispose();
    await relay.close();
  });

  test('a server that takes the request and never answers is hung up on, and asked again', () async {
    app.start();
    await _until(() => relay.events.isNotEmpty, 'the first ask');
    final first = relay.events.first;
    expect(app.status.value, ConnectStatus.connecting);
    relay.healthy = true;
    await _until(() => app.status.value == ConnectStatus.online, 'online once the server is well');
    await _until(() => relay.hungUp.contains(first), 'the first ask to be dropped');

    // Its answer coming after all changes nothing.
    final asks = relay.events.length;
    try {
      relay.open(first);
    } on Object {
      // Nobody there, as it should be.
    }
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect((app.status.value, onlines, relay.events.length), (ConnectStatus.online, 1, asks));
    expect(relay.events.where((s) => !relay.hungUp.contains(s)), hasLength(1), reason: 'one connection');
  });

  test('a stream that is open but quiet is left alone', () async {
    relay.healthy = true;
    app.start();
    await _until(() => app.status.value == ConnectStatus.online, 'online');
    await Future<void>.delayed(const Duration(milliseconds: 1500)); // Three times the limit.
    expect((app.status.value, onlines, relay.events.length), (ConnectStatus.online, 1, 1));
    expect(relay.hungUp.contains(relay.events.single), isFalse);
  });

  test('ten seconds, unless told otherwise', () {
    final plain = ConnectClient(base: relay.base, me: app.me, loginProof: () => const {});
    expect(plain.openLimit, const Duration(seconds: 10));
    unawaited(plain.dispose());
  });
}
