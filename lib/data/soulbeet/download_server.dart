import 'package:flutter/foundation.dart';

/// Downloads run by the home server (Sonar Connect's
/// `server/sonar_connect/getmusic.py`), so the app can be closed meanwhile.
/// It finds the copy, asks the sharers, sees the import through and has
/// Navidrome scan; the app hands albums over and shows how they go.
abstract interface class DownloadServer {
  /// The account's downloads there, from any device, as the server describes
  /// them; null until a server that runs them has said so.
  ValueListenable<List<Map<String, Object?>>?> get jobs;

  /// Connected, over a safe connection, to a server that runs downloads.
  bool get offered;

  /// Hands an album over (`ask` carries the id to know it by) and returns
  /// the job; asking again with the same id starts nothing new. Null when
  /// the server won't have it.
  Future<Map<String, Object?>?> start(Map<String, Object?> ask);

  /// Has the server search for an album now, in case it's downloaded next.
  Future<void> look(Map<String, Object?> ask);

  /// Imports a skipped or failed one again; false if it can't.
  Future<bool> importAgain(String id, Object choice, String token);
  Future<void> cancel(String id);

  /// Forgets the finished ones.
  Future<void> clear();
}
