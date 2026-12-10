import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'soulbeet_client.dart';
import 'soulbeet_models.dart';
import 'source_pick.dart';

/// Where an album download is up to, in the words the app shows.
enum AlbumPhase {
  /// Looking for copies on Soulseek.
  finding,

  /// Waiting for the sharer, or receiving files.
  downloading,

  /// beets is tagging and filing it.
  importing,

  /// In the library (Navidrome may still be scanning it in).
  imported,

  /// beets wasn't sure which release it is: the user picks.
  needsMatch,
  failed,
  cancelled,
}

/// One album on its way into the library.
class AlbumDownload {
  AlbumDownload._(
    this.key, {
    this.album,
    String? label,
    this.releaseId,
    this.songs = const [],
    this.forDiscover = false,
    DateTime? started,
  }) : _label = label,
       started = started ?? DateTime.now();

  /// An album in a given state, for screenshots and widget tests.
  @visibleForTesting
  AlbumDownload.debug(
    this.key, {
    this.album,
    String? label,
    this.releaseId,
    DateTime? started,
    this.songs = const [],
    this.forDiscover = false,
  }) : _label = label,
       started = started ?? DateTime.now();

  /// Downloaded into Discover, to try before keeping (docs/DISCOVER_PLAN.md).
  final bool forDiscover;

  /// The songs asked for, when only some of the album were.
  final List<SbTrack> songs;

  /// Soulbeet's batch id once known, else a local id.
  String key;
  final SbAlbum? album;
  final String? _label;

  /// The MusicBrainz release the user picked, used if beets can't decide.
  final String? releaseId;
  final DateTime started;

  AlbumPhase phase = AlbumPhase.finding;

  /// Who it comes from, and in what (`flac`, `m4a`...).
  String? source;
  String? quality;

  /// Why it failed, or what beets said when it skipped the import.
  String? error;

  /// The files, by id.
  final files = <String, SbProgress>{};

  /// Already retried the import with [releaseId].
  bool retriedWithRelease = false;

  /// beets matched what downloaded to other music, never to [releaseId]:
  /// likely someone else's song with the same name. Not filed as this.
  bool otherMusic = false;

  /// When an import retry was asked for and its first event hasn't come yet
  /// (until then the files still say "skipped").
  DateTime? retryAskedAt;

  /// Already retried an import whose lookup failed, by itself.
  bool retriedLookup = false;

  /// The album's id in Navidrome once it shows up there.
  String? libraryAlbumId;

  /// A file of an import that failed after every file arrived; Soulbeet kept
  /// them, so trying again needs only the import, not the download.
  SbProgress? get keptFile =>
      files.values.where((f) => f.state.kind == SbStateKind.failed && f.retryable && f.localPath != null).firstOrNull;

  bool get importFailed => phase == AlbumPhase.failed && keptFile != null;

  String get title => album?.title ?? _label ?? 'Album';

  /// "BULLY · 2 songs" for some of an album, else the album's title.
  String get label => songs.isEmpty ? title : '$title · ${songs.length == 1 ? '1 song' : '${songs.length} songs'}';
  String? get artist => album?.artist;

  int get totalBytes => files.values.fold(0, (s, f) => s + f.size);
  int get doneBytes => files.values.fold(0, (s, f) => s + min(f.transferred, f.size));

  /// 0..1 while files arrive; null before any size is known.
  double? get fraction => totalBytes == 0 ? null : doneBytes / totalBytes;

  /// Bytes per second, all files together.
  double get speed => files.values.fold(0.0, (s, f) => s + (f.state.kind == SbStateKind.inProgress ? f.speed : 0));

  int get filesDone =>
      files.values.where((f) => f.state.kind != SbStateKind.queued && f.state.kind != SbStateKind.inProgress).length;

  bool get active => phase == AlbumPhase.finding || phase == AlbumPhase.downloading || phase == AlbumPhase.importing;

  /// A file to address import retries and matches with (any of the album's).
  SbProgress? get anyFile => files.values.firstOrNull;
}

