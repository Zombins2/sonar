import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'subsonic_client.dart';

/// A music server found on the home network.
class FoundServer {
  const FoundServer({required this.url, required this.kind, this.version});

  /// What to sign in to, e.g. `http://192.168.1.20:4533`.
  final String url;

  /// The server's own name for itself ("navidrome"), or "subsonic".
  final String kind;
  final String? version;

  String get label => version == null ? '$kind at $url' : '$kind $version at $url';

  @override
  bool operator ==(Object other) => other is FoundServer && other.url == url;

  @override
  int get hashCode => url.hashCode;
}

/// Asks one address whether a Subsonic server answers there; null if not.
typedef ServerProbe = Future<FoundServer?> Function(String host, int port);

/// Looks for Subsonic servers (Navidrome and the like) on the home network,
/// for the TV, where typing an address with a remote is slow.
///
/// Every address in this device's own home network (the /24 around each of
/// its private IPv4 addresses) is asked `rest/ping` on the usual ports. That
/// needs no login: a server answers with its name and an error asking for
/// one. Nothing is sent but the ping. Results are in address order.
class ServerFinder {
  ServerFinder({
    Future<List<String>> Function()? ownAddresses,
    ServerProbe? probe,
    this.ports = const [4533, 4040],
    this.concurrency = 48,
  }) : _ownAddresses = ownAddresses ?? _interfaceAddresses,
       _probe = probe ?? pingProbe;

  final Future<List<String>> Function() _ownAddresses;
  final ServerProbe _probe;
  final List<int> ports;
  final int concurrency;

  /// The addresses to ask: 1 to 254 in each home network this device is on.
  static List<String> neighbours(List<String> own) {
    final prefixes = <String>{
      for (final a in own)
        if (SubsonicClient.isHomeNetwork(a)) a.substring(0, a.lastIndexOf('.')),
    };
    return [
      for (final p in prefixes)
        for (var i = 1; i <= 254; i++) '$p.$i',
    ];
  }

  Future<List<FoundServer>> find() async {
    final hosts = neighbours(await _ownAddresses());
    final jobs = [
      for (final h in hosts)
        for (final port in ports) (h, port),
    ];
    final found = <int, FoundServer>{};
    var next = 0;
    Future<void> worker() async {
      while (next < jobs.length) {
        final i = next++;
        final (host, port) = jobs[i];
        try {
          final s = await _probe(host, port);
          if (s != null) found[i] = s;
        } catch (_) {
          // Nothing there, or something that isn't a music server.
        }
      }
    }

    await Future.wait([for (var w = 0; w < concurrency; w++) worker()]);
    return {for (final i in found.keys.toList()..sort()) found[i]!}.toList();
  }

  static Future<List<String>> _interfaceAddresses() async {
    final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
    return [
      for (final i in interfaces)
        for (final a in i.addresses) a.address,
    ];
  }

  /// Reads a `rest/ping` answer: a Subsonic server's, or null.
  static FoundServer? parsePing(String url, String body) {
    final Object? json;
    try {
      json = jsonDecode(body);
    } on FormatException {
      return null;
    }
    if (json is! Map || json['subsonic-response'] is! Map) return null;
    final r = json['subsonic-response'] as Map;
    final kind = r['type'] is String ? r['type'] as String : 'subsonic';
    final version = r['serverVersion'] is String ? (r['serverVersion'] as String).split(' ').first : null;
    return FoundServer(url: url, kind: kind, version: version);
  }

  /// The real probe: a short HTTP ping, no login.
  static Future<FoundServer?> pingProbe(String host, int port) async {
    final client = HttpClient()..connectionTimeout = const Duration(milliseconds: 600);
    try {
      final base = 'http://$host:$port';
      final rq = await client.getUrl(Uri.parse('$base/rest/ping?f=json&v=1.16.1&c=sonar'));
      final rs = await rq.close().timeout(const Duration(seconds: 2));
      final body = await rs.transform(utf8.decoder).take(64).join().timeout(const Duration(seconds: 2));
      return body.length > 8192 ? null : parsePing(base, body);
    } finally {
      client.close(force: true);
    }
  }
}
