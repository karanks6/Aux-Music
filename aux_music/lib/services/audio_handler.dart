import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/widgets.dart' show AppLifecycleListener, AppLifecycleState, debugPrint;
import 'playback_resume.dart';
import 'playback_interruptions.dart';
import '../core/providers/listening_providers.dart';
import 'auth_service.dart';
import 'listening_meter.dart';
import 'package:audio_service/audio_service.dart';
import 'package:just_audio/just_audio.dart';
import 'package:rxdart/rxdart.dart';
import '../../data/models/track.dart';
import '../../data/models/license_type.dart';
import '../../data/adapters/adapter_aggregator.dart';
import '../../data/repositories/library_repository.dart';
import '../core/proxy/local_audio_proxy.dart';
import '../core/proxy/lazy_audio_source.dart';
import 'dart:io';
import 'pass_the_aux_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The central AudioHandler — bridges just_audio with audio_service for
/// lock-screen controls, notification, and background playback.
///
/// Responsibilities:
/// - Manages a ConcatenatingAudioSource queue (gapless playback)
/// - Resolves stream URLs lazily just before playback
/// - Exposes playback state to the rest of the app via streams
/// - Implements the audio_service protocol (MediaItem, controls, seekbar)
class AuxAudioHandler extends BaseAudioHandler with QueueHandler, SeekHandler {
  late final AndroidEqualizer _equalizer;
  late final AudioPlayer _player;

  final ProviderContainer _ref;
  final MusicAdapterAggregator _aggregator;
  final LibraryRepository _library;

  AuxAudioHandler(this._ref, this._aggregator, this._library,
      {AudioPlayer? player, PlaybackResumeStore? resumeStore})
      : _resumeStore = resumeStore ?? PlaybackResumeStore() {
    _equalizer = AndroidEqualizer();
    _player = player ?? AudioPlayer(
      handleInterruptions: !Platform.isAndroid,
      audioLoadConfiguration: const AudioLoadConfiguration(
        androidLoadControl: AndroidLoadControl(
          minBufferDuration: Duration(seconds: 30),
          maxBufferDuration: Duration(seconds: 90),
          prioritizeTimeOverSizeThresholds: true,
        ),
      ),
      audioPipeline: AudioPipeline(androidAudioEffects: [_equalizer]),
      useProxyForRequestHeaders: false, // Bypass just_audio's buggy internal proxy
    );
    ready = _init(connectInterruptions: player == null && Platform.isAndroid);
  }
  late final Future<void> ready;
  final PlaybackResumeStore _resumeStore;
  late final _interruptions = PlaybackInterruptions(_player);
  String? _account;
  IndexedAudioSource? _startedSource;
  IndexedAudioSource? _continuation;
  late final AppLifecycleListener _lifecycle;
  late final Timer _checkpoint;
  int _session = 0;
  int _selection = 0;
  ConcatenatingAudioSource _playlist = ConcatenatingAudioSource(
    children: [],
    useLazyPreparation: true,
  );

  // ── Public streams ────────────────────────────────────────────────

  PositionData get _positionData {
    final duration = _player.duration ?? Duration.zero;
    return PositionData(
      position: _player.position,
      buffered: _player.bufferedPosition,
      duration: duration > Duration.zero
          ? duration
          : mediaItem.valueOrNull?.duration ?? Duration.zero,
    );
  }

  // A paused, unprepared source may not emit duration or buffering events.
  // Seed the UI immediately and update it on any subsequent player event.
  Stream<PositionData> get positionDataStream => Rx.merge<Object?>([
        _player.positionStream,
        _player.playbackEventStream,
        mediaItem,
      ]).map((_) => _positionData).startWith(_positionData);

  // ── Initialization ────────────────────────────────────────────────

  bool _isFetchingUpNext = false;
  late final _meter = ListeningMeter(_ref.read(listeningHistoryProvider));
  late final ProviderSubscription<MusicTaste> _radioTaste;
  void checkpointListening() => _meter.flush();

  Duration _episodePosition(MediaItem item) {
    final user = _account;
    if (user == null || _inAuxSession() || item.extras?['sourceId'] != 'podcast') {
      return Duration.zero;
    }
    return _resumeStore.episodePosition(user, item.toTrack());
  }

