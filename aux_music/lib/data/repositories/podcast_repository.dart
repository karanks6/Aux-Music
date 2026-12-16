import 'package:drift/drift.dart';
import 'package:xml/xml.dart';
import 'package:dio/dio.dart';
import 'dart:convert';
import 'dart:io';
import '../../data/models/podcast.dart';
import '../../data/models/track.dart';
import '../../core/config/env.dart';
import '../local/database.dart';

// Keep in-flight requests as well as recent successes. Several shelves can
// request the same feed before the first response arrives.
class _PodcastCache<T> {
  final _entries = <String, ({DateTime expires, Future<T> value})>{};

  Future<T> get(String key, Future<T> Function() load) {
    final now = DateTime.now();
    final existing = _entries[key];
    if (existing != null && existing.expires.isAfter(now))
      return existing.value;
    if (_entries.length >= 64) _entries.remove(_entries.keys.first);
    final value = load();
    _entries[key] =
        (expires: now.add(const Duration(minutes: 10)), value: value);
    value.then<void>((_) {}, onError: (Object _, StackTrace __) {
      if (identical(_entries[key]?.value, value)) _entries.remove(key);
    });
    return value;
  }
}

DateTime? _episodeDate(String? raw) {
  if (raw == null) return null;
  final text = raw.trim();
  final isoDate = DateTime.tryParse(text);
  if (isoDate != null) return isoDate;
  final match = RegExp(
    r'^(?:[A-Za-z]{3},\s*)?(\d{1,2}\s+[A-Za-z]{3}\s+\d{4})\s+(\d{2}:\d{2})(:\d{2})?\s+([+-]\d{2}:?\d{2}|[A-Za-z]{1,3})$',
  ).firstMatch(text.replaceAll(RegExp(r'\s+'), ' '));
  if (match == null) return null;
  final zone = match[4]!.toUpperCase();
  const offsets = {
    'UT': 0,
    'UTC': 0,
    'GMT': 0,
    'Z': 0,
    'EST': -300,
    'EDT': -240,
    'CST': -360,
    'CDT': -300,
    'MST': -420,
    'MDT': -360,
    'PST': -480,
    'PDT': -420
  };
  var minutes = offsets[zone];
  if (minutes == null) {
    if (!zone.startsWith('+') && !zone.startsWith('-')) return null;
    final numeric = zone.replaceAll(':', '');
    final hours = int.parse(numeric.substring(1, 3));
    final remainder = int.parse(numeric.substring(3));
    if (hours > 23 || remainder > 59) return null;
    minutes = (hours * 60 + remainder) * (zone.startsWith('-') ? -1 : 1);
  }
  try {
    // HttpDate requires a weekday and GMT. RSS permits an omitted weekday
    // and a numeric zone, so normalize those before applying the UTC offset.
    final date =
        HttpDate.parse('Mon, ${match[1]} ${match[2]}${match[3] ?? ':00'} GMT');
    return date.subtract(Duration(minutes: minutes));
  } on HttpException {
    return null;
  }
}

class PodcastRepository {
  final AuxDatabase _db;
  final Dio _dio;

  PodcastRepository(this._db, {Dio? client})
      : _dio = client ??
            Dio(BaseOptions(
                connectTimeout: const Duration(seconds: 6),
                receiveTimeout: const Duration(seconds: 10)));

  // ── Subscriptions ────────────────────────────────────────────────

  Stream<List<Podcast>> watchSubscriptions() {
    return (_db.select(_db.subscribedPodcasts)
          ..orderBy([
            (p) => OrderingTerm(
                expression: p.subscribedAt, mode: OrderingMode.desc)
          ]))
        .watch()
        .map((rows) => rows
            .map((r) => Podcast(
                  id: r.id,
                  title: r.title,
                  author: r.author,
                  description: r.description,
                  feedUrl: r.feedUrl,
                  artworkUrl: r.artworkUrl,
                ))
            .toList());
  }

  Future<void> subscribe(Podcast podcast) async {
    await _db.into(_db.subscribedPodcasts).insertOnConflictUpdate(
          SubscribedPodcast(
            id: podcast.id,
            title: podcast.title,
            author: podcast.author,
            description: podcast.description,
            artworkUrl: podcast.artworkUrl,
            feedUrl: podcast.feedUrl,
            subscribedAt: DateTime.now(),
          ),
        );
  }

  Future<void> unsubscribe(String podcastId) async {
    await (_db.delete(_db.subscribedPodcasts)
          ..where((p) => p.id.equals(podcastId)))
        .go();
  }

  // ── Parsing ──────────────────────────────────────────────────────

