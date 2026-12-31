import 'dart:async';
import 'dart:math' as math;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/local/database.dart';
import '../../data/models/track.dart';
import '../../data/repositories/listening_history.dart';
import '../../services/auth_service.dart';
import 'library_providers.dart';

final listeningHistoryProvider =
    Provider((ref) => ListeningHistory(ref.watch(databaseProvider)));

final listeningDaysProvider =
    StreamProvider.autoDispose.family<List<ListeningDay>, int>((ref, days) {
  final uid = ref.watch(authStateProvider).valueOrNull?.uid;
  if (uid == null) return Stream.value([]);
  final now = DateTime.now();
  if (days != 0) {
    final midnight = DateTime(now.year, now.month, now.day + 1);
    final rollover = Timer(midnight.difference(now), ref.invalidateSelf);
    ref.onDispose(rollover.cancel);
  }
  final since =
      days == 0 ? null : DateTime(now.year, now.month, now.day - days + 1);
  return ref.watch(listeningHistoryProvider).watch(uid, since: since);
});

final tasteProvider = Provider.autoDispose((ref) => MusicTaste(
      ref.watch(listeningDaysProvider(30)).valueOrNull ?? [],
      ref.watch(likedTracksProvider).valueOrNull ?? [],
      DateTime.now(),
    ));

class MusicTaste {
  MusicTaste(List<ListeningDay> days, List<Track> likes, DateTime now) {
    for (final row in days) {
      final age = math.max(0, now.difference(DateTime.parse(row.day)).inDays);
      // A two-week half-life and diminishing returns for looping one song.
      final weight =
          math.log(1 + row.listenedMs / 60000) * math.pow(.5, age / 14);
      _add(row.trackId, row.artist, weight.toDouble());
    }
    for (final track in likes.where((t) => !t.id.startsWith('podcast:'))) {
      _add(track.id, track.artistName, 3);
    }
  }

  final _artists = <String, double>{};
  final _tracks = <String, double>{};
  final _trackArtists = <String, String>{};
  final _creditedArtists = <String, double>{};

  // YouTube Music joins the separate artist credits with a comma and space.
  Set<String> _credits(String artists) => artists.toLowerCase()
      .split(', ').map((name) => name.trim())
      .where((name) => name.isNotEmpty && name != 'unknown artist').toSet();

  void _add(String id, String artist, double weight) {
    for (final credit in _credits(artist)) {
      _creditedArtists.update(credit, (w) => w + weight, ifAbsent: () => weight);
    }
    _trackArtists[id] = artist;
    _tracks.update(id, (v) => v + weight, ifAbsent: () => weight);
    _artists.update(artist.trim().toLowerCase(), (v) => v + weight,
        ifAbsent: () => weight);
  }

  List<({String id, String artist})> get discoverySeeds {
    final ids = _tracks.keys.where((id) => _tracks[id]! >= .4).toList()
      ..sort((a, b) {
        final byWeight = _tracks[b]!.compareTo(_tracks[a]!);
        return byWeight == 0 ? a.compareTo(b) : byWeight;
      });
    final artists = <String>{};
    return [
      for (final id in ids.where((id) =>
          artists.add(_trackArtists[id]!.trim().toLowerCase())).take(3))
        (id: id, artist: _trackArtists[id]!),
    ];
  }

  List<Track> discoveryMix(List<List<Track>> pools, Set<String> seedIds,
      {int limit = 25}) {
    final candidates = <Track>[];
    final longest = pools.fold(0, (n, pool) => math.max(n, pool.length));
    for (var i = 0; i < longest; i++) {
      for (final pool in pools) {
        if (i < pool.length && !seedIds.contains(pool[i].id)) {
          candidates.add(pool[i]);
        }
      }
    }
    return rank(candidates).take(limit).toList();
  }

  List<Track> rankShelf(String title, Iterable<Track> candidates,
      {int limit = 25}) {
    final ids = <String>{};
    final pool = candidates.where((t) => ids.add(t.id)).toList();
    if (_tracks.isEmpty) return pool.take(limit).toList();
    final chart = title == 'Global Hits' || title == 'Trending Today';
    final scores = <String, double>{};
    final credits = <String, Set<String>>{};
    final discoveries = <String>{};
    for (final (index, track) in pool.indexed) {
      final artists = credits[track.id] = _credits(track.artistName);
      final affinity = artists.fold(0.0, (best, a) => math.max(best, _creditedArtists[a] ?? 0));
      final trackWeight = _tracks[track.id] ?? 0;
      if (affinity == 0 && trackWeight == 0) discoveries.add(track.id);
      scores[track.id] = 2 / (1 + index / 10) +
          math.min(2.0, math.log(1 + affinity)) +
          .25 * math.min(2.0, math.log(1 + trackWeight));
    }

    final result = <Track>[];
    var previousArtists = <String>{};
    // Charts retain source rank bands. Genre shelves can draw from the full
    // themed playlist, including songs beyond its first screen.
    final bandSize = chart ? 5 : math.max(1, pool.length);
    for (var start = 0; start < pool.length && result.length < limit; start += bandSize) {
      final remaining = pool.sublist(start, math.min(start + bandSize, pool.length));
      while (remaining.isNotEmpty && result.length < limit) {
        final discoverySlot = !chart && result.length % 4 == 3;
        double score(Track track) {
          final repeat = credits[track.id]!.any(previousArtists.contains);
          return scores[track.id]! - (repeat ? 2 : 0) +
              (discoverySlot && discoveries.contains(track.id) ? 5 : 0);
        }
        final next = remaining.reduce((a, b) => score(a) >= score(b) ? a : b);
        remaining.remove(next);
        result.add(next);
        previousArtists = credits[next.id]!;
      }
    }
    return result;
  }

  List<Track> rank(Iterable<Track> candidates) {
    final seen = <String>{};
    final unique = candidates.where((t) => seen.add(t.id)).toList();
    if (_artists.isEmpty) return unique;
    final scores = <String, double>{};
    for (final (i, t) in unique.indexed) {
      final artist = _artists[t.artistName.trim().toLowerCase()] ?? 0;
      // Preserve upstream relevance while promoting familiar artists and discovery.
      scores[t.id] = 2 / (1 + i / 5) +
          math.log(1 + artist) -
          .25 * math.log(1 + (_tracks[t.id] ?? 0));
    }
    unique.sort((a, b) => scores[b.id]!.compareTo(scores[a.id]!));
    return unique;
  }
}