  // Save before replacing the queue or seeking to another index. Once the
  // player changes source, its position belongs to the incoming item.
  Future<void> _leaveEpisode() async {
    final item = _startedSource?.tag;
    if (item is MediaItem && item.extras?['sourceId'] == 'podcast') {
      await _savePlayback(allowIdle: true);
    }
  }

  Future<void> _savePlayback({bool allowIdle = false}) async {
    final user = _account;
    final index = _player.currentIndex;
    final items = queue.value;
    if (user == null || _inAuxSession() || index == null ||
        index >= items.length || _startedSource == null ||
        _startedSource != _player.sequenceState?.currentSource ||
        (!allowIdle && _player.processingState == ProcessingState.idle)) {
      return;
    }
    // Bound the snapshot even when infinite radio has built a very long queue.
    final first = math.max(0, index - 20);
    final last = math.min(items.length, index + 30);
    final tracks = items.sublist(first, last).map((m) => m.toTrack()).toList();
    final current = index - first;
    final duration = _player.duration?.inMilliseconds ?? 0;
    if (duration > 0) {
      tracks[current] = tracks[current].copyWith(durationMs: duration);
    }
    final position = _player.processingState == ProcessingState.completed
        ? Duration.zero : _player.position;
    await _resumeStore.save(user, PlaybackResume(tracks, current, position));
  }

  Future<void> _restoreAccount(String? user) async {
    _interruptions.cancelResume();
    final session = ++_session;
    _selection++;
    if (_account != null) unawaited(_savePlayback());
    _account = user;
    _startedSource = _continuation = null;
    _meter.update(null, null);
    if (queue.value.isNotEmpty) {
      queue.add([]);
      mediaItem.add(null);
      await _player.stop();
      if (session != _session) return;
      await _updateQueueWithIndex([], preload: false);
    }
    if (user == null) return;
    final saved = await _resumeStore.read(user);
    if (saved == null || session != _session || queue.value.isNotEmpty ||
        _inAuxSession()) {
      return;
    }
    try {
      // Keep the decoder and network idle until the user presses Play.
      await _updateQueueWithIndex(
        saved.tracks.map((t) => t.toMediaItem()).toList(),
        initialIndex: saved.index,
        initialPosition: saved.position,
        preload: false,
      );
      if (session != _session) return;
      _startedSource = _playlist.sequence[saved.index];
      if (saved.position > Duration.zero) _continuation = _startedSource;
    } catch (_) {
      if (session != _session) return;
      queue.add([]);
      mediaItem.add(null);
      debugPrint('Unable to restore saved playback');
    }
  }

  void _updateListening({bool replay = false}) {
    final source = _player.sequenceState?.currentSource;
    final item = source?.tag;
    final active = _player.playing && _player.processingState == ProcessingState.ready;
    final ended = _player.processingState == ProcessingState.completed ||
        _player.processingState == ProcessingState.idle;
    final continuing = active && source != null && source == _continuation;
    if (active) {
      _continuation = null;
      if (source != _startedSource || replay) {
        final previous = _startedSource;
        _startedSource = source;
        // Explicit selections reset _startedSource before loading. A change
        // within the same playlist while playing is a natural advance.
        final user = _account;
        if (user != null && previous != null && source != previous &&
            _playlist.sequence.contains(previous) && !_inAuxSession()) {
          final finished = previous.tag;
          if (finished is MediaItem && finished.extras?['sourceId'] == 'podcast') {
            unawaited(_resumeStore.saveEpisode(user, finished.toTrack(), Duration.zero));
          }
          if (item is MediaItem) {
            final resume = _episodePosition(item);
            if (resume > Duration.zero) unawaited(_player.seek(resume));
          }
        }
        unawaited(_savePlayback());
      }
    }
    _meter.update(_account, !ended && item is MediaItem ? item : null,
        source: source, active: active, replay: replay, continuing: continuing);
  }

