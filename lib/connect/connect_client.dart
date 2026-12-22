import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../data/soulbeet/download_server.dart';
import '../data/subsonic/subsonic_client.dart';
import 'loops.dart';

/// Sonar Connect: this account's other devices, what they're playing, and
/// commands between them, through the relay beside Navidrome
/// (`server/sonar_connect`, design in docs/CONNECT_PLAN.md).

enum ConnectStatus { off, connecting, online, unavailable }

class ConnectDeviceInfo {
  const ConnectDeviceInfo({required this.id, required this.name, required this.kind});
  final String id;
  final String name;

  /// `pc` or `phone`.
  final String kind;

  Map<String, Object?> toJson() => {'id': id, 'name': name, 'kind': kind};
}

/// Another device on the account, and the last state it sent.
@immutable
class ConnectDevice {
  const ConnectDevice({
    required this.id,
    required this.name,
    required this.kind,
    required this.state,
    required this.positionAt,
  });

  final String id;
  final String name;
  final String kind;
  final Map<String, Object?> state;

  /// When `positionMs` arrived. While playing, the song has moved on since.
  final DateTime positionAt;

  ConnectDevice merge(Map<String, Object?> patch, DateTime now) => ConnectDevice(
    id: id,
    name: name,
    kind: kind,
    state: {...state, ...patch},
    positionAt: patch.containsKey('positionMs') ? now : positionAt,
  );

  bool get playing => state['playing'] == true;
  bool get hasSong => state['song'] is Map;

  /// Playing with sound coming out: not still opening or buffering the
  /// stream. (Older reports without `ready` count as ready.)
  bool get audible => playing && state['ready'] != false;

  /// Where its song is up to now.
  Duration position(DateTime now) {
    var ms = (state['positionMs'] as num?)?.toInt() ?? 0;
    if (audible) ms += now.difference(positionAt).inMilliseconds;
    final total = (state['durationMs'] as num?)?.toInt() ?? 0;
    return Duration(milliseconds: total > 0 ? ms.clamp(0, total) : max(0, ms));
  }
}

/// A song removed from Discover, so it isn't downloaded again.
class RemovedSong {
  const RemovedSong({required this.artist, required this.title});
  final String artist;
  final String title;
}

/// Discover on the server (`GET /discover`): Navidrome's Discover library
/// and what was removed from it.
class DiscoverServer {
  const DiscoverServer({required this.library, this.removed = const []});

  factory DiscoverServer.fromJson(Map<String, Object?> j) => DiscoverServer(
    library: j['library'] == null ? null : '${j['library']}',
    removed: [
      for (final r in (j['removed'] is List ? j['removed']! as List : const []).whereType<Map<Object?, Object?>>())
        RemovedSong(artist: '${r['artist'] ?? ''}', title: '${r['title'] ?? ''}'),
    ],
  );

  /// Navidrome's id for the Discover library (its music folder id).
  final String? library;
  final List<RemovedSong> removed;
}

/// What a keep or remove did: the songs done, and why the others weren't.
class DiscoverResult {
  const DiscoverResult(this.done, this.failed);
  final List<String> done;
  final Map<String, String> failed;
}

/// Sonar Connect couldn't do it: not connected, or the server failed.
class ConnectUnavailable implements Exception {
  const ConnectUnavailable(this.message);
  final String message;
  @override
  String toString() => message;
}

class ConnectCommand {
  const ConnectCommand(this.from, this.cmd, this.args);
  final String from;
  final String cmd;
  final Map<String, Object?> args;
}

/// A [ValueListenable] as a stream: its value now, then each change.
Stream<T> valueStream<T>(ValueListenable<T> v) {
  late final StreamController<T> c;
  void emit() => c.add(v.value);
  c = StreamController<T>(
    onListen: () {
      v.addListener(emit);
      emit();
    },
    onCancel: () => v.removeListener(emit),
  );
  return c.stream;
}

/// The relay's own port on the server.
const connectPort = 4534;

