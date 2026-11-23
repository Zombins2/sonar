/// just_audio on Samsung TVs.
///
/// Samsung's audioplayers_tizen plays one source at a time through the TV's
/// own media player. This keeps just_audio's playlist on the Dart side: it
/// opens the current item in that player, moves to the next one when an item
/// ends, and reports position, state and index the way just_audio expects.
///
/// There's no gapless playback: opening the next item takes a moment.
library;

import 'dart:async';

import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

class JustAudioTizen extends JustAudioPlatform {
  /// [backend] is the TV's player; tests pass a stand-in.
  JustAudioTizen({AudioplayersPlatformInterface? backend}) : _backend = backend;

  final AudioplayersPlatformInterface? _backend;
  final _players = <String, TizenAudioPlayer>{};

  AudioplayersPlatformInterface get _tv => _backend ?? AudioplayersPlatformInterface.instance;

  /// Makes just_audio use the TV's player. Call before the first AudioPlayer.
  static void register() => JustAudioPlatform.instance = JustAudioTizen();

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    final player = TizenAudioPlayer(request.id, _tv);
    await player._start();
    _players[request.id] = player;
    return player;
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(DisposePlayerRequest request) async {
    await _players.remove(request.id)?.dispose(DisposeRequest());
    return DisposePlayerResponse();
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(DisposeAllPlayersRequest request) async {
    final all = _players.values.toList();
    _players.clear();
    for (final p in all) {
      await p.dispose(DisposeRequest());
    }
    return DisposeAllPlayersResponse();
  }
}

class _Item {
  const _Item(this.url, this.isLocal);
  final String url;
  final bool isLocal;
}

class TizenAudioPlayer extends AudioPlayerPlatform {
  TizenAudioPlayer(super.id, this._tv);

  final AudioplayersPlatformInterface _tv;

  /// How long an item may take to open before it counts as failed.
  static Duration openTimeout = const Duration(seconds: 30);

  /// How often the TV's own position is read while playing, to correct
  /// just_audio's estimate (stalls, rate rounding).
  static Duration positionCheck = const Duration(seconds: 1);

  final _events = StreamController<PlaybackEventMessage>.broadcast();
  final _data = StreamController<PlayerDataMessage>.broadcast();
  StreamSubscription<AudioEvent>? _sub;
  Timer? _poll;

  List<_Item> _items = [];
  int _index = 0;
  var _state = ProcessingStateMessage.idle;
  bool _playing = false;
  double _speed = 1;
  var _loop = LoopModeMessage.off;
  Duration? _duration;
  Duration _from = Duration.zero;
  DateTime _since = DateTime.now();
  Completer<void>? _played;
  bool _disposed = false;

  /// Bumped on every open; an open that's been overtaken by a newer one stops.
  int _generation = 0;
  Completer<void>? _opening;

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;

  @override
  Stream<PlayerDataMessage> get playerDataMessageStream => _data.stream;

  Duration get _position {
    if (!_playing || _state != ProcessingStateMessage.ready) return _from;
    final p = _from + DateTime.now().difference(_since) * _speed;
    final d = _duration;
    return d != null && p > d ? d : p;
  }

  void _mark(Duration p) {
    _from = p;
    _since = DateTime.now();
  }

  void _emit() {
    if (_events.isClosed) return;
    _events.add(
      PlaybackEventMessage(
        processingState: _state,
        updateTime: _since,
        updatePosition: _from,
        bufferedPosition: _duration ?? Duration.zero,
        duration: _duration,
        icyMetadata: null,
        currentIndex: _items.isEmpty ? null : _index,
        androidAudioSessionId: null,
      ),
    );
  }

  /// Error codes this player reports (just_audio passes them on as
  /// PlayerException.code).
  static const errorOpen = 1;

