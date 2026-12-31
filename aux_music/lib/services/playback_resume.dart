import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../data/models/track.dart';

class PlaybackResume {
  const PlaybackResume(this.tracks, this.index, this.position);

  final List<Track> tracks;
  final int index;
  final Duration position;

  Map<String, dynamic> toJson() => {
        'index': index,
        'positionMs': position.inMilliseconds,
        'tracks': [
          for (final track in tracks)
            // Music URLs can be signed or point to a previous local proxy.
            // Resolve them again by ID. RSS enclosures have direct URLs.
            track
                .copyWith(
                  streamUrl:
                      track.sourceId == 'podcast' ? track.streamUrl : null,
                )
                .toJson(),
        ],
      };

  factory PlaybackResume.fromJson(Map<String, dynamic> json) {
    final tracks = (json['tracks'] as List)
        .map((row) => Track.fromJson(row as Map<String, dynamic>))
        .toList();
    final index = json['index'] as int;
    if (index < 0 || index >= tracks.length || tracks[index].id.isEmpty) {
      throw const FormatException('Invalid saved queue');
    }
    final ms = json['positionMs'] as int;
    final duration = tracks[index].durationMs;
    final finished = duration > 0 && ms >= duration;
    return PlaybackResume(
        tracks, index, Duration(milliseconds: ms < 0 || finished ? 0 : ms));
  }
}

class EpisodeProgress {
  const EpisodeProgress(this.track, this.position);

  final Track track;
  final Duration position;

  Duration? get remaining => track.durationMs > 0
      ? Duration(milliseconds: track.durationMs) - position
      : null;
}

// Directory results may use a different ID for an RSS episode. Keep aliases
// together so resuming or finishing via either route updates the same position.
class _EpisodeBookmark {
  _EpisodeBookmark(this.keys, this.ms, this.track);
  final Set<String> keys;
  final int ms;
  Track? track;

  Map<String, dynamic> toJson() => {
        'keys': keys.toList(),
        'ms': ms,
        if (track != null) 'track': track!.toJson(),
      };
}

/// Serialize updates so an earlier periodic write cannot overwrite a pause or
/// seek. A process exit during a write leaves the previous file intact.
class PlaybackResumeStore extends ChangeNotifier {
  PlaybackResumeStore({Directory? root}) : _root = root;
  Directory? _root;
  Future<void> _writes = Future.value();
  final _episodes = <String, Map<String, _EpisodeBookmark>>{};

  Future<File> _file(String user, [String name = 'last.json']) async {
    _root ??= await getApplicationSupportDirectory();
    final account = base64Url.encode(utf8.encode(user));
    final dir = Directory(p.join(_root!.path, 'playback', account));
    await dir.create(recursive: true);
    return File(p.join(dir.path, name));
  }

  // An RSS GUID is unique within a feed, not necessarily across publishers.
  // Directory results can omit the GUID, so also match the same enclosure.
  Iterable<String> _keys(Track track) sync* {
    final feed = track.albumId
        .replaceFirst(RegExp(r'^https?://'), '')
        .replaceFirst(RegExp(r'/$'), '');
    final id = track.id.replaceFirst(RegExp(r'^podcast:'), '');
    yield jsonEncode([feed, 'id', id]);
    final url = track.streamUrl;
    if (url != null && url.startsWith('http')) {
      yield jsonEncode([feed, 'audio', url]);
    }
  }

  Future<Map<String, _EpisodeBookmark>> _loadEpisodes(String user) async {
    if (_episodes.containsKey(user)) return _episodes[user]!;
    final positions = <String, _EpisodeBookmark>{};
    try {
      final file = await _file(user, 'episodes.json');
      if (await file.exists()) {
        final data = jsonDecode(await file.readAsString()) as List;
        for (final row in data.whereType<Map<String, dynamic>>()) {
          final ms = row['ms'];
          final keys = row['keys'];
          if (ms is! int || ms <= 0 || keys is! List) continue;
          Track? track;
          if (row['track'] is Map<String, dynamic>) {
            try {
              final saved = Track.fromJson(row['track']);
              if (saved.sourceId == 'podcast') track = saved;
            } catch (_) {
              // Retain the position even if the metadata cannot be decoded.
            }
          }
          final bookmark =
              _EpisodeBookmark(keys.whereType<String>().toSet(), ms, track);
          for (final key in bookmark.keys) {
            positions[key] = bookmark;
          }
        }
      }
    } catch (_) {
      debugPrint('Unable to load episode positions');
    }
    final loaded = _episodes.putIfAbsent(user, () => positions);
    if (loaded.isNotEmpty) notifyListeners();
    return loaded;
  }