/// The relay's address for a server: beside Navidrome at `/sonar-connect`
/// (Tailscale serves both), or straight to its port for a login to this same
/// computer or, from the TV, to the server's home-network address (a TV
/// can't join Tailscale; the server publishes the port on the home network
/// for it, see server/README.md).
Uri connectBaseFor(String serverUrl) {
  final uri = Uri.parse(serverUrl.trim());
  if (uri.scheme == 'http' && SubsonicClient.isLoopback(uri.host)) return Uri.parse('http://127.0.0.1:$connectPort');
  if (uri.scheme == 'http' && SubsonicClient.isHomeNetwork(uri.host)) {
    return Uri(scheme: 'http', host: uri.host, port: connectPort);
  }
  final path = uri.path.endsWith('/') ? uri.path.substring(0, uri.path.length - 1) : uri.path;
  return Uri(scheme: uri.scheme, host: uri.host, port: uri.hasPort ? uri.port : null, path: '$path/sonar-connect');
}

class ConnectClient {
  ConnectClient({
    required this.base,
    required this.me,
    required this.loginProof,
    HttpClient? http,
    this.retryDelays = const [Duration(seconds: 1), Duration(seconds: 3), Duration(seconds: 10), Duration(seconds: 30)],
    this.silenceLimit = const Duration(seconds: 40),
    this.openLimit = const Duration(seconds: 10),
  }) : _http = http ?? HttpClient() {
    _http.connectionTimeout = const Duration(seconds: 8);
  }

  final Uri base;
  final ConnectDeviceInfo me;

  /// A fresh `{u, t, s}` for each hello.
  final Map<String, String> Function() loginProof;
  final List<Duration> retryDelays;

  /// The relay writes at least every 15 s; nothing for this long means the
  /// connection died quietly (a phone changing networks).
  final Duration silenceLimit;

  /// How long the relay may take to open the event stream. Once it's open,
  /// [silenceLimit] watches it.
  final Duration openLimit;
  final HttpClient _http;

  /// The account's other devices, by id.
  final devices = ValueNotifier<Map<String, ConnectDevice>>(const {});
  final status = ValueNotifier(ConnectStatus.off);

  /// Get music downloads run by the server.
  late final DownloadServer downloads = _RelayDownloads(this);
  final _jobs = ValueNotifier<List<Map<String, Object?>>?>(null);
  final _commands = StreamController<ConnectCommand>.broadcast();
  Stream<ConnectCommand> get commands => _commands.stream;

  /// Each time the connection comes up: send this device's whole state.
  VoidCallback? onOnline;

  bool _running = false;
  String? _session;
  int _failures = 0;
  Timer? _retry;
  Timer? _silence;
  StreamSubscription<String>? _events;

  /// When the relay last wrote anything, and how to hang up on it.
  final _heard = Stopwatch();
  VoidCallback? _hangUp;

  /// The app is back in front. A phone's connection dies unnoticed while the
  /// app is in the background: if the relay's been quiet for longer than it
  /// ever is, connect again now rather than when [silenceLimit] is up.
  void wake() {
    if (!_running) return;
    if (_retry?.isActive ?? false) {
      _retry!.cancel();
      unawaited(_connect());
    } else if (_session != null && _heard.elapsed > quietAtMost) {
      _failures = 0;
      _hangUp?.call();
    }
  }

  /// The relay writes every 15 s at least.
  Duration quietAtMost = const Duration(seconds: 17);

  void start() {
    if (_running) return;
    _running = true;
    unawaited(_connect());
  }

  Future<void> dispose() async {
    _running = false;
    _retry?.cancel();
    _silence?.cancel();
    await _events?.cancel();
    _session = null;
    _http.close(force: true);
    status.value = ConnectStatus.off;
    devices.value = const {};
    await _commands.close();
  }

  Uri _url(String path) => base.replace(path: '${base.path}$path');