  /// just_audio reads errors from a playback event's error fields, not from
  /// stream errors.
  void _fail(Object error) {
    if (_events.isClosed) return;
    _events.add(
      PlaybackEventMessage(
        processingState: _state,
        updateTime: _since,
        updatePosition: _from,
        bufferedPosition: Duration.zero,
        duration: _duration,
        icyMetadata: null,
        currentIndex: _items.isEmpty ? null : _index,
        androidAudioSessionId: null,
        errorCode: errorOpen,
        errorMessage: error is PlatformException ? error.message : '$error',
      ),
    );
  }

  /// Lets the events just sent reach just_audio before a call returns, as a
  /// native player's would.
  static Future<void> _settle() => Future<void>.delayed(Duration.zero);

  Future<void> _start() async {
    await _tv.create(id);
    _sub = _tv.getEventStream(id).listen(_onEvent, onError: _onError);
    // Free the source when an item ends, so the next one opens fresh.
    await _tv.setReleaseMode(id, ReleaseMode.release);
  }

  void _onEvent(AudioEvent e) {
    switch (e.eventType) {
      case AudioEventType.prepared:
        if (e.isPrepared == true && !(_opening?.isCompleted ?? true)) _opening!.complete();
      case AudioEventType.complete:
        unawaited(_onItemEnd());
      case AudioEventType.log:
        _onLog(e.logMessage ?? '');
      case AudioEventType.duration:
      case AudioEventType.seekComplete:
        break;
    }
  }

  void _onError(Object error) {
    final opening = _opening;
    if (opening != null && !opening.isCompleted) {
      opening.completeError(error);
    } else {
      _fail(error);
    }
  }

  void _onLog(String message) {
    final opening = _opening;
    if (opening != null && !opening.isCompleted) {
      // The TV's player only reports trouble as log lines; while an item is
      // opening, any of them means it won't open.
      opening.completeError(PlatformException(code: 'tizen', message: message));
      return;
    }
    if (message.startsWith('Player interrupted')) {
      // Another app took the audio: the TV paused this one.
      _pausedHere();
      if (!_data.isClosed) _data.add(PlayerDataMessage(playing: false));
    }
  }

  /// Opens item [index] at [position], playing if the player is playing.
  /// Returns false if a newer open overtook it.
  ///
  /// Only a fresh [load] reports "loading": just_audio ignores seeks while
  /// loading, and moving between items must stay seekable (a quick second
  /// skip), so that reports "buffering", as other platforms do.
  Future<bool> _open(int index, Duration position, {bool fresh = false}) async {
    final generation = ++_generation;
    _dropOpening();
    _stopPoll();
    _index = index;
    _duration = null;
    _state = fresh ? ProcessingStateMessage.loading : ProcessingStateMessage.buffering;
    _mark(position);
    _emit();
    final opening = _opening = Completer<void>();
    final item = _items[index];
    try {
      await _tv.setSourceUrl(id, item.url, isLocal: item.isLocal);
      if (generation != _generation) return false;
      // Both wait inside the TV's player until the item is ready.
      if (position > Duration.zero) await _tv.seek(id, position);
      if (_playing) await _tv.resume(id);
      await opening.future.timeout(
        openTimeout,
        onTimeout: () => throw PlatformException(code: 'tizen', message: 'Timed out opening the stream'),
      );
    } catch (_) {
      if (generation != _generation) return false;
      // The caller reports it: just_audio drops an event equal to the last
      // one, errors aside, so the error has to come with the state change.
      _opening = null;
      _state = ProcessingStateMessage.idle;
      rethrow;
    }
    if (generation != _generation) return false;
    _opening = null;
    final ms = await _tv.getDuration(id);
    if (generation != _generation) return false;
    _duration = ms == null ? null : Duration(milliseconds: ms);
    _state = ProcessingStateMessage.ready;
    _mark(position);
    _emit();
    // play() may have come while it was opening; starting again is harmless.
    if (_playing) await _tv.resume(id);
    _startPoll();
    return true;
  }

  /// Lets an overtaken open stop waiting now (it sees the newer generation
  /// and returns), instead of at the timeout.
  void _dropOpening() {
    final old = _opening;
    _opening = null;
    if (old != null && !old.isCompleted) old.complete();
  }

