import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

/// Calls, transient focus loss and Bluetooth disconnection can overlap.
/// Leave the decoder paused until every interruption has cleared.
class PlaybackInterruptions {
  PlaybackInterruptions(this._player);

  final AudioPlayer _player;
  final _subscriptions = <StreamSubscription<dynamic>>[];
  bool _callActive = false;
  bool _focusLost = false;
  int _bluetoothRoute = 0;
  int? _waitingForRoute;
  IndexedAudioSource? _interrupted;

  bool get blocked => _callActive || _focusLost || _waitingForRoute != null;

  Future<void> connect() async {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());
    _subscriptions.add(session.interruptionEventStream.listen(onFocus));
    _subscriptions
        .add(session.becomingNoisyEventStream.listen((_) => onNoisy()));
    _subscriptions.add(const EventChannel('aux_music/bluetooth_media_route')
        .receiveBroadcastStream()
        .cast<int>()
        .listen(onBluetoothRoute));
    _subscriptions.add(const EventChannel('aux_music/call_audio_mode')
        .receiveBroadcastStream()
        .cast<bool>()
        .distinct()
        .listen(onCallMode));
  }

  void onBluetoothRoute(int route) {
    final previous = _bluetoothRoute;
    _bluetoothRoute = route;
    if (previous == route) return;
    if (_waitingForRoute == route) {
      _waitingForRoute = null;
    } else if (previous != 0 && (_player.playing || _interrupted != null)) {
      // Android can remove the media port before sending its noisy warning.
      _waitingForRoute ??= previous;
    }
    _update();
  }

  void onNoisy() {
    // Pause immediately before Android falls back to the loudspeaker. If the
    // route callback arrived first, preserve the pending Bluetooth resume.
    if (_waitingForRoute != null) return;
    if (_bluetoothRoute != 0 && (_player.playing || _interrupted != null)) {
      _waitingForRoute = _bluetoothRoute;
      _update();
    } else {
      cancelResume();
      unawaited(_player.pause());
    }
  }

  // The user can explicitly continue on the speaker after disconnecting.
  void allowManualPlay() {
    if (!_callActive && !_focusLost) cancelResume();
  }

  void onCallMode(bool active) {
    _callActive = active;
    _update();
  }

  void onFocus(AudioInterruptionEvent event) {
    // Notifications may temporarily lower the volume without taking playback.
    if (event.type == AudioInterruptionType.duck && event.begin) return;
    if (event.type == AudioInterruptionType.unknown) {
      // Permanent loss (another media app) does not promise a gain callback.
      _focusLost = false;
      cancelResume();
      unawaited(_player.pause());
      return;
    }
    _focusLost = event.begin;
    _update();
  }

  void _update() {
    final source = _player.sequenceState?.currentSource;
    if (blocked) {
      if (_player.playing &&
          _player.processingState != ProcessingState.completed) {
        _interrupted = source;
        unawaited(_player.pause());
      }
      return;
    }
    final previous = _interrupted;
    cancelResume();
    if (previous != null &&
        identical(source, previous) &&
        !_player.playing &&
        _player.processingState != ProcessingState.completed) {
      // The existing player holds the exact paused position, even for streams
      // without seek support. No new source, seek or listening start is needed.
      unawaited(_player.play());
    }
  }

  void cancelResume() {
    _interrupted = null;
    _waitingForRoute = null;
  }

  Future<void> dispose() async {
    cancelResume();
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
  }
}
