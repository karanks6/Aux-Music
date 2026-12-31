import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:aux_music/core/providers/listening_providers.dart';
import 'package:aux_music/core/providers/podcast_providers.dart';
import 'package:aux_music/data/adapters/adapter_aggregator.dart';
import 'package:aux_music/data/models/track.dart';
import 'package:aux_music/data/repositories/library_repository.dart';
import 'package:aux_music/data/repositories/listening_history.dart';
import 'package:aux_music/services/audio_handler.dart';
import 'package:aux_music/services/auth_service.dart';
import 'package:aux_music/services/playback_resume.dart';
import 'package:aux_music/services/playback_interruptions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';

class _User extends Fake implements User {
  @override
  String get uid => 'listener';
}

class _Catalog extends Fake implements MusicAdapterAggregator {}

class _Library extends Fake implements LibraryRepository {}

class _History extends Fake implements ListeningHistory {
  @override
  Future<void> record(String user, String track, String title, String artist,
      String? art, DateTime start, Duration elapsed,
      {bool startedPlay = false}) async {}
}

// Real handler, queue and disk storage, with a controllable playback clock.
class _Player extends Fake implements AudioPlayer {
  final _states = StreamController<PlayerState>.broadcast(sync: true);
  final _sources = StreamController<SequenceState>.broadcast(sync: true);
  final _events = StreamController<PlaybackEvent>.broadcast(sync: true);
  final _processing = StreamController<ProcessingState>.broadcast();
  @override
  Stream<PlayerState> get playerStateStream => _states.stream;
  @override
  Stream<SequenceState> get sequenceStateStream => _sources.stream;
  @override
  Stream<PositionDiscontinuity> get positionDiscontinuityStream =>
      const Stream.empty();
  @override
  Stream<PlaybackEvent> get playbackEventStream => _events.stream;
  @override
  Stream<int?> get currentIndexStream => const Stream.empty();
  @override
  Stream<bool> get playingStream => const Stream.empty();
  @override
  Stream<ProcessingState> get processingStateStream =>
      _processing.stream.distinct();
  @override
  Duration get bufferedPosition => position;
  @override
  double get speed => 1;
  @override
  Duration get duration => const Duration(hours: 1);
  @override
  Duration position = Duration.zero;
  @override
  bool playing = false;
  @override
  ProcessingState processingState = ProcessingState.idle;
  @override
  int currentIndex = 0;
  List<IndexedAudioSource> _queue = [];
  @override
  SequenceState get sequenceState =>
      SequenceState(_queue, currentIndex, [], false, LoopMode.off);

  @override
  Future<Duration?> setAudioSource(AudioSource source,
      {bool preload = true,
      int? initialIndex,
      Duration? initialPosition}) async {
    _queue = source.sequence;
    currentIndex = initialIndex ?? 0;
    position = initialPosition ?? Duration.zero;
    processingState = preload ? ProcessingState.ready : ProcessingState.idle;
    _sources.add(sequenceState);
    return duration;
  }

  @override
  Future<void> play() async {
    playing = true;
    processingState = ProcessingState.ready;
    _emit();
  }

  @override
  Future<void> pause() async {
    playing = false;
    _emit();
  }

  void _emit() {
    _states.add(PlayerState(playing, processingState));
    _events.add(PlaybackEvent(
        processingState: processingState, currentIndex: currentIndex));
    _processing.add(processingState);
  }

  void finish() {
    // At end-of-queue just_audio reports completed while playing stays true.
    position = duration;
    processingState = ProcessingState.completed;
    _emit();
  }

  @override
  Future<void> seek(Duration? value, {int? index}) async {
    position = value ?? Duration.zero;
    if (index != null) {
      currentIndex = index;
      _sources.add(sequenceState);
    }
  }

  void advance() {
    currentIndex++;
    position = Duration.zero;
    _sources.add(sequenceState);
  }