  // The map keeps insertion order. Move updated bookmarks to the end and
  // collapse their aliases so a search result and its RSS entry appear once.
  List<EpisodeProgress> unfinishedEpisodes(String user) {
    final bookmarks = _episodes[user]?.values.toSet().toList().reversed;
    if (bookmarks == null) return const [];
    return [
      for (final bookmark in bookmarks)
        if (bookmark.track case final track?)
          if (track.durationMs <= 0 || bookmark.ms < track.durationMs)
            EpisodeProgress(track, Duration(milliseconds: bookmark.ms)),
    ];
  }

  // The original bookmark format stored only keys and elapsed milliseconds.
  Set<String> missingEpisodeFeeds(String user) {
    final feeds = <String>{};
    for (final bookmark
        in _episodes[user]?.values.toSet() ?? <_EpisodeBookmark>{}) {
      if (bookmark.track != null) continue;
      for (final key in bookmark.keys) {
        try {
          final feed = jsonDecode(key)[0] as String;
          final uri = Uri.tryParse('https://$feed');
          if (uri != null && uri.host.contains('.')) feeds.add(uri.toString());
        } catch (_) {
          // Malformed keys must not prevent recovery of other episodes.
        }
      }
    }
    return feeds;
  }

  Future<void> recoverEpisodes(String user, Iterable<Track> tracks) {
    return _writes = _writes.then((_) async {
      final positions = await _loadEpisodes(user);
      var changed = false;
      for (final track in tracks) {
        if (track.sourceId != 'podcast') continue;
        for (final key in _keys(track)) {
          final bookmark = positions[key];
          if (bookmark == null || bookmark.track != null) continue;
          bookmark.track = track;
          changed = true;
        }
      }
      if (changed) await _writeEpisodes(user, positions);
    }).catchError((Object _) {
      debugPrint('Unable to recover podcast metadata');
    });
  }

  Future<void> _writeEpisodes(
      String user, Map<String, _EpisodeBookmark> positions) async {
    notifyListeners();
    await _replace(
        await _file(user, 'episodes.json'), positions.values.toSet().toList());
  }

  Duration episodePosition(String user, Track track) {
    if (track.sourceId != 'podcast') return Duration.zero;
    for (final key in _keys(track)) {
      final ms = _episodes[user]?[key]?.ms;
      if (ms != null && (track.durationMs <= 0 || ms < track.durationMs)) {
        return Duration(milliseconds: ms);
      }
    }
    return Duration.zero;
  }

  Future<void> _replace(File file, Object data) async {
    final pending = File('${file.path}.tmp');
    await pending.writeAsString(jsonEncode(data), flush: true);
    await pending.rename(file.path);
  }

  Future<void> saveEpisode(String user, Track track, Duration position) {
    if (track.sourceId != 'podcast') return Future.value();
    return _writes = _writes.then((_) async {
      final positions = await _loadEpisodes(user);
      final ms = position.inMilliseconds;
      final finished = track.durationMs > 0 && ms >= track.durationMs;
      final keys = _keys(track).toSet();
      final existing =
          keys.map((k) => positions[k]).whereType<_EpisodeBookmark>().toSet();
      if (existing.length == 1 &&
          existing.first.ms == ms &&
          existing.first.track == track &&
          existing.first.keys.containsAll(keys) &&
          !finished) {
        return;
      }
      for (final bookmark in existing) {
        keys.addAll(bookmark.keys);
      }
      if ((ms <= 0 || finished) && existing.isEmpty) return;
      for (final key in keys) {
        positions.remove(key);
      }
      if (ms > 0 && !finished) {
        final bookmark = _EpisodeBookmark(keys, ms, track);
        for (final key in keys) {
          positions[key] = bookmark;
        }
      }
      await _writeEpisodes(user, positions);
    }).catchError((Object _) {
      debugPrint('Unable to save podcast progress');
    });
  }

  Future<PlaybackResume?> read(String user) async {
    try {
      await _writes;
      await _loadEpisodes(user);
      final file = await _file(user);
      if (!await file.exists()) return null;
      final saved =
          PlaybackResume.fromJson(jsonDecode(await file.readAsString()));
      if (_episodes[user]!.values.any((entry) => entry.track == null)) {
        await recoverEpisodes(user, saved.tracks);
      }
      return saved;
    } catch (_) {
      // Missing storage or a corrupt record must never block app startup.
      return null;
    }
  }

  Future<void> save(String user, PlaybackResume? state) {
    if (state != null &&
        state.index >= 0 &&
        state.index < state.tracks.length) {
      saveEpisode(user, state.tracks[state.index], state.position);
    }
    return _writes = _writes.then((_) async {
      final file = await _file(user);
      if (state == null) {
        if (await file.exists()) await file.delete();
        return;
      }
      await _replace(file, state.toJson());
    }).catchError((Object _) {
      debugPrint('Unable to save playback position');
    });
  }
}