  Future<void> _extendRadio(int? index) async {
    final items = queue.value;
    if (index == null || index >= items.length || index < items.length - 3 ||
        _isFetchingUpNext || _inAuxSession()) {
      return;
    }
    final current = items[index];
    final id = current.extras?['trackId'] as String?;
    if (id == null || id.startsWith('podcast:') ||
        current.extras?['sourceId'] == 'podcast') {
      return;
    }
    _isFetchingUpNext = true;
    try {
      final playlist = _playlist;
      final candidates = await _aggregator.relatedMusic(id, current.artist ?? '');
      if (playlist != _playlist || _inAuxSession()) return;
      final existing = queue.value.map((i) => i.extras?['trackId']).toSet();
      final additions = _radioTaste.read().rank(candidates)
          .where((t) => !existing.contains(t.id))
          .map((t) => t.toMediaItem()).toList();
      if (additions.isEmpty) return;
      queue.add([...queue.value, ...additions]);
      await playlist.addAll(additions.map(_createAudioSource).toList());
    } catch (error) {
      debugPrint('Unable to extend radio: $error');
    } finally {
      _isFetchingUpNext = false;
    }
  }

  Future<void> _init({required bool connectInterruptions}) async {
    if (connectInterruptions) await _interruptions.connect();
    // Start the local Dart audio proxy to bypass YouTube 403s safely
    await LocalAudioProxy().start();
    // Radio can extend the queue while Home is closed or playback is backgrounded.
    _radioTaste = _ref.listen(tasteProvider, (_, __) {});
    _player.playerStateStream.listen((state) {
      _updateListening();
      if (!state.playing || state.processingState == ProcessingState.completed) {
        unawaited(_savePlayback());
      }
    });
    _player.sequenceStateStream.listen((_) => _updateListening());
    _player.positionDiscontinuityStream.listen((event) {
      if (event.reason == PositionDiscontinuityReason.autoAdvance &&
          event.previousEvent.currentIndex == event.event.currentIndex &&
          _player.loopMode != LoopMode.off) {
        _updateListening(replay: true);
      }
    });

    // Forward player state → audio_service playbackState
    _player.playbackEventStream.map(_transformEvent).listen((state) {
      playbackState.add(state);
    });

    // Updating the paused mini-player must not start a network request.
    _player.currentIndexStream.listen((index) {
      if (index != null && index < queue.value.length && !_isLoadingStream) {
        mediaItem.add(queue.value[index]);
      }
    });
    Rx.combineLatest2<int?, ProcessingState, int?>(
      _player.currentIndexStream,
      _player.processingStateStream,
      (index, state) => state == ProcessingState.idle ? null : index,
    ).distinct().listen(_extendRadio);

    // just_audio can keep its play flag set after the last item ends. Pause
    // without releasing the decoder or disturbing normal queue advances.
    _player.processingStateStream.listen((state) {
      if (state == ProcessingState.completed &&
          _player.processingState == state && _player.playing) {
        unawaited(_player.pause());
      }
    });

    try {
      await _player.setAudioSource(_playlist, preload: false);
    } catch (_) {
      // Empty playlist on init — ok
    }

    // Sync state to PassTheAux whenever these change (immediate events)
    queue.listen((_) => _syncToPassTheAux());
    mediaItem.listen((_) => _syncToPassTheAux());
    _player.playingStream.listen((_) => _syncToPassTheAux());

    // Bug Fix #4: Periodic host sync every 5 seconds to correct guest position drift.
    // State-change listeners alone are not enough — guests need fresh position timestamps.
    _checkpoint = Timer.periodic(const Duration(seconds: 5), (_) {
      _syncToPassTheAux();
      if (_player.playing && _player.processingState == ProcessingState.ready) {
        unawaited(_savePlayback());
      }
    });
    _lifecycle = AppLifecycleListener(onStateChange: (state) {
      if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
        unawaited(_savePlayback());
      }
    });

    // Listen to PassTheAuxState to mirror Host playback if Sync Mode is on
    final passTheAuxNotifier = _ref.read(passTheAuxProvider.notifier);

    passTheAuxNotifier.onGuestAddedTrack.listen((track) async {
      if (_ref.read(passTheAuxProvider).isHost) {
        final wasEmpty = queue.value.isEmpty;
        await addToQueue(track);
        if (wasEmpty) {
          await skipToQueueItem(0);
        }
      }
    });