  /// Stops whatever is open or opening, with nothing left to play.
  Future<void> _clear() async {
    ++_generation;
    _dropOpening();
    _stopPoll();
    _index = 0;
    _duration = null;
    _state = ProcessingStateMessage.idle;
    await _tv.release(id);
    _emit();
  }

  /// [_open] from the player's own doing (an item ended): errors go to the
  /// event stream, as just_audio expects.
  Future<void> _openQuietly(int index, Duration position) async {
    try {
      await _open(index, position);
    } catch (e) {
      _fail(e);
    }
  }

  Future<void> _onItemEnd() async {
    if (_disposed || _items.isEmpty) return;
    if (_loop == LoopModeMessage.one) {
      await _openQuietly(_index, Duration.zero);
    } else if (_index + 1 < _items.length) {
      await _openQuietly(_index + 1, Duration.zero);
    } else if (_loop == LoopModeMessage.all) {
      await _openQuietly(0, Duration.zero);
    } else {
      _stopPoll();
      _state = ProcessingStateMessage.completed;
      _mark(_duration ?? _position);
      _emit();
      _finishPlay();
    }
  }

  void _finishPlay() {
    final played = _played;
    if (played != null && !played.isCompleted) played.complete();
  }

  void _pausedHere() {
    _mark(_position);
    _playing = false;
    _stopPoll();
    _emit();
    _finishPlay();
  }

  void _startPoll() {
    _stopPoll();
    if (!_playing || _state != ProcessingStateMessage.ready) return;
    _poll = Timer.periodic(positionCheck, (_) => _checkPosition());
  }

  void _stopPoll() {
    _poll?.cancel();
    _poll = null;
  }

  Future<void> _checkPosition() async {
    final generation = _generation;
    final ms = await _tv.getCurrentPosition(id);
    if (ms == null || generation != _generation || !_playing || _state != ProcessingStateMessage.ready) return;
    final actual = Duration(milliseconds: ms);
    if ((actual - _position).abs() > const Duration(milliseconds: 300)) {
      _mark(actual);
      _emit();
    }
  }

