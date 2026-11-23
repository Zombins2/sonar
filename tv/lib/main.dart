// Sonar on a Samsung TV: the whole app (package:sonar), plus the pieces a TV
// is missing. Build with flutter-tizen and --dart-define=SONAR_TV=true
// (docs/TV_PLAN.md).
import 'dart:ffi';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:just_audio_tizen/just_audio_tizen.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sonar/core/platform.dart';
import 'package:sonar/core/tv_keyboard.dart';
import 'package:sonar/data/db/database.dart';
import 'package:sonar/main.dart' as sonar;
import 'package:sqlite3/open.dart';
import 'package:sqlite3/sqlite3.dart';

Future<void> main() async {
  if (!isTv) {
    throw StateError('Build the TV app with --dart-define=SONAR_TV=true (fonts and layout depend on it).');
  }
  // Before anything below: TvKeyboard listens on a platform channel, which
  // throws if Flutter isn't started yet (and the app never shows).
  WidgetsFlutterBinding.ensureInitialized();
  JustAudioTizen.register();
  AppDatabase.openExecutor = openTvDatabase;
  // Typing goes through Sonar's keyboard connection (packages/tv_keyboard_tizen).
  TvKeyboard.instance = TvKeyboard();
  await sonar.main();
}

/// The TV has sqlite3 built in, as libsqlite3.so.0; the sqlite3 package
/// looks for a copy the app would bundle. Runs on every isolate that opens
/// the database.
void useTvSqlite() {
  open.overrideFor(OperatingSystem.linux, () {
    for (final name in const ['libsqlite3.so.0', 'libsqlite3.so']) {
      try {
        return DynamicLibrary.open(name);
      } on ArgumentError {
        continue;
      }
    }
    throw StateError('No sqlite3 library on this TV');
  });
}

/// The same file drift_flutter would use (sonar.sqlite in the documents
/// folder), opened on a background isolate with the TV's sqlite3.
QueryExecutor openTvDatabase() {
  useTvSqlite();
  return DatabaseConnection.delayed(
    Future(() async {
      final dir = await getApplicationDocumentsDirectory();
      final temp = (await getTemporaryDirectory()).path;
      return NativeDatabase.createBackgroundConnection(
        File(p.join(dir.path, 'sonar.sqlite')),
        isolateSetup: () {
          useTvSqlite();
          // The system's /tmp may be off limits to apps, as on Android.
          sqlite3.tempDirectory = temp;
        },
      );
    }),
  );
}