    _ref.listen<PassTheAuxState>(passTheAuxProvider, (previous, next) {
      // Clear the host's queue when they create a new room to ensure a fresh empty queue
      if (next.isHost && next.roomId != null && previous?.roomId == null) {
        pause();
        updateQueue([]);
      }

      if (!next.isHost && next.roomId != null && next.isSyncModeEnabled) {
        // 1. Sync Track Changes
        final currentTrackId = mediaItem.valueOrNull?.id;
        final nextTrackId = next.nowPlaying?.id;

        if (nextTrackId != null && currentTrackId != nextTrackId) {
          _guestForcePlay(next.nowPlaying!, next.isPlaying, next.position, next.timestamp);
        }

        // 2. Sync Play/Pause state (only when same track is already loaded)
        if (currentTrackId == nextTrackId) {
          if (next.isPlaying != _player.playing) {
            if (next.isPlaying) {
              play();
            } else {
              pause();
            }
          }

          // 3. Sync position if drift > 2 seconds
          if (next.position != null && next.timestamp != null) {
            final now = DateTime.now().millisecondsSinceEpoch;
            final elapsed = now - next.timestamp!;
            final expectedPositionMs = next.position! + elapsed;
            final localPositionMs = _player.position.inMilliseconds;
            final diff = (expectedPositionMs - localPositionMs).abs();

            if (diff > 2000) {
              _player.seek(Duration(milliseconds: expectedPositionMs));
            }
          }
        }
      }
    });
    _ref.listen(authStateProvider, (_, next) {
      next.whenData((user) {
        if (user?.uid != _account) unawaited(_restoreAccount(user?.uid));
      });
    });
    await _restoreAccount(_ref.read(authStateProvider).valueOrNull?.uid);
  }

  String? _currentlyForcingTrackId;

  /// Bug Fix #5: Secure guest force play against concurrent calls and race conditions
  Future<void> _guestForcePlay(
    Track track,
    bool shouldPlay,
    int? positionMs,
    int? timestamp,
  ) async {
    if (_currentlyForcingTrackId == track.id) return;
    _currentlyForcingTrackId = track.id;
    
    try {
      final item = track.toMediaItem();
      await updateQueue([item]);

      // Seek to 0 to trigger loading
      await _player.seek(Duration.zero, index: 0);

      // Now fetch the LATEST state to decide whether to play and where to seek
      final latestState = _ref.read(passTheAuxProvider);
      
      if (latestState.position != null && latestState.timestamp != null) {
        final now = DateTime.now().millisecondsSinceEpoch;
        final elapsed = now - latestState.timestamp!;
        final expectedPositionMs = latestState.position! + elapsed + 100;
        try {
          await _player.seek(Duration(milliseconds: expectedPositionMs));
        } catch (_) {}
      }

      if (latestState.isPlaying) {
        await play();
      } else {
        await pause();
      }
    } finally {
      if (_currentlyForcingTrackId == track.id) {
        _currentlyForcingTrackId = null;
      }
    }
  }

  void _syncToPassTheAux() {
    try {
      final auxState = _ref.read(passTheAuxProvider);
      if (auxState.isHost) {
        _ref.read(passTheAuxProvider.notifier).hostSyncState(
          nowPlaying: mediaItem.valueOrNull?.toTrack(),
          isPlaying: _player.playing,
          queue: queue.value.map((m) => m.toTrack()).toList(),
          position: _player.position.inMilliseconds,
          timestamp: DateTime.now().millisecondsSinceEpoch,
        );
      }
    } catch (_) {}
  }

  // ── Queue management ──────────────────────────────────────────────

  bool _inAuxSession() {
    try {
      final state = _ref.read(passTheAuxProvider);
      return state.roomId != null;
    } catch (_) {
      return false;
    }
  }

  bool _isGuest() {
    try {
      final state = _ref.read(passTheAuxProvider);
      return state.roomId != null && !state.isHost;
    } catch (_) {
      return false;
    }
  }

  void _guestAddTrack(Track track) {
    try {
      _ref.read(passTheAuxProvider.notifier).addTrack(track);
    } catch (_) {}
  }

  /// Play a single track immediately (replaces queue).
  Future<void> playTrack(Track track) async {
    try {
      final auxState = _ref.read(passTheAuxProvider);
      if (auxState.roomId != null) {
        if (auxState.isHost) {
          final q = queue.value;
          if (q.any((m) => m.id == track.id || m.extras?['trackId'] == track.id)) {
            _ref.read(passTheAuxProvider.notifier).notifyMessage('Track is already in the queue');
            return;
          }
          final wasEmpty = q.isEmpty;
          await addToQueue(track);
          if (wasEmpty) {
            await skipToQueueItem(0);
          }
          _ref.read(passTheAuxProvider.notifier).notifyMessage('Added "${track.title}" to the queue!');
        } else {
          if (auxState.sharedQueue.any((t) => t.id == track.id)) {
            _ref.read(passTheAuxProvider.notifier).notifyMessage('Track is already in the queue');
            return;
          }
          _ref.read(passTheAuxProvider.notifier).addTrack(track);
        }
        return;
      }
    } catch (_) {}

    await _playSelection([track.toMediaItem()], 0);
  }

  /// Play a list of tracks starting at [startIndex].
  Future<void> playTracks(List<Track> tracks, {int startIndex = 0}) async {
    try {
      final auxState = _ref.read(passTheAuxProvider);
      if (auxState.roomId != null) {
        final track = tracks[startIndex];
        if (auxState.isHost) {
          final q = queue.value;
          if (q.any((m) => m.id == track.id || m.extras?['trackId'] == track.id)) {
            _ref.read(passTheAuxProvider.notifier).notifyMessage('Track is already in the queue');
            return;
          }
          final wasEmpty = q.isEmpty;
          await addToQueue(track);
          if (wasEmpty) {
            await skipToQueueItem(0);
          }
          _ref.read(passTheAuxProvider.notifier).notifyMessage('Added "${track.title}" to the queue!');
        } else {
          if (auxState.sharedQueue.any((t) => t.id == track.id)) {
            _ref.read(passTheAuxProvider.notifier).notifyMessage('Track is already in the queue');
            return;
          }
          _ref.read(passTheAuxProvider.notifier).addTrack(track);
        }
        return;
      }
    } catch (_) {}

    await _playSelection(tracks.map((t) => t.toMediaItem()).toList(), startIndex);
  }

  Future<void> _playSelection(List<MediaItem> items, int index) async {
    if (index < 0 || index >= items.length) return;
    final selection = ++_selection;
    final target = items[index];
    // The notification can still describe the outgoing episode during a skip.
    final current = _player.sequenceState?.currentSource?.tag;
    if (target.extras?['sourceId'] == 'podcast' &&
        current is MediaItem &&
        current.id == target.id &&
        current.extras?['albumId'] == target.extras?['albumId'] &&
        _player.processingState != ProcessingState.completed) {
      await play();
      return;
    }
    await pause();
    if (selection != _selection) return;
    await _leaveEpisode();
    if (selection != _selection) return;
    _startedSource = _continuation = null;
    await _updateQueueWithIndex(items, initialIndex: index,
        initialPosition: _episodePosition(target));
    if (selection == _selection && !_interruptions.blocked) await _player.play();
  }

  /// Add a track to the end of the queue.
  Future<void> addToQueue(Track track) async {
    if (_isGuest()) {
      _guestAddTrack(track);
      return;
    }
    final item = track.toMediaItem();
    await addQueueItem(item);
  }

  /// Add a track immediately after the current track.
  Future<void> playNext(Track track) async {
    if (_isGuest()) {
      _guestAddTrack(track);
      return;
    }
    final currentIndex = _player.currentIndex ?? -1;
    final item = track.toMediaItem();
    await insertQueueItem(currentIndex + 1, item);
  }

  @override
  Future<void> play() async {
    _interruptions.allowManualPlay();
    if (_interruptions.blocked) return;
    if (_player.processingState == ProcessingState.completed) {
      final selection = _selection;
      await _player.seek(Duration.zero);
      if (selection != _selection) return;
    }
    if (!_interruptions.blocked) await _player.play();
  }

  @override
  Future<void> pause() {
    _interruptions.cancelResume();
    return _player.pause();
  }

  @override
  Future<void> stop() async {
    _interruptions.cancelResume();
    await _savePlayback();
    await _player.stop();
    await super.stop();
  }

  @override
  Future<void> seek(Duration position) async {
    await _player.seek(position);
    _syncToPassTheAux();
    await _savePlayback(allowIdle: true);
  }

  @override
  Future<void> onTaskRemoved() => _savePlayback();

  @override
  Future<void> skipToNext() async {
    final nextIndex = (_player.currentIndex ?? -1) + 1;
    await skipToQueueItem(nextIndex);
  }

  @override
  Future<void> skipToPrevious() async {
    // Returning to another episode must not rewind the current one.
    final previous = (_player.currentIndex ?? 1) - 1;
    final podcast = mediaItem.valueOrNull?.extras?['sourceId'] == 'podcast';
    if (_player.position.inSeconds > 3 && (!podcast || previous < 0)) {
      await seek(Duration.zero);
      _updateListening(replay: true);
    } else {
      await skipToQueueItem(previous);
    }
  }

  @override
  Future<void> skipToQueueItem(int index) async {
    final q = queue.value;
    if (index < 0 || index >= q.length) return;
    final selection = ++_selection;
    final target = q[index];
    final same = index == _player.currentIndex;
    if (same && _startedSource != null && target.extras?['sourceId'] == 'podcast' &&
        _player.processingState != ProcessingState.completed) {
      await play();
      return;
    }
    final restarting = same && _player.processingState == ProcessingState.ready;
    _interruptions.cancelResume();
    if (target.extras?['sourceId'] == 'podcast' ||
        mediaItem.valueOrNull?.extras?['sourceId'] == 'podcast') {
      await _player.pause();
      if (selection != _selection) return;
    }
    await _leaveEpisode();
    if (selection != _selection || index >= queue.value.length ||
        queue.value[index].id != target.id) {
      return;
    }
    _startedSource = _continuation = null;
    mediaItem.add(target);
    await _player.seek(_episodePosition(target), index: index);
    if (restarting) _updateListening(replay: true);
    if (selection == _selection && !_player.playing && !_interruptions.blocked) {
      await _player.play();
    }
  }
  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async {
    final enabled = shuffleMode != AudioServiceShuffleMode.none;
    await _player.setShuffleModeEnabled(enabled);
    await super.setShuffleMode(shuffleMode);
  }

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {
    await _player.setLoopMode(_toLoopMode(repeatMode));
    await super.setRepeatMode(repeatMode);
  }

  @override
  Future<void> setSpeed(double speed) async {
    await _player.setSpeed(speed);
    await super.setSpeed(speed);
  }

  Future<void> setVolume(double volume) async {
    await _player.setVolume(volume);
  }

  Future<void> setEqPreset(int presetIndex) async {
    try {
      final params = await _equalizer.parameters;
      final bands = params.bands;
      if (bands.isEmpty) return;

      // Ensure EQ is enabled
      if (!_equalizer.enabled) {
        await _equalizer.setEnabled(true);
      }

      final maxDecibels = params.maxDecibels;
      final minDecibels = params.minDecibels;
      
      // Default to Flat (all 0)
      List<double> gains = List.filled(bands.length, 0.0);
      
      // Equalizer presets scaled to device max/min decibels
      if (bands.length >= 5) {
        switch (presetIndex) {
          case 0: // flat
            gains = [0.0, 0.0, 0.0, 0.0, 0.0];
            break;
          case 1: // acoustic
            gains = [maxDecibels*0.6, maxDecibels*0.2, maxDecibels*0.3, maxDecibels*0.2, maxDecibels*0.4];
            break;
          case 2: // bassBoost
            gains = [maxDecibels, maxDecibels*0.7, 0.0, 0.0, 0.0];
            break;
          case 3: // classical
            gains = [maxDecibels*0.5, maxDecibels*0.4, minDecibels*0.2, maxDecibels*0.4, maxDecibels*0.5];
            break;
          case 4: // electronic
            gains = [maxDecibels*0.6, maxDecibels*0.4, minDecibels*0.1, maxDecibels*0.3, maxDecibels*0.6];
            break;
          case 5: // rock
            gains = [maxDecibels*0.7, maxDecibels*0.4, minDecibels*0.2, maxDecibels*0.4, maxDecibels*0.7];
            break;
          case 6: // vocal
            gains = [minDecibels*0.3, maxDecibels*0.2, maxDecibels*0.6, maxDecibels*0.4, minDecibels*0.2];
            break;
        }
      }

      for (int i = 0; i < bands.length; i++) {
        final gain = i < gains.length ? gains[i] : 0.0;
        await bands[i].setGain(gain);
      }
    } catch (e) {
      // ignore: avoid_print
      print('[AudioHandler] Failed to apply EQ preset: $e');
    }
  }

  @override
  Future<void> updateQueue(List<MediaItem> queue) async {
    await _updateQueueWithIndex(queue, initialIndex: 0);
  }

  Future<void> _updateQueueWithIndex(List<MediaItem> queueList, {
    int initialIndex = 0,
    Duration? initialPosition,
    bool preload = true,
  }) async {
    queue.add(queueList);
    if (initialIndex < queueList.length) {
      if (!_isLoadingStream) {
        mediaItem.add(queueList[initialIndex]);
      }
    }
    
    final audioSources = queueList.map((item) => _createAudioSource(item)).toList();
    
    _playlist = ConcatenatingAudioSource(
      children: audioSources,
      useLazyPreparation: true,
    );
    await _player.setAudioSource(_playlist, initialIndex: initialIndex,
        initialPosition: initialPosition, preload: preload);
  }

  @override
  Future<void> addQueueItem(MediaItem mediaItem) async {
    final q = List<MediaItem>.from(queue.value)..add(mediaItem);
    queue.add(q);
    await _playlist.add(_createAudioSource(mediaItem));
  }

  @override
  Future<void> insertQueueItem(int index, MediaItem mediaItem) async {
    final q = List<MediaItem>.from(queue.value)..insert(index, mediaItem);
    queue.add(q);
    await _playlist.insert(index, _createAudioSource(mediaItem));
  }

  @override
  Future<void> removeQueueItemAt(int index) async {
    if (index == _player.currentIndex) await _leaveEpisode();
    final q = List<MediaItem>.from(queue.value)..removeAt(index);
    queue.add(q);
    await _playlist.removeAt(index);
  }

  /// Custom method to reorder items in the queue
  Future<void> moveQueueItem(int currentIndex, int newIndex) async {
    final q = List<MediaItem>.from(queue.value);
    if (currentIndex < 0 || currentIndex >= q.length) return;
    if (newIndex < 0 || newIndex > q.length) return;
    
    // Adjust newIndex if we are moving downwards
    if (currentIndex < newIndex) {
      newIndex--;
    }
    
    final item = q.removeAt(currentIndex);
    q.insert(newIndex, item);
    queue.add(q);
    
    await _playlist.move(currentIndex, newIndex);
  }



  // ── Private helpers ───────────────────────────────────────────────

  final bool _isLoadingStream = false;

  AudioSource _createAudioSource(MediaItem item) {
    final streamUrl = item.extras?['streamUrl'] as String?;
    if (streamUrl != null && streamUrl.isNotEmpty && streamUrl != 'data:audio/wav;base64,UklGRiQAAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQAAAAA=') {
      if (streamUrl.startsWith('/')) {
        return AudioSource.file(streamUrl, tag: item);
      } else if (streamUrl.startsWith('file://')) {
        return AudioSource.file(streamUrl.replaceFirst('file://', ''), tag: item);
      }
      return AudioSource.uri(
        Uri.parse(streamUrl),
        headers: const {
          'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36',
        },
        tag: item,
      );
    }
    
    return LazyAudioSource(
      tag: item,
      headers: const {
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36',
      },
      resolveUrl: () async {
        final trackId = item.extras?['trackId'] as String? ?? item.id;
        final download = await _library.getDownload(trackId);
        if (download != null && File(download.localPath).existsSync()) {
          return 'file://${download.localPath}';
        }
        
        if (trackId.startsWith('podcast:')) {
          final url = item.extras?['streamUrl'] as String? ?? item.extras?['sourceUrl'] as String? ?? '';
          if (url.isEmpty) throw Exception('Podcast missing stream URL');
          return url;
        }
        
        final result = await _aggregator.resolveStreamUrl(
          trackId,
          title: item.title,
          artistName: item.artist,
        );
        
        if (result.fallbackTrack != null) {
          final fallback = result.fallbackTrack!;
          final q = List<MediaItem>.from(queue.value);
          final idx = q.indexWhere((i) => i.id == item.id || i.extras?['trackId'] == trackId);
          if (idx != -1) {
            final oldItem = q[idx];
            final newExtras = Map<String, dynamic>.from(oldItem.extras ?? {})
              ..['streamUrl'] = result.url
              ..['trackId'] = fallback.id
              ..['sourceId'] = fallback.sourceId;
            final newItem = oldItem.copyWith(
              id: fallback.id,
              title: fallback.title,
              artist: fallback.artistName,
              album: fallback.albumName,
              artUri: fallback.artworkUrl != null ? Uri.parse(fallback.artworkUrl!) : oldItem.artUri,
              extras: newExtras,
            );
            q[idx] = newItem;
            queue.add(q);
            
            // If this is the currently playing item, update mediaItem so UI updates
            if (_player.currentIndex == idx) {
              mediaItem.add(newItem);
            }
          }
        }
        return result.url;
      },
    );
  }

  PlaybackState _transformEvent(PlaybackEvent event) {
    // The completion event can arrive before pause() publishes its update.
    final playing = _player.playing &&
        _player.processingState != ProcessingState.completed;
    return PlaybackState(
      controls: [
        MediaControl.skipToPrevious,
        if (playing) MediaControl.pause else MediaControl.play,
        MediaControl.skipToNext,
      ],
      systemActions: const {
        MediaAction.seek,
        MediaAction.seekForward,
        MediaAction.seekBackward,
      },
      androidCompactActionIndices: const [0, 1, 2],
      processingState: _isLoadingStream
          ? AudioProcessingState.loading
          : {
              ProcessingState.idle: AudioProcessingState.idle,
              ProcessingState.loading: AudioProcessingState.loading,
              ProcessingState.buffering: AudioProcessingState.buffering,
              ProcessingState.ready: AudioProcessingState.ready,
              ProcessingState.completed: AudioProcessingState.completed,
            }[_player.processingState]!,
      playing: playing,
      updatePosition: _player.position,
      bufferedPosition: _player.bufferedPosition,
      speed: _player.speed,
      queueIndex: event.currentIndex,
    );
  }

  LoopMode _toLoopMode(AudioServiceRepeatMode mode) => switch (mode) {
        AudioServiceRepeatMode.none => LoopMode.off,
        AudioServiceRepeatMode.one => LoopMode.one,
        AudioServiceRepeatMode.all || AudioServiceRepeatMode.group => LoopMode.all,
      };

  Future<void> dispose() async {
    await _interruptions.dispose();
    _checkpoint.cancel();
    _lifecycle.dispose();
    await _savePlayback();
    _radioTaste.close();
    await _player.dispose();
    await _meter.close();
  }
}