/// Everything downloading through Soulbeet: starting albums, following the
/// live feed, retrying an import with the release the user picked, and
/// telling Navidrome to scan when an album lands.
class SoulbeetDownloads extends ChangeNotifier {
  SoulbeetDownloads({
    required this.client,
    this.rescan,
    this.findInLibrary,
    this.pollEvery = const Duration(seconds: 2),
    this.searchFor = const Duration(seconds: 45),
    this.reconnectDelays = const [
      Duration(seconds: 1),
      Duration(seconds: 5),
      Duration(seconds: 15),
      Duration(seconds: 30),
    ],
    this.lingerAfterDone = const Duration(minutes: 2),
    this.retryPatience = const Duration(seconds: 30),
    this.lookupRetryAfter = const Duration(seconds: 30),
  });

  final SoulbeetClient client;

  /// Asks Navidrome to scan (through the Sonar Connect relay).
  final Future<bool> Function()? rescan;

  /// The album's id in Navidrome, if it's there yet.
  final Future<String?> Function(String title, String? artist)? findInLibrary;
  final Duration pollEvery;

  /// How long to wait for copies to turn up before deciding.
  final Duration searchFor;
  final List<Duration> reconnectDelays;

  /// Keep the live feed open this long after the last album finishes.
  final Duration lingerAfterDone;

  /// How long "skipped" still counts as the old state after a retry.
  final Duration retryPatience;

  /// How long to wait before importing again when beets couldn't reach
  /// MusicBrainz (it answers "busy" for a while when asked too fast).
  final Duration lookupRetryAfter;

  final _albums = <String, AlbumDownload>{};

  /// File id -> album key, for files queued before their batch id is seen.
  final _fileOwner = <String, String>{};
  StreamSubscription<SbEvent>? _feed;
  Timer? _reconnect;
  Timer? _linger;
  int _feedFailures = 0;
  bool _disposed = false;
  int _localIds = 0;
  SbFolder? _folder;
  SbFolder? _discoverFolder;

  /// Where Soulbeet sees the Discover folder (server/docker-compose.yml).
  static const discoverPath = '/music-discover';

  /// Shows [d] as if it had been started here (screenshots, widget tests).
  @visibleForTesting
  void debugAdd(AlbumDownload d) {
    _albums[d.key] = d;
    _changed();
  }

  /// Newest first.
  List<AlbumDownload> get albums => _albums.values.toList()..sort((a, b) => b.started.compareTo(a.started));

  int get activeCount => _albums.values.where((a) => a.active).length;

  /// The download Soulbeet calls [key] (its batch id), if it's known here.
  AlbumDownload? byKey(String key) => _albums[key];

  /// The download for an album the user picked in search, if any.
  AlbumDownload? forAlbum(String albumId) => _albums.values.where((a) => a.album?.id == albumId).lastOrNull;

  /// The download for [album] in any of its pressings (an artist's album is
  /// found without one, and downloaded as the one opened; one found on
  /// Deezer is downloaded as its MusicBrainz pressing), if any.
  AlbumDownload? forFound(SbAlbum album) => _albums.values
      .where(
        (a) =>
            a.album?.id == album.id ||
            (album.groupId != null && a.album?.groupId == album.groupId) ||
            (album.deezerId != null && a.album?.deezerId == album.deezerId),
      )
      .lastOrNull;