  Future<void> _connect() async {
    if (!_running) return;
    if (status.value != ConnectStatus.unavailable) status.value = ConnectStatus.connecting;
    try {
      final hello = await _post('/hello', {...loginProof(), 'device': me.toJson()}, session: null);
      final session = hello.$2['session'];
      if (hello.$1 != 200 || session is! String) throw const HttpException('hello refused');
      final request = await _http.getUrl(_url('/events'));
      request.headers
        ..set(HttpHeaders.authorizationHeader, 'Bearer $session')
        ..set(HttpHeaders.acceptHeader, 'text/event-stream');
      final response = await request.close().timeout(
        openLimit,
        onTimeout: () {
          request.abort(); // So a late answer has nobody to reach.
          throw const HttpException('events never opened');
        },
      );
      if (response.statusCode != 200) {
        await response.drain<void>();
        throw const HttpException('events refused');
      }
      if (!_running) return;
      _session = session;
      _failures = 0;
      status.value = ConnectStatus.online;
      onOnline?.call();
      await _read(response);
    } catch (_) {
      // Retried below.
    }
    _session = null;
    _silence?.cancel();
    if (!_running) return;
    devices.value = const {};
    _failures++;
    // Say "unavailable" once it has failed a few times, not on a blip.
    status.value = _failures >= 3 ? ConnectStatus.unavailable : ConnectStatus.connecting;
    _retry = Timer(retryDelays[min(_failures - 1, retryDelays.length - 1)], _connect);
  }