  @override
  Future<void> dispose() async {
    await _states.close();
    await _sources.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('playback interruptions', () {
    late _Player player;
    late PlaybackInterruptions interruptions;
    final loss = AudioInterruptionEvent(true, AudioInterruptionType.pause);
    final gain = AudioInterruptionEvent(false, AudioInterruptionType.pause);
    const saved = Duration(minutes: 2, seconds: 31);
    setUp(() async {
      player = _Player();
      interruptions = PlaybackInterruptions(player);
      await player.setAudioSource(ConcatenatingAudioSource(children: [
        AudioSource.file('/a.wav'),
        AudioSource.file('/b.wav'),
      ]));
      await player.play();
      player.position = saved;
    });
    tearDown(() async {
      await interruptions.dispose();
      await player.dispose();
    });
    test('noisy warning pauses immediately and only the original route resumes',
        () {
      interruptions.onBluetoothRoute(1);
      interruptions.onNoisy();
      expect(player.playing, isFalse);
      interruptions.onBluetoothRoute(0);
      interruptions.onBluetoothRoute(2);
      expect(player.playing, isFalse);
      interruptions.onBluetoothRoute(0);
      interruptions.onBluetoothRoute(1);
      expect(player.playing, isTrue);
      expect(player.position, saved);
    });
    test('a late noisy event does not erase Bluetooth resume intent', () {
      interruptions.onBluetoothRoute(3);
      interruptions.onBluetoothRoute(0);
      expect(player.playing, isFalse);
      interruptions.onNoisy();
      interruptions.onBluetoothRoute(3);
      expect(player.playing, isTrue);
      expect(player.position, saved);
    });
    test('reconnect waits for both call and focus, and vice versa', () {
      interruptions.onBluetoothRoute(7);
      interruptions.onCallMode(true);
      interruptions.onBluetoothRoute(0);
      interruptions.onCallMode(false);
      expect(player.playing, isFalse);
      interruptions.onBluetoothRoute(7);
      expect(player.playing, isTrue);
      interruptions.onBluetoothRoute(0);
      interruptions.onFocus(loss);
      interruptions.onCallMode(true);
      interruptions.onBluetoothRoute(7);
      expect(player.playing, isFalse);
      interruptions.onFocus(gain);
      expect(player.playing, isFalse);
      interruptions.onCallMode(false);
      expect(player.playing, isTrue);
    });
    test('manual pause before or after disconnect stays paused', () async {
      interruptions.onBluetoothRoute(1);
      await player.pause();
      interruptions.onNoisy();
      interruptions.onBluetoothRoute(0);
      interruptions.onBluetoothRoute(1);
      expect(player.playing, isFalse);
      await player.play();
      interruptions.onBluetoothRoute(0);
      interruptions.cancelResume();
      interruptions.onBluetoothRoute(1);
      expect(player.playing, isFalse);
    });
    test('manual speaker playback and changing source discard reconnect intent',
        () async {
      interruptions.onBluetoothRoute(1);
      interruptions.onBluetoothRoute(0);
      expect(interruptions.blocked, isTrue);
      interruptions.allowManualPlay();
      expect(interruptions.blocked, isFalse);
      await player.play();
      interruptions.onBluetoothRoute(1);
      interruptions.onBluetoothRoute(0);
      player.advance();
      interruptions.onBluetoothRoute(1);
      expect(player.playing, isFalse);
    });
    test('wired unplug or permanent focus loss never restarts on Bluetooth',
        () async {
      interruptions.onNoisy();
      interruptions.onBluetoothRoute(1);
      expect(player.playing, isFalse);
      await player.play();
      interruptions.onBluetoothRoute(0);
      interruptions
          .onFocus(AudioInterruptionEvent(true, AudioInterruptionType.unknown));
      interruptions.onBluetoothRoute(1);
      expect(player.playing, isFalse);
    });
    test('ring, answer and delayed focus gain preserve the exact position', () {
      interruptions.onCallMode(true);
      expect(player.playing, isFalse);
      interruptions.onFocus(loss);
      interruptions.onCallMode(true);
      interruptions.onCallMode(false);
      expect(player.playing, isFalse);
      interruptions.onFocus(gain);
      expect(player.playing, isTrue);
      expect(player.position, saved);
    });
    test('focus returning before hangup does not restart early', () {
      interruptions.onFocus(loss);
      interruptions.onCallMode(true);
      interruptions.onFocus(gain);
      expect(player.playing, isFalse);
      interruptions.onCallMode(false);
      expect(player.playing, isTrue);
      expect(player.position, saved);
    });
    test('declined call and transient focus alone both resume', () {
      interruptions.onCallMode(true);
      interruptions.onCallMode(false);
      expect(player.playing, isTrue);
      interruptions.onFocus(loss);
      expect(player.playing, isFalse);
      interruptions.onFocus(gain);
      expect(player.playing, isTrue);
    });
    test('prior pause, explicit pause and permanent loss cancel resumption',
        () async {
      await player.pause();
      interruptions.onCallMode(true);
      interruptions.onCallMode(false);
      expect(player.playing, isFalse);
      await player.play();
      interruptions.onFocus(loss);
      interruptions.cancelResume();
      interruptions.onFocus(gain);
      expect(player.playing, isFalse);
      await player.play();
      interruptions.onCallMode(true);
      interruptions
          .onFocus(AudioInterruptionEvent(true, AudioInterruptionType.unknown));
      interruptions.onCallMode(false);
      expect(player.playing, isFalse);
    });
    test('changing episodes during a call cancels the old playback intent', () {
      interruptions.onCallMode(true);
      player.advance();
      interruptions.onCallMode(false);
      expect(player.playing, isFalse);
      expect(player.currentIndex, 1);
    });
  });
  test(
      'completion shows Play immediately and tapping it replays the final episode',
      () async {
    final root = await Directory.systemTemp.createTemp('aux-completion-');
    addTearDown(() => root.delete(recursive: true));
    final ref = ProviderContainer(overrides: [
      authStateProvider.overrideWith((_) => Stream.value(_User())),
      listeningHistoryProvider.overrideWithValue(_History()),
      tasteProvider.overrideWith((_) => MusicTaste([], [], DateTime.now())),
    ]);
    addTearDown(ref.dispose);
    await ref.read(authStateProvider.future);
    final player = _Player();
    final handler = AuxAudioHandler(ref, _Catalog(), _Library(),
        player: player, resumeStore: PlaybackResumeStore(root: root));
    addTearDown(handler.dispose);
    await handler.ready;
    const first = Track(
        id: 'podcast:first',
        title: 'First',
        artistName: 'Show',
        sourceId: 'podcast',
        streamUrl: 'file:///first.wav');
    final last =
        first.copyWith(id: 'podcast:last', streamUrl: 'file:///last.wav');
    await handler.playTracks([first, last]);
    player.advance();
    await Future<void>.delayed(Duration.zero);
    expect(player.playing, isTrue);
    player.finish();
    expect(handler.playbackState.value.playing, isFalse);
    expect(handler.playbackState.value.controls, contains(MediaControl.play));
    expect(handler.playbackState.value.controls,
        isNot(contains(MediaControl.pause)));
    await Future<void>.delayed(Duration.zero);
    expect(player.playing, isFalse);
    await handler.play();
    expect(player.currentIndex, 1);
    expect(player.position, Duration.zero);
    expect(handler.playbackState.value.playing, isTrue);
    expect(handler.playbackState.value.controls, contains(MediaControl.pause));
    player.position = const Duration(seconds: 12);
    await handler.pause();
    await handler.play();
    expect(player.position, const Duration(seconds: 12));
  });
  test(
      'player resumes each episode after a song, restart, skips and auto-advance',
      () async {
    final root = await Directory.systemTemp.createTemp('aux-episodes-');
    addTearDown(() => root.delete(recursive: true));
    final ref = ProviderContainer(overrides: [
      playbackResumeStoreProvider
          .overrideWith((_) => PlaybackResumeStore(root: root)),
      authStateProvider.overrideWith((_) => Stream.value(_User())),
      listeningHistoryProvider.overrideWithValue(_History()),
      tasteProvider.overrideWith((_) => MusicTaste([], [], DateTime.now())),
    ]);
    addTearDown(ref.dispose);
    await ref.read(authStateProvider.future);
    const a = Track(
        id: 'podcast:a',
        title: 'A',
        artistName: 'Show',
        sourceId: 'podcast',
        albumId: 'show',
        streamUrl: 'file:///a.wav');
    final b =
        a.copyWith(id: 'podcast:b', title: 'B', streamUrl: 'file:///b.wav');
    final song = a.copyWith(
        id: 'music:song', sourceId: 'music', streamUrl: 'file:///song.wav');
    const aTime = Duration(minutes: 14, seconds: 3);
    const bTime = Duration(minutes: 27, seconds: 51);
    final first = _Player();
    final original = AuxAudioHandler(ref, _Catalog(), _Library(),
        player: first, resumeStore: PlaybackResumeStore(root: root));
    await original.ready;
    await original.playTrack(a);
    first.position = aTime;
    await original.playTracks([a, b], startIndex: 1);
    expect(first.position, Duration.zero);
    first.position = bTime;
    await original.playTrack(song);
    expect(first.position, Duration.zero);
    await original.dispose();

    final player = _Player();
    final reopened = AuxAudioHandler(ref, _Catalog(), _Library(),
        player: player, resumeStore: ref.read(playbackResumeStoreProvider));
    addTearDown(reopened.dispose);
    await reopened.ready;
    final shelf = ref.listen(unfinishedEpisodesProvider, (_, __) {});
    addTearDown(shelf.close);
    expect(shelf.read().map((entry) => entry.track.id), [b.id, a.id]);
    expect(
        shelf.read().first.remaining, const Duration(minutes: 32, seconds: 9));
    expect(reopened.mediaItem.value?.id, song.id);
    expect(player.playing, isFalse);
    await reopened.playTracks([a, b]);
    expect(player.position, aTime);
    await reopened.skipToNext();
    expect(player.position, bTime);
    await reopened.skipToPrevious();
    expect(player.position, aTime);
    player.advance();
    expect(player.position, bTime);
    await reopened.playTrack(a);
    expect(player.position, Duration.zero);
    expect(shelf.read().single.track.id, b.id);
    await reopened.playTrack(b);
    expect(player.position, bTime);
  });
}