/// Combined position / buffered / duration data for the seek bar.
class PositionData {
  const PositionData({
    required this.position,
    required this.buffered,
    required this.duration,
  });
  final Duration position;
  final Duration buffered;
  final Duration duration;
}

/// Extension to convert a Track to an audio_service MediaItem.
extension TrackToMediaItem on Track {
  MediaItem toMediaItem() => MediaItem(
        id: id,
        title: title,
        artist: artistName,
        album: albumName.isEmpty ? null : albumName,
        artUri: artworkUrl != null ? Uri.parse(artworkUrl!) : null,
        duration: durationMs > 0 ? Duration(milliseconds: durationMs) : null,
        extras: {
          'trackId': id,
          'sourceId': sourceId,
          'licenseType': licenseType.name,
          'attributionString': attributionString,
          'offlineAllowed': offlineAllowed,
          'streamUrl': streamUrl ?? '',
          'artistId': artistId,
          'albumId': albumId,
        },
      );
}

extension MediaItemToTrack on MediaItem {
  Track toTrack() {
    final licenseStr = extras?['licenseType'] as String? ?? 'unknown';
    return Track(
      id: extras?['trackId'] as String? ?? id,
      title: title,
      artistName: artist ?? 'Unknown Artist',
      albumName: album ?? '',
      artworkUrl: artUri?.toString(),
      durationMs: duration?.inMilliseconds ?? 0,
      sourceId: extras?['sourceId'] as String? ?? 'unknown',
      licenseType: LicenseType.values.firstWhere(
        (e) => e.name == licenseStr,
        orElse: () => LicenseType.unknown,
      ),
      attributionString: extras?['attributionString'] as String? ?? '',
      offlineAllowed: extras?['offlineAllowed'] as bool? ?? true,
      streamUrl: extras?['streamUrl'] as String?,
      artistId: extras?['artistId'] as String? ?? '',
      albumId: extras?['albumId'] as String? ?? '',
    );
  }
}