  Future<void> _read(HttpClientResponse response) {
    final done = Completer<void>();
    String? event;
    final data = StringBuffer();
    void hangUp() {
      unawaited(_events?.cancel());
      if (!done.isCompleted) done.complete();
    }

    _hangUp = hangUp;
    void quiet() {
      _heard
        ..reset()
        ..start();
      _silence?.cancel();
      _silence = Timer(silenceLimit, hangUp);
    }

    quiet();
    _events = response
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (line) {
            quiet();
            if (line.isEmpty) {
              if (event != null && data.isNotEmpty) _dispatch(event!, data.toString());
              event = null;
              data.clear();
            } else if (line.startsWith('event:')) {
              event = line.substring(6).trim();
            } else if (line.startsWith('data:')) {
              if (data.isNotEmpty) data.write('\n');
              data.write(line.substring(5).trimLeft());
            }
          },
          onDone: () => done.isCompleted ? null : done.complete(),
          onError: (Object _) => done.isCompleted ? null : done.complete(),
          cancelOnError: true,
        );
    return done.future;
  }

  void _dispatch(String event, String raw) {
    final Object? data;
    try {
      data = jsonDecode(raw);
    } catch (_) {
      return;
    }
    final now = DateTime.now();
    switch (event) {
      case 'devices' when data is List:
        devices.value = {
          for (final d in data.whereType<Map<String, Object?>>())
            if (d['id'] is String && d['id'] != me.id)
              d['id']! as String: ConnectDevice(
                id: d['id']! as String,
                name: '${d['name'] ?? ''}',
                kind: '${d['kind'] ?? ''}',
                state: d['state'] is Map<String, Object?> ? d['state']! as Map<String, Object?> : const {},
                positionAt: now,
              ),
        };
      case 'state' when data is Map<String, Object?>:
        final id = data['id'];
        final patch = data['state'];
        final known = devices.value[id];
        if (known != null && patch is Map<String, Object?>) {
          devices.value = {...devices.value, known.id: known.merge(patch, now)};
        }
      case 'command' when data is Map<String, Object?>:
        final cmd = data['cmd'];
        if (cmd is String && data['from'] is String) {
          _commands.add(ConnectCommand(data['from']! as String, cmd, data));
        }
      case 'getmusic' when data is List:
        _jobs.value = data.whereType<Map<String, Object?>>().toList();
      case 'getmusic_job' when data is Map<String, Object?>:
        _oneJob(data);
    }
  }

  void _oneJob(Map<String, Object?> job) => _jobs.value = [...?_jobs.value?.where((j) => j['id'] != job['id']), job];

  // ---- Sending ----------------------------------------------------------------

  Map<String, Object?> _pending = {};
  bool _sending = false;

  /// Sends changes to this device's state. Changes made while one is in flight
  /// go out together after it.
  void publish(Map<String, Object?> patch) {
    _pending.addAll(patch);
    unawaited(_flush());
  }

  Future<void> _flush() async {
    if (_sending || _session == null || _pending.isEmpty) return;
    _sending = true;
    final body = _pending;
    _pending = {};
    try {
      await _post('/state', body, session: _session);
    } catch (_) {
      // The reconnect sends the whole state again.
    } finally {
      _sending = false;
    }
    if (_pending.isNotEmpty) unawaited(_flush());
  }

  /// Asks device [to] to do [cmd]. False if it isn't connected.
  ///
  /// [args] can't use `to`, `cmd` or `from`: the relay addresses and signs
  /// commands with those.
  Future<bool> send(String to, String cmd, [Map<String, Object?> args = const {}]) async {
    assert(!args.containsKey('to') && !args.containsKey('cmd') && !args.containsKey('from'), 'reserved key in $args');
    final session = _session;
    if (session == null) return false;
    try {
      final r = await _post('/command', {...args, 'to': to, 'cmd': cmd}, session: session);
      return r.$1 == 200;
    } catch (_) {
      return false;
    }
  }

  /// Asks the relay to have Navidrome scan for new music (an album Soulbeet
  /// just filed). True if a scan started or one is already running; false if
  /// the relay can't (not connected, or no admin login set up on the server).
  Future<bool> rescan() async {
    final session = _session;
    if (session == null) return false;
    try {
      final r = await _post('/rescan', const {}, session: session);
      return r.$1 == 200;
    } catch (_) {
      return false;
    }
  }

  /// Discover on the server, or null when the server has it off. Throws
  /// [ConnectUnavailable] while not connected or when the server can't say.
  Future<DiscoverServer?> discover() async {
    final (status, body) = await _discoverCall('GET', '/discover', null);
    if (status == 503 && body['discover'] == 'off') return null;
    if (status != 200) throw const ConnectUnavailable('The server couldn\'t say what\'s in Discover.');
    return DiscoverServer.fromJson(body);
  }

  /// Moves Discover songs into the library (by Navidrome song id).
  Future<DiscoverResult> keep(List<String> songIds) => _discoverChange('/discover/keep', songIds);

  /// Deletes Discover songs from the server.
  Future<DiscoverResult> remove(List<String> songIds) => _discoverChange('/discover/remove', songIds);

  Future<DiscoverResult> _discoverChange(String path, List<String> songIds) async {
    final (status, body) = await _discoverCall('POST', path, {'songs': songIds});
    if (status == 503) throw const ConnectUnavailable('Discover is off on the server.');
    if (status != 200) throw const ConnectUnavailable('The server couldn\'t do that just now.');
    final failed = body['failed'] is Map ? (body['failed']! as Map).cast<Object?, Object?>() : const {};
    return DiscoverResult(
      [for (final d in body['done'] is List ? body['done']! as List : const []) '$d'],
      {for (final e in failed.entries) '${e.key}': '${e.value}'},
    );
  }

  Future<(int, Map<String, Object?>)> _discoverCall(String method, String path, Map<String, Object?>? body) async {
    final session = _session;
    if (session == null) throw const ConnectUnavailable('Not connected to Sonar Connect.');
    try {
      if (body != null) return await _post(path, body, session: session);
      final request = await _http.openUrl(method, _url(path)).timeout(const Duration(seconds: 10));
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $session');
      final response = await request.close().timeout(const Duration(seconds: 10));
      final text = await response.transform(utf8.decoder).join().timeout(const Duration(seconds: 10));
      Object? json;
      try {
        json = text.isEmpty ? null : jsonDecode(text);
      } catch (_) {}
      return (response.statusCode, json is Map<String, Object?> ? json : const <String, Object?>{});
    } on ConnectUnavailable {
      rethrow;
    } catch (_) {
      throw const ConnectUnavailable('Can\'t reach Sonar Connect.');
    }
  }

  // ---- Loops (server/sonar_connect/visuals.py) ----

  /// This account's loops; empty when the server has them off.
  Future<List<Loop>> loops() async {
    final (status, body) = await _discoverCall('GET', '/visuals', null);
    if (status == 503) return const [];
    if (status != 200) throw const ConnectUnavailable("The server couldn't list the loops.");
    final list = body['visuals'] is List ? body['visuals']! as List : const [];
    return [for (final j in list) ?Loop.fromJson(j)];
  }

  /// Uploads [file] (a video or GIF) as a loop for [kind] [target]. The
  /// server converts it before answering, which can take a minute.
  Future<Loop> addLoop(LoopKind kind, String target, File file) async {
    final session = _session;
    if (session == null) throw const ConnectUnavailable('Not connected to Sonar Connect.');
    final int status;
    final Map<String, Object?> body;
    try {
      final url = _url('/visuals/upload').replace(queryParameters: {'kind': kind.name, 'target': target});
      final request = await _http.postUrl(url).timeout(const Duration(seconds: 10));
      request.headers
        ..set(HttpHeaders.authorizationHeader, 'Bearer $session')
        ..contentType = ContentType.binary;
      // The relay reads Content-Length; a chunked body would arrive empty.
      request.contentLength = await file.length();
      await request.addStream(file.openRead());
      final response = await request.close().timeout(const Duration(minutes: 6));
      status = response.statusCode;
      final text = await response.transform(utf8.decoder).join().timeout(const Duration(seconds: 10));
      final json = text.isEmpty ? null : jsonDecode(text);
      body = json is Map<String, Object?> ? json : const {};
    } catch (_) {
      throw const ConnectUnavailable("Couldn't send the loop to Sonar Connect.");
    }
    final loop = status == 200 ? Loop.fromJson(body['visual']) : null;
    if (loop != null) return loop;
    throw ConnectUnavailable(switch (status) {
      413 => 'That file is too big (50 MB at most).',
      415 => "That isn't a video or GIF Sonar can read.",
      507 => 'No room left for loops on the server.',
      503 => "The server can't convert videos (no ffmpeg).",
      _ => "The server couldn't add that loop.",
    });
  }

  Future<void> removeLoop(String id) async {
    final (status, _) = await _discoverCall('POST', '/visuals/delete', {'id': id});
    if (status != 200 && status != 404) throw const ConnectUnavailable("The server couldn't remove that loop.");
  }

  /// Where a video player can fetch a loop ([still]: its still frame). The
  /// session goes in the address, as players can't send headers.
  Uri? loopUrl(String id, {bool still = false}) {
    final session = _session;
    if (session == null) return null;
    return _url('/visuals/$id.${still ? 'jpg' : 'mp4'}').replace(queryParameters: {'session': session});
  }

  /// Shows a change on another device straight away, ahead of it reporting
  /// back (a pause pressed here), so the controls feel immediate.
  void assume(String deviceId, Map<String, Object?> patch) {
    final known = devices.value[deviceId];
    if (known != null) devices.value = {...devices.value, deviceId: known.merge(patch, DateTime.now())};
  }

  Future<(int, Map<String, Object?>)> _post(String path, Map<String, Object?> body, {required String? session}) async {
    final request = await _http.postUrl(_url(path));
    request.headers.contentType = ContentType.json;
    if (session != null) request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $session');
    final bytes = utf8.encode(jsonEncode(body));
    // The relay reads Content-Length; a chunked body would arrive empty.
    request.contentLength = bytes.length;
    request.add(bytes);
    final response = await request.close().timeout(const Duration(seconds: 10));
    final text = await response.transform(utf8.decoder).join().timeout(const Duration(seconds: 10));
    Object? json;
    try {
      json = text.isEmpty ? null : jsonDecode(text);
    } catch (_) {}
    return (response.statusCode, json is Map<String, Object?> ? json : const <String, Object?>{});
  }
}