  Future<Podcast> parseFeedUrl(String url) async {
    final response = await _dio.get(url);
    final document = XmlDocument.parse(response.data.toString());
    final channel = document.findAllElements('channel').first;

    final title = channel.findElements('title').firstOrNull?.innerText ??
        'Unknown Podcast';
    final author =
        channel.findElements('itunes:author').firstOrNull?.innerText ??
            'Unknown Author';
    final description =
        channel.findElements('description').firstOrNull?.innerText ?? '';
    final image = channel
            .findElements('itunes:image')
            .firstOrNull
            ?.getAttribute('href') ??
        channel
            .findElements('image')
            .firstOrNull
            ?.findElements('url')
            .firstOrNull
            ?.innerText;

    // Use feed url as ID
    return Podcast(
      id: url,
      title: title,
      author: author,
      description: description,
      feedUrl: url,
      artworkUrl: image,
    );
  }

  // ── Cache ────────────────────────────────────────────────────────
  final _searchCache = _PodcastCache<List<Podcast>>();
  final _episodeCache = _PodcastCache<List<PodcastEpisode>>();
  final _videoSearchCache = _PodcastCache<List<Track>>();

  // ── iTunes API Search ────────────────────────────────────────────

  Future<List<Podcast>> searchPodcasts(String term, {int limit = 10}) async {
    final cacheKey = '$term-$limit';
    try {
      return await _searchCache.get(cacheKey, () async {
        final url =
            'https://itunes.apple.com/search?term=${Uri.encodeComponent(term)}&entity=podcast&limit=$limit';
        final response = await _dio.get(url);

        Map<String, dynamic> json;
        if (response.data is Map<String, dynamic>) {
          json = response.data;
        } else if (response.data is String) {
          json = jsonDecode(response.data);
        } else {
          json = {};
        }

        final results = json['results'] as List<dynamic>? ?? [];

        final podcasts = <Podcast>[];
        for (final r in results) {
          final feedUrl = r['feedUrl'] as String?;
          if (feedUrl == null) continue;

          podcasts.add(Podcast(
            id: feedUrl,
            title: r['collectionName'] as String? ?? 'Unknown Podcast',
            author: r['artistName'] as String? ?? 'Unknown Author',
            description: '',
            feedUrl: feedUrl,
            artworkUrl:
                r['artworkUrl600'] as String? ?? r['artworkUrl100'] as String?,
          ));
        }
        return podcasts;
      });
    } catch (e) {
      print('iTunes search error for $term: $e');
      return [];
    }
  }

  Future<List<Track>> searchYoutubePodcasts(String term, {int limit = 20}) {
    final query = term.trim();
    if (query.isEmpty) return Future.value([]);
    return _videoSearchCache.get('${query.toLowerCase()}-$limit', () async {
      final response = await _dio.get('${Env.bffUrl}/search/podcasts',
          queryParameters: {'q': query, 'limit': limit});
      final data = response.data['data'] as List;
      return data.cast<Map<String, dynamic>>().map(Track.fromJson).toList();
    });
  }

  Future<List<PodcastEpisode>> fetchEpisodes(Podcast podcast) async {
    try {
      return await _episodeCache.get(podcast.feedUrl, () async {
        final response = await _dio.get(podcast.feedUrl);
        final document = XmlDocument.parse(response.data.toString());
        final items = document.findAllElements('item');

        final episodes = <PodcastEpisode>[];
        for (final item in items) {
          final title = item.findElements('title').firstOrNull?.innerText ??
              'Unknown Episode';
          final description =
              item.findElements('description').firstOrNull?.innerText ?? '';
          final enclosure = item.findElements('enclosure').firstOrNull;
          final streamUrl = enclosure?.getAttribute('url');

          if (streamUrl == null) continue;

          final guid =
              item.findElements('guid').firstOrNull?.innerText ?? streamUrl;
          final pubDateStr =
              item.findElements('pubDate').firstOrNull?.innerText;

          final itunesDuration =
              item.findElements('itunes:duration').firstOrNull?.innerText;
          int durationMs = 0;
          if (itunesDuration != null) {
            if (itunesDuration.contains(':')) {
              final parts = itunesDuration.split(':');
              if (parts.length == 3) {
                durationMs = (int.parse(parts[0]) * 3600 +
                        int.parse(parts[1]) * 60 +
                        int.parse(parts[2])) *
                    1000;
              } else if (parts.length == 2) {
                durationMs =
                    (int.parse(parts[0]) * 60 + int.parse(parts[1])) * 1000;
              }
            } else {
              durationMs = (int.tryParse(itunesDuration) ?? 0) * 1000;
            }
          }

          final image = item
              .findElements('itunes:image')
              .firstOrNull
              ?.getAttribute('href');

          episodes.add(PodcastEpisode(
            id: guid,
            podcastId: podcast.id,
            title: title,
            description: description,
            streamUrl: streamUrl,
            publishedAt: _episodeDate(pubDateStr),
            durationMs: durationMs,
            artworkUrl: image ?? podcast.artworkUrl,
          ));
        }

        return episodes;
      });
    } catch (e) {
      print('Fetch episodes error for ${podcast.title}: $e');
      return [];
    }
  }
}