  @override
  void dispose() {
    _disposed = true;
    _reconnect?.cancel();
    _linger?.cancel();
    unawaited(_feed?.cancel());
    super.dispose();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  // ---- Starting ------------------------------------------------------------------

  /// Downloads [album]: the best lossless copy with every track if there is
  /// one ([pickSource]), else whatever Soulbeet picks. [chosen] skips the
  /// choosing (the user picked a copy themselves).
  ///
  /// With [songs], only those: Soulbeet finds each by name. beets won't file
  /// part of an album on its own (missing songs make any match unsure), so
  /// it's filed as [album] when it asks ([releaseId]).
  ///
  /// [forDiscover] files it in Discover's folder instead of the library, and
  /// takes [songs] only from someone's copy of [album] ([pickSongs]): any
  /// copy found by name may be from a compilation, which beets then files it
  /// as. Nobody sharing one fails it, so Discover tries another song.
  Future<AlbumDownload> download(
    SbAlbum album, {
    List<SbTrack>? tracks,
    SbSource? chosen,
    List<SbTrack> songs = const [],
    bool forDiscover = false,
  }) async {
    final existing = forAlbum(album.id);
    if (existing != null && existing.active && existing.forDiscover == forDiscover) return existing;
    final d = AlbumDownload._(
      'local-${_localIds++}',
      album: album,
      releaseId: album.mbid,
      songs: songs,
      forDiscover: forDiscover,
    );
    _albums[d.key] = d;
    _changed();
    unawaited(_listen());
    try {
      final folder = forDiscover ? await _discover() : await _library();
      var source = chosen;
      var asked = album;
      if (songs.isNotEmpty && forDiscover) {
        final pick = await _songsCopy(album, songs);
        if (d.phase == AlbumPhase.cancelled) return d;
        if (pick == null) {
          throw SoulbeetException(
            SoulbeetErrorKind.refused,
            'Nobody on Soulseek is sharing "${songs.first.title}" from ${album.title} right now.',
          );
        }
        d
          ..source = pick.source.user
          ..quality = pick.source.quality
          ..phase = AlbumPhase.downloading;
        for (final id in await client.queue(pick.files, folder)) {
          _adopt(d, id);
        }
        _changed();
        return d;
      }
      if (songs.isNotEmpty) {
        final batch = await client.autoDownload(album, folder, songs: songs);
        _rekey(d, batch);
        d.phase = AlbumPhase.downloading;
        _changed();
        return d;
      }
      if (source == null) {
        final best = await _bestSource(album, tracks ?? (await client.album(album.id)).tracks);
        if (best.nobody) {
          // Soulbeet's own pick would search the same way and find nothing too.
          throw const SoulbeetException(
            SoulbeetErrorKind.refused,
            'Nobody on Soulseek is sharing this album right now. Try again later.',
          );
        }
        source = best.pick;
        asked = best.asked;
      }
      if (d.phase == AlbumPhase.cancelled) return d;
      if (source != null) {
        d
          ..source = source.user
          ..quality = source.quality
          ..phase = AlbumPhase.downloading;
        for (final id in await client.queue(source.files, folder)) {
          _adopt(d, id);
        }
      } else {
        // No complete lossless copy: let Soulbeet choose.
        final batch = await client.autoDownload(asked, folder);
        _rekey(d, batch);
        d.phase = AlbumPhase.downloading;
      }
    } on SoulbeetException catch (e) {
      d
        ..phase = AlbumPhase.failed
        ..error = e.message;
    } on SoulbeetFormatException catch (e) {
      d
        ..phase = AlbumPhase.failed
        ..error = e.toString();
    }
    _changed();
    return d;
  }

  /// The copy of [album] to take [songs] from ([pickSongs]), searching under
  /// shorter artist names too; stops early at a free, lossless one.
  Future<({SbSource source, List<SbSourceFile> files})?> _songsCopy(SbAlbum album, List<SbTrack> songs) async {
    ({SbSource source, List<SbSourceFile> files})? best;
    try {
      await for (final r in _findSources(album, (_) {})) {
        final pick = pickSongs(r.sources, album: album.title, songs: [for (final s in songs) s.title]);
        if (pick == null) continue;
        best = pick;
        if (pick.source.lossless && pick.source.freeSlot && pick.source.queueLength == 0) break;
      }
    } on SoulbeetException {
      // What was found before the search failed still counts.
    }
    return best;
  }

  /// The library's folder in Soulbeet. A login's first download makes it:
  /// Soulbeet keeps folders per user, so this one needs its own.
  Future<SbFolder> _library() async => _folder ??=
      (await client.folders()).where((f) => f.path != discoverPath).firstOrNull ?? await client.createFolder();

  /// Discover's folder in Soulbeet, made the first time.
  Future<SbFolder> _discover() async => _discoverFolder ??=
      (await client.folders()).where((f) => f.path == discoverPath).firstOrNull ??
      await client.createFolder(name: 'Discover', path: discoverPath);

  /// Picks up a Discover download started before the app last closed
  /// (`batchId`, with the `items` its files had). Soulbeet's feed only sends
  /// changes, so: if it's still going, the feed shows it within [quietFor];
  /// if not, its import was skipped with nobody here to file it as
  /// [releaseId], so that's asked for now. Soulbeet keeps a skipped import
  /// until it restarts; after that this fails, and the download is lost.
  Future<AlbumDownload> resumeDiscover({
    required String batchId,
    required String releaseId,
    required List<String> items,
    required String label,
    required DateTime started,
    Duration quietFor = const Duration(seconds: 20),
  }) async {
    final known = _albums[batchId];
    if (known != null) return known;
    final d = AlbumDownload._(batchId, label: label, releaseId: releaseId, forDiscover: true, started: started)
      ..phase = AlbumPhase.importing;
    _albums[batchId] = d;
    _changed();
    await _listen();
    await Future<void>.delayed(quietFor);
    if (_disposed || d.files.isNotEmpty || d.phase != AlbumPhase.importing) return d;
    for (final item in items) {
      try {
        d
          ..retriedWithRelease = true
          ..retryAskedAt = DateTime.now();
        await client.retryImportOf(item, SbChooseRelease(releaseId));
        return d; // The feed follows it from here.
      } on SoulbeetException catch (e) {
        d.error = e.message;
      }
    }
    d
      ..retryAskedAt = null
      ..phase = AlbumPhase.failed
      ..error = d.error ?? 'Soulbeet no longer has this download.';
    _changed();
    return d;
  }

  /// Copies of [album] found within [searchFor] each, for "Choose source".
  /// A search nobody answers is tried again under a shorter artist name
  /// ([SbAlbum.searchArtists]).
  Stream<SbSourceSearch> findSources(SbAlbum album) => _findSources(album, (_) {});

  Stream<SbSourceSearch> _findSources(SbAlbum album, void Function(SbAlbum asked) asking) async* {
    final names = album.searchArtists;
    if (names.isEmpty) names.add(album.artist);
    for (var i = 0; i < names.length; i++) {
      final asked = album.searchedAs(names[i]);
      asking(asked);
      final id = await client.startSourceSearch(asked);
      final end = DateTime.now().add(searchFor);
      while (true) {
        final r = await client.pollSources(id);
        final over = r.done || DateTime.now().isAfter(end);
        final unanswered = over && r.sources.isEmpty && i < names.length - 1;
        if (!unanswered) yield r;
        if (over) {
          if (r.sources.isNotEmpty) return;
          break;
        }
        await Future<void>.delayed(pollEvery);
      }
    }
  }

  /// The copy to download, the album as last searched for, and whether every
  /// search came back with nobody sharing it.
  Future<({SbSource? pick, SbAlbum asked, bool nobody})> _bestSource(SbAlbum album, List<SbTrack> songs) async {
    SbSourceSearch? last;
    var asked = album;
    try {
      await for (final r in _findSources(album, (a) => asked = a)) {
        last = r;
        // A free, fast, complete lossless copy is good enough to stop early.
        final pick = pickSource(r.sources, tracks: songs.length, songs: songs);
        if (pick != null && pick.freeSlot && pick.queueLength == 0) return (pick: pick, asked: asked, nobody: false);
      }
    } on SoulbeetException {
      return (pick: null, asked: album, nobody: false); // Soulbeet's own pick can still try.
    }
    if (last == null) return (pick: null, asked: album, nobody: false);
    final nobody = last.sources.isEmpty && last.state == SbSearchState.completed;
    return (pick: pickSource(last.sources, tracks: songs.length, songs: songs), asked: asked, nobody: nobody);
  }

  /// [fileId] is [d]'s. If its first event beat the queue reply, it was
  /// shown as an album of its own; fold that one into [d].
  void _adopt(AlbumDownload d, String fileId) {
    final other = _albums[_fileOwner[fileId]];
    _fileOwner[fileId] = d.key;
    if (other == null || identical(other, d) || other.album != null) return;
    d.files.addAll(other.files);
    _albums.remove(other.key);
    _fileOwner.updateAll((_, v) => v == other.key ? d.key : v);
    final batch = other.files.values.map((f) => f.batchId).whereType<String>().firstOrNull;
    if (batch != null) _rekey(d, batch);
    _settle(d);
  }

  void _rekey(AlbumDownload d, String batchId) {
    if (d.key == batchId) return;
    _albums.remove(d.key);
    final old = d.key;
    d.key = batchId;
    _albums[batchId] = d;
    _fileOwner.updateAll((_, v) => v == old ? batchId : v);
  }

  // ---- Acting on one -----------------------------------------------------------------

  Future<void> cancel(AlbumDownload d) async {
    d.phase = AlbumPhase.cancelled;
    _changed();
    for (final f in d.files.values.where((f) => !f.state.finished && f.state.kind != SbStateKind.completed)) {
      try {
        await client.cancel(f);
      } on SoulbeetException {
        // Already gone.
      }
    }
  }

  Future<List<SbMatch>> matches(AlbumDownload d) async {
    final f = d.anyFile;
    return f == null ? const [] : client.importChoices(f);
  }

  /// Imports a skipped album again the way the user chose.
  Future<void> importWith(AlbumDownload d, SbImportChoice choice) async {
    final f = d.anyFile;
    if (f == null) return;
    await _reimport(d, f, choice, AlbumPhase.needsMatch);
  }

  /// "Try again" on a failed album: only the import when the files are
  /// already here, else the download again: the same songs, to the same
  /// place (a Discover song stays one song, filed in Discover).
  Future<void> tryAgain(AlbumDownload d) async {
    final kept = d.keptFile;
    if (d.phase != AlbumPhase.failed) return;
    if (kept != null) return _reimport(d, kept, const SbChooseAuto(), AlbumPhase.failed);
    if (d.album != null) await download(d.album!, songs: d.songs, forDiscover: d.forDiscover);
  }

  Future<void> _reimport(AlbumDownload d, SbProgress f, SbImportChoice choice, AlbumPhase ifRefused) async {
    d
      ..phase = AlbumPhase.importing
      ..error = null
      ..retryAskedAt = DateTime.now();
    _changed();
    unawaited(_listen());
    try {
      await client.retryImport(f, choice);
    } on SoulbeetException catch (e) {
      d
        ..retryAskedAt = null
        ..phase = ifRefused
        ..error = e.message;
      _changed();
    }
  }

  /// Forgets finished albums.
  void clearFinished() {
    _albums.removeWhere((_, a) => !a.active && a.phase != AlbumPhase.needsMatch);
    _changed();
  }

  // ---- The live feed -----------------------------------------------------------------

  /// Opens the feed if it isn't open. Opened when something starts, or when
  /// the downloads page is shown (albums started elsewhere show up too).
  Future<void> watch() => _listen();

  Future<void> _listen() async {
    _linger?.cancel();
    if (_feed != null || _disposed) return;
    _reconnect?.cancel();
    // Claimed before the await, so two callers open one connection.
    final placeholder = const Stream<SbEvent>.empty().listen(null);
    _feed = placeholder;
    try {
      final stream = await client.updates();
      if (_disposed || _feed != placeholder) return;
      _feedFailures = 0;
      _feed = stream.listen(_onEvent, onDone: _feedEnded, onError: (Object _) => _feedEnded());
    } on Object {
      if (_feed == placeholder) _feed = null;
      _feedEnded();
    }
  }

  void _feedEnded() {
    _feed = null;
    if (_disposed || activeCount == 0) return;
    final delay = reconnectDelays[min(_feedFailures++, reconnectDelays.length - 1)];
    _reconnect = Timer(delay, () => unawaited(_listen()));
  }

  void _lingerOrClose() {
    if (activeCount > 0) return;
    _linger?.cancel();
    _linger = Timer(lingerAfterDone, () {
      if (activeCount == 0) {
        unawaited(_feed?.cancel());
        _feed = null;
      }
    });
  }

  void _onEvent(SbEvent e) {
    switch (e) {
      case SbProgressEvent(:final files):
        for (final f in files) {
          _file(f);
        }
      case SbReplacedEvent(:final previousItem, :final entry):
        for (final a in _albums.values) {
          a.files.removeWhere((_, f) => f.item == previousItem);
        }
        _file(entry);
      case SbAutoDownloadEvent(:final event):
        _auto(event);
      case SbUnknownEvent():
        return;
    }
    for (final a in _albums.values.toList()) {
      _settle(a);
    }
    _changed();
    _lingerOrClose();
  }

  AlbumDownload _owner(SbProgress f) {
    final byFile = _fileOwner[f.id];
    final batch = f.batchId;
    if (byFile != null && _albums[byFile] != null) {
      final d = _albums[byFile]!;
      if (batch != null) _rekey(d, batch);
      return d;
    }
    if (batch != null && _albums[batch] != null) return _albums[batch]!;
    // Started somewhere else (Soulbeet's page, the other device).
    final d = AlbumDownload._(batch ?? 'file-${f.id}', label: f.batchLabel ?? f.fileName)
      ..phase = AlbumPhase.downloading;
    d.source = f.source;
    _albums[d.key] = d;
    return d;
  }

  void _file(SbProgress f) {
    final d = _owner(f);
    _fileOwner[f.id] = d.key;
    d.files[f.id] = f;
    d.source ??= f.source;
    d.quality ??= _qualityOf(f.fileName);
  }

  static String? _qualityOf(String name) {
    final dot = name.lastIndexOf('.');
    return dot < 0 ? null : name.substring(dot + 1).toLowerCase();
  }

  void _auto(SbAutoEvent e) {
    final d = _albums[e.batchId];
    if (d == null) return;
    switch (e.kind) {
      case SbAutoKind.pickedSource:
        d
          ..source = e.source
          ..quality = e.quality?.toLowerCase();
      case SbAutoKind.failed:
        d
          ..phase = AlbumPhase.failed
          ..error = e.error ?? 'Soulbeet couldn\'t download it.';
      case SbAutoKind.fallbackToManual:
        d
          ..phase = AlbumPhase.failed
          ..error = 'No copy matched well enough. Try Choose source.';
      default:
        break;
    }
  }

  /// What a download that beets matched to other music says.
  static const otherMusicNote =
      'This copy looks like other music with the same name, so it wasn\'t filed. Remove it, or pick a match.';

  /// Files [skipped] as [d]'s release, when beets couldn't decide between
  /// pressings ("No close match", the user having picked one already):
  /// only when the matches beets found for what downloaded include [d]'s
  /// album, in any pressing ([matchIsAlbum]; Legalize It's matches were
  /// eight other pressings of it). Else what downloaded is other music with
  /// the same name: Soulseek's "Out of My Mind" by John Mayer Trio, 7
  /// minutes, was once filed as Ye's 90-second single. It waits for the
  /// user then.
  Future<void> _fileAsRelease(AlbumDownload d, SbProgress skipped) async {
    try {
      final album = d.album;
      final matches = album == null ? null : await client.importChoices(skipped);
      if (album != null && !matches!.any((m) => m.id == d.releaseId || matchIsAlbum(m, album))) {
        d
          ..otherMusic = true
          ..retryAskedAt = null
          ..phase = AlbumPhase.needsMatch
          ..error = otherMusicNote;
        _changed();
        return;
      }
      await client.retryImport(skipped, SbChooseRelease(d.releaseId!));
    } on Object {
      d
        ..retryAskedAt = null
        ..phase = AlbumPhase.needsMatch
        ..error = skipped.error;
      _changed();
    }
  }

  /// Works out an album's phase from its files, and acts on what changed.
  void _settle(AlbumDownload d) {
    if (d.phase == AlbumPhase.cancelled || d.files.isEmpty) return;
    final kinds = d.files.values.map((f) => f.state.kind).toSet();
    final before = d.phase;
    final retrying = d.retryAskedAt != null && DateTime.now().difference(d.retryAskedAt!) < retryPatience;
    if (kinds.contains(SbStateKind.importing) ||
        kinds.contains(SbStateKind.importQueued) ||
        kinds.contains(SbStateKind.imported)) {
      d.retryAskedAt = null; // The retry has started (or finished).
    }
    if (kinds.contains(SbStateKind.imported)) {
      d.phase = AlbumPhase.imported;
    } else if (kinds.contains(SbStateKind.importSkipped)) {
      final skipped = d.files.values.firstWhere((f) => f.state.kind == SbStateKind.importSkipped);
      if (retrying) {
        d.phase = AlbumPhase.importing;
      } else if (!d.retriedWithRelease && d.releaseId != null) {
        d
          ..retriedWithRelease = true
          ..retryAskedAt = DateTime.now()
          ..phase = AlbumPhase.importing;
        unawaited(_fileAsRelease(d, skipped));
      } else {
        d
          ..phase = AlbumPhase.needsMatch
          ..error = d.otherMusic ? otherMusicNote : skipped.error;
      }
    } else if (kinds.contains(SbStateKind.importing) || kinds.contains(SbStateKind.importQueued)) {
      d.phase = AlbumPhase.importing;
    } else if (kinds.every((k) => k == SbStateKind.failed || k == SbStateKind.cancelled)) {
      final kept = d.keptFile;
      if (retrying && kept != null) {
        d.phase = AlbumPhase.importing; // The old rows until the retry's first event.
      } else if (kept != null && !d.retriedLookup && (kept.error ?? '').startsWith('Lookup failed')) {
        // beets couldn't reach MusicBrainz (it says "busy" when asked too
        // fast); the files are kept, so import again in a little while.
        d
          ..retriedLookup = true
          ..phase = AlbumPhase.importing
          ..error = null
          ..retryAskedAt = DateTime.now().add(lookupRetryAfter);
        Timer(lookupRetryAfter, () {
          if (!_disposed && d.phase == AlbumPhase.importing) {
            unawaited(_reimport(d, kept, const SbChooseAuto(), AlbumPhase.failed));
          }
        });
      } else {
        d.phase = kinds.contains(SbStateKind.failed) ? AlbumPhase.failed : AlbumPhase.cancelled;
        d.error ??= d.files.values.map((f) => f.error ?? f.state.detail).whereType<String>().firstOrNull;
      }
    } else if (kinds.every(
      (k) => k == SbStateKind.completed || k == SbStateKind.failed || k == SbStateKind.cancelled,
    )) {
      d.phase = AlbumPhase.importing; // All here; the import starts next.
    } else {
      d.phase = AlbumPhase.downloading;
    }
    if (d.phase == AlbumPhase.imported && before != AlbumPhase.imported) unawaited(_arrived(d));
  }

  /// Gets Navidrome to scan it in, then finds it there for "Open album".
  Future<void> _arrived(AlbumDownload d) async {
    await rescan?.call();
    final find = findInLibrary;
    if (find == null || d.forDiscover) return; // Discover songs aren't in the library.
    for (var i = 0; i < 20 && !_disposed; i++) {
      final id = await find(d.title, d.artist).catchError((Object _) => null);
      if (id != null) {
        d.libraryAlbumId = id;
        _changed();
        return;
      }
      await Future<void>.delayed(pollEvery * 2);
    }
  }
}