  static List<_Item> _itemsOf(List<AudioSourceMessage> sources) => [
    for (final source in sources)
      if (source is ConcatenatingAudioSourceMessage)
        ..._itemsOf(source.children)
      else if (source is UriAudioSourceMessage)
        if (Uri.parse(source.uri) case final u)
          _Item(u.isScheme('file') ? u.toFilePath() : source.uri, u.isScheme('file')),
  ];

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    _items = _itemsOf([request.audioSourceMessage]);
    if (_items.isEmpty) {
      await _clear();
      return LoadResponse(duration: null);
    }
    final index = (request.initialIndex ?? 0).clamp(0, _items.length - 1);
    try {
      await _open(index, request.initialPosition ?? Duration.zero, fresh: true);
    } catch (_) {
      _emit(); // just_audio turns the thrown error into its own
      rethrow;
    }
    await _settle();
    return LoadResponse(duration: _duration);
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    if (_playing) return PlayResponse();
    _mark(_position);
    _playing = true;
    final played = _played = Completer<void>();
    _emit();
    if (_state == ProcessingStateMessage.ready) {
      await _tv.resume(id);
      _startPoll();
    }
    await played.future;
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async {
    if (!_playing) return PauseResponse();
    _pausedHere();
    await _tv.pause(id);
    return PauseResponse();
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    final position = request.position ?? Duration.zero;
    final index = request.index ?? _index;
    if (_items.isEmpty) return SeekResponse();
    final reopen = index != _index ||
        _state == ProcessingStateMessage.completed ||
        _state == ProcessingStateMessage.idle;
    if (reopen) {
      await _openQuietly(index.clamp(0, _items.length - 1), position);
    } else {
      await _tv.seek(id, position);
      _mark(position);
      _emit();
    }
    await _settle();
    return SeekResponse();
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async {
    await _tv.setVolume(id, request.volume);
    return SetVolumeResponse();
  }

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async {
    _mark(_position);
    _speed = request.speed;
    await _tv.setPlaybackRate(id, request.speed);
    _emit();
    return SetSpeedResponse();
  }

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async {
    _loop = request.loopMode;
    return SetLoopModeResponse();
  }

  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(ConcatenatingInsertAllRequest request) async {
    final added = _itemsOf(request.children);
    final wasEmpty = _items.isEmpty;
    _items.insertAll(request.index, added);
    if (!wasEmpty && request.index <= _index) _index += added.length;
    _emit();
    return ConcatenatingInsertAllResponse();
  }

  @override
  Future<ConcatenatingRemoveRangeResponse> concatenatingRemoveRange(ConcatenatingRemoveRangeRequest request) async {
    final start = request.startIndex, end = request.endIndex;
    final hadCurrent = _items.isNotEmpty && _index >= start && _index < end;
    _items.removeRange(start, end);
    if (_index >= end) {
      _index -= end - start;
      _emit();
    } else if (hadCurrent) {
      if (_items.isEmpty) {
        await _clear();
        _finishPlay();
      } else {
        // The item now in its place (or the new last one) takes over.
        await _openQuietly(start.clamp(0, _items.length - 1), Duration.zero);
      }
    }
    return ConcatenatingRemoveRangeResponse();
  }

  @override
  Future<ConcatenatingMoveResponse> concatenatingMove(ConcatenatingMoveRequest request) async {
    final from = request.currentIndex, to = request.newIndex;
    _items.insert(to, _items.removeAt(from));
    if (_index == from) {
      _index = to;
    } else if (from < _index && _index <= to) {
      _index--;
    } else if (to <= _index && _index < from) {
      _index++;
    }
    _emit();
    return ConcatenatingMoveResponse();
  }

  @override
  Future<DisposeResponse> dispose(DisposeRequest request) async {
    if (_disposed) return DisposeResponse();
    _disposed = true;
    ++_generation;
    _dropOpening();
    _stopPoll();
    _finishPlay();
    await _sub?.cancel();
    await _tv.dispose(id);
    _state = ProcessingStateMessage.idle;
    _emit();
    await _events.close();
    await _data.close();
    return DisposeResponse();
  }

  // Settings the TV's player has no use for.

  @override
  Future<SetShuffleModeResponse> setShuffleMode(SetShuffleModeRequest request) async => SetShuffleModeResponse();

  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(SetShuffleOrderRequest request) async => SetShuffleOrderResponse();

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async => SetPitchResponse();

  @override
  Future<SetSkipSilenceResponse> setSkipSilence(SetSkipSilenceRequest request) async => SetSkipSilenceResponse();

  @override
  Future<SetAndroidAudioAttributesResponse> setAndroidAudioAttributes(SetAndroidAudioAttributesRequest request) async =>
      SetAndroidAudioAttributesResponse();

  @override
  Future<SetAutomaticallyWaitsToMinimizeStallingResponse> setAutomaticallyWaitsToMinimizeStalling(
    SetAutomaticallyWaitsToMinimizeStallingRequest request,
  ) async => SetAutomaticallyWaitsToMinimizeStallingResponse();

  @override
  Future<SetCanUseNetworkResourcesForLiveStreamingWhilePausedResponse>
  setCanUseNetworkResourcesForLiveStreamingWhilePaused(
    SetCanUseNetworkResourcesForLiveStreamingWhilePausedRequest request,
  ) async => SetCanUseNetworkResourcesForLiveStreamingWhilePausedResponse();

  @override
  Future<SetPreferredPeakBitRateResponse> setPreferredPeakBitRate(SetPreferredPeakBitRateRequest request) async =>
      SetPreferredPeakBitRateResponse();

  @override
  Future<SetAllowsExternalPlaybackResponse> setAllowsExternalPlayback(SetAllowsExternalPlaybackRequest request) async =>
      SetAllowsExternalPlaybackResponse();

  @override
  Future<AudioEffectSetEnabledResponse> audioEffectSetEnabled(AudioEffectSetEnabledRequest request) async =>
      AudioEffectSetEnabledResponse();
}