/// [DownloadServer] over the relay.
class _RelayDownloads implements DownloadServer {
  _RelayDownloads(this._client);
  final ConnectClient _client;

  @override
  ValueListenable<List<Map<String, Object?>>?> get jobs => _client._jobs;

  /// An ask carries the Soulbeet login, so never over plain HTTP, except to
  /// this same computer.
  @override
  bool get offered =>
      _client._session != null &&
      _client._jobs.value != null &&
      (_client.base.scheme == 'https' || SubsonicClient.isLoopback(_client.base.host));

  Future<(int, Map<String, Object?>)> _send(String what, Map<String, Object?> body) =>
      _client._discoverCall('POST', '/getmusic/$what', body);

  @override
  Future<Map<String, Object?>?> start(Map<String, Object?> ask) async {
    final (status, body) = await _send('start', ask);
    final job = body['job'];
    if (status == 200 && job is Map<String, Object?>) return job;
    if (status == 400) return null;
    throw const ConnectUnavailable("The server couldn't start that just now.");
  }

  @override
  Future<void> look(Map<String, Object?> ask) => _send('look', ask);

  @override
  Future<bool> importAgain(String id, Object choice, String token) async =>
      (await _send('import', {'id': id, 'choice': choice, 'token': token})).$1 == 200;

  @override
  Future<void> cancel(String id) => _send('cancel', {'id': id});

  @override
  Future<void> clear() => _send('clear', const {});
}
