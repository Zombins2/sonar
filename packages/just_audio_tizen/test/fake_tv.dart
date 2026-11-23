import 'dart:async';
import 'dart:typed_data';

import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';

/// Stands in for audioplayers_tizen's native player, as it behaves on the TV
/// (tizen/src/audio_player.cc): a source opens a moment after its URL is set;
/// a seek or play sent while it opens waits and runs once it's ready; with
/// ReleaseMode.release an ended item frees its source and then says
/// "complete"; trouble only ever arrives as a log line. Plays in real time.
class FakeTv extends AudioplayersPlatformInterface {
  FakeTv(this.lengthOf);

  /// Length of the item at a URL.
  final Duration Function(String url) lengthOf;

  /// How long an item takes to open.
  Duration openDelay = const Duration(milliseconds: 20);

  /// URLs that never open: the TV logs an error instead.
  final broken = <String>{};

  final players = <String, FakeTvPlayer>{};

  FakeTvPlayer operator [](String id) => players[id]!;

  @override
  Future<void> create(String playerId) async => players[playerId] = FakeTvPlayer(this);

  @override
  Stream<AudioEvent> getEventStream(String playerId) => this[playerId]._events.stream;

  @override
  Future<void> dispose(String playerId) async => this[playerId]._dispose();

  @override
  Future<void> setSourceUrl(String playerId, String url, {bool? isLocal, String? mimeType}) async =>
      this[playerId]._setUrl(url, isLocal ?? false);

  @override
  Future<void> resume(String playerId) async => this[playerId]._resume();

  @override
  Future<void> pause(String playerId) async => this[playerId]._pause();

  @override
  Future<void> stop(String playerId) async => this[playerId]._pause();

  @override
  Future<void> release(String playerId) async => this[playerId]._release();

  @override
  Future<void> seek(String playerId, Duration position) async => this[playerId]._seek(position);

  @override
  Future<void> setVolume(String playerId, double volume) async => this[playerId].log.add('volume $volume');

  @override
  Future<void> setPlaybackRate(String playerId, double playbackRate) async =>
      this[playerId]._setRate(playbackRate);

  @override
  Future<void> setReleaseMode(String playerId, ReleaseMode releaseMode) async =>
      this[playerId].releaseMode = releaseMode;

  @override
  Future<int?> getDuration(String playerId) async => this[playerId]._durationMs;

  @override
  Future<int?> getCurrentPosition(String playerId) async => this[playerId]._positionMs;

  @override
  Future<void> setBalance(String playerId, double balance) async {}

  @override
  Future<void> setSourceBytes(String playerId, Uint8List bytes, {String? mimeType}) =>
      throw UnimplementedError();

  @override
  Future<void> setAudioContext(String playerId, AudioContext audioContext) async {}

  @override
  Future<void> setPlayerMode(String playerId, PlayerMode playerMode) async {}

  @override
  Future<void> emitLog(String playerId, String message) async {}

  @override
  Future<void> emitError(String playerId, String code, String message) async {}
}

class FakeTvPlayer {
  FakeTvPlayer(this._tv);

  final FakeTv _tv;
  final _events = StreamController<AudioEvent>.broadcast();

  /// What it was asked to do, in order: `open URL`, `seek MS`, `play`,
  /// `pause`, `volume V`, `rate R`, `release`, `dispose`.
  final log = <String>[];

  ReleaseMode releaseMode = ReleaseMode.stop;
  String? url;
  bool isLocal = false;
  bool ready = false;
  bool playing = false;
  bool disposed = false;
  bool _wantsPlay = false;
  Duration? _wantsSeek;
  double _rate = 1;
  Duration _from = Duration.zero;
  DateTime _since = DateTime.now();
  Timer? _opening;
  Timer? _end;

  /// Added to the position the TV reports, to act like a stalled stream.
  Duration skew = Duration.zero;

  Duration get _length => _tv.lengthOf(url!);

  Duration get position {
    if (!playing) return _from;
    final p = _from + DateTime.now().difference(_since) * _rate;
    return p < _length ? p : _length;
  }

  int? get _durationMs => ready ? _length.inMilliseconds : null;
  int? get _positionMs => ready ? (position + skew).inMilliseconds : null;

  void _mark(Duration p) {
    _from = p;
    _since = DateTime.now();
  }

  void _stopClock() {
    _end?.cancel();
    _end = null;
  }

  void _runClock() {
    _stopClock();
    if (!playing) return;
    _end = Timer((_length - position) * (1 / _rate), _ended);
  }

  void _ended() {
    _mark(_length);
    playing = false;
    if (releaseMode == ReleaseMode.release) {
      url = null;
      ready = false;
    }
    _events.add(const AudioEvent(eventType: AudioEventType.complete));
  }

  void _reset() {
    _opening?.cancel();
    _stopClock();
    ready = false;
    playing = false;
    _wantsPlay = false;
    _wantsSeek = null;
    _mark(Duration.zero);
  }

  void _setUrl(String u, bool local) {
    log.add('open $u');
    _reset();
    url = u;
    isLocal = local;
    _opening = Timer(_tv.openDelay, () {
      if (_tv.broken.contains(u)) {
        _events.add(const AudioEvent(eventType: AudioEventType.log, logMessage: 'PLAYER_ERROR_CONNECTION_FAILED'));
        return;
      }
      ready = true;
      _events.add(AudioEvent(eventType: AudioEventType.duration, duration: _length));
      _events.add(const AudioEvent(eventType: AudioEventType.prepared, isPrepared: true));
      if (_wantsSeek case final p?) _mark(p);
      _wantsSeek = null;
      if (_wantsPlay) _start();
    });
  }

  void _start() {
    _wantsPlay = false;
    if (playing) return;
    _mark(position);
    playing = true;
    _runClock();
  }

  void _resume() {
    log.add('play');
    if (url == null) return;
    if (!ready) {
      _wantsPlay = true;
      return;
    }
    _start();
  }

  void _pause() {
    log.add('pause');
    _wantsPlay = false;
    if (!playing) return;
    _mark(position);
    playing = false;
    _stopClock();
  }

  void _seek(Duration p) {
    log.add('seek ${p.inMilliseconds}');
    if (!ready) {
      _wantsSeek = p;
      return;
    }
    _mark(p);
    _runClock();
  }

  void _setRate(double r) {
    log.add('rate $r');
    _mark(position);
    _rate = r;
    _runClock();
  }

  void _release() {
    log.add('release');
    _reset();
    url = null;
  }

  void _dispose() {
    log.add('dispose');
    _reset();
    disposed = true;
    _events.close();
  }

  /// Another app takes the audio: the TV pauses and says so in a log line.
  void interrupt() {
    _mark(position);
    playing = false;
    _stopClock();
    _events.add(const AudioEvent(eventType: AudioEventType.log, logMessage: 'Player interrupted.'));
  }
}
