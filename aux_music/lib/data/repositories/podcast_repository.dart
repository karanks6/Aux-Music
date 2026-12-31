import 'package:drift/drift.dart';
import 'package:xml/xml.dart';
import 'package:xml/xml_events.dart';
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

  void remove(String key) => _entries.remove(key);

  Future<T> get(String key, Future<T> Function() load) {
    final now = DateTime.now();
    final existing = _entries[key];
    if (existing != null && existing.expires.isAfter(now)) {
      return existing.value;
    }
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
  final _episodeSearchCache = _PodcastCache<List<Track>>();

  // Use the same podcast-only directory when the embedded service is offline
  // or a device still has the old video-search backend installed.
  Future<List<Map<String, dynamic>>> _directory(String term, int limit,
      {required bool episodes}) async {
    List? results(dynamic data) {
      final body = data is String ? jsonDecode(data) : data;
      return body is Map && body['results'] is List
          ? body['results'] as List
          : null;
    }

    List? rows;
    try {
      final path = episodes ? '/search/podcasts' : '/podcasts/shows';
      final response = await _dio.get('${Env.bffUrl}$path',
          queryParameters: {'q': term, 'limit': limit});
      rows = results(response.data);
    } on DioException {
      // Fall through to a direct lookup.
    } on FormatException {
      // Invalid local response.
    }
    if (rows == null) {
      final response =
          await _dio.get('https://itunes.apple.com/search', queryParameters: {
        'term': term,
        'media': 'podcast',
        'entity': episodes ? 'podcastEpisode' : 'podcast',
        'limit': limit,
      });
      rows = results(response.data);
    }
    if (rows == null) throw const FormatException('Invalid podcast response');
    return rows.whereType<Map<String, dynamic>>().toList();
  }

  Future<List<Podcast>> searchPodcasts(String term, {int limit = 10}) async {
    final query = term.trim();
    if (query.isEmpty) return [];
    try {
      return await _searchCache.get('${query.toLowerCase()}-$limit', () async {
        final rows = await _directory(query, limit, episodes: false);
        final podcasts = <Podcast>[];
        for (final r in rows) {
          final feedUrl = r['feedUrl'];
          if (r['kind'] != 'podcast' || feedUrl is! String || feedUrl.isEmpty) {
            continue;
          }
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
    } catch (_) {
      return [];
    }
  }

  static final _musicGenre = RegExp(r'^music( |$)', caseSensitive: false);

  Future<List<Track>> searchEpisodes(String term, {int limit = 20}) {
    final query = term.trim();
    if (query.isEmpty) return Future.value([]);
    return _episodeSearchCache.get('${query.toLowerCase()}-$limit', () async {
      final rows = await _directory(query, limit, episodes: true);
      final tracks = <Track>[];
      final seen = <String>{};
      for (final row in rows) {
        if (row['kind'] != 'podcast-episode' ||
            row['episodeContentType'] != 'audio') {
          continue;
        }
        final genres = row['genres'];
        if (genres is List &&
            genres.any((genre) {
              if (genre is Map && genre['id']?.toString() == '1310') {
                return true;
              }
              final name = genre is Map ? genre['name'] : genre;
              return name is String && _musicGenre.hasMatch(name.trim());
            })) {
          continue;
        }
        final title = row['trackName'];
        final show = row['collectionName'];
        final url = row['episodeUrl'];
        if (title is! String ||
            title.trim().isEmpty ||
            show is! String ||
            show.trim().isEmpty ||
            url is! String) {
          continue;
        }
        final uri = Uri.tryParse(url);
        if (uri == null ||
            uri.host.isEmpty ||
            !(uri.isScheme('https') || uri.isScheme('http'))) {
          continue;
        }
        final guid = row['episodeGuid']?.toString().trim();
        final id =
            'podcast:${guid != null && guid.isNotEmpty ? guid : row['trackId'] ?? url}';
        if (!seen.add(id)) continue;
        final artwork = row['artworkUrl600'] ?? row['artworkUrl160'];
        final duration = row['trackTimeMillis'];
        final episode = PodcastEpisode(
          id: id,
          podcastId: (row['feedUrl'] ?? row['collectionId'] ?? show).toString(),
          title: title,
          description: '',
          streamUrl: url,
          durationMs: duration is int && duration > 0 ? duration : 0,
          artworkUrl: artwork is String ? artwork : null,
        );
        tracks.add(episode.toTrack(podcastTitle: show, podcastAuthor: show));
        if (tracks.length == limit) break;
      }
      return tracks;
    });
  }

  static const previewLimit = 15;

  void clearFeaturedPreviews(Iterable<Podcast> shows) {
    for (final show in shows) {
      _episodeCache.remove('${show.feedUrl}|$previewLimit');
    }
  }

  Future<List<PodcastEpisode>> fetchEpisodes(Podcast podcast, {int? limit}) {
    final key = '${podcast.feedUrl}|${limit ?? 'all'}';
    return _episodeCache.get(key, () async {
      final cancel = CancelToken();
      try {
        final response = await _dio.get<ResponseBody>(podcast.feedUrl,
            options: Options(responseType: ResponseType.stream),
            cancelToken: cancel);
        final items = response.data!.stream
            .cast<List<int>>()
            .transform(const Utf8Decoder(allowMalformed: true))
            .toXmlEvents()
            .normalizeEvents()
            .selectSubtreeEvents((event) => event.name == 'item')
            .toXmlNodes()
            .expand((nodes) => nodes.whereType<XmlElement>());
        final episodes = <PodcastEpisode>[];
        await for (final item in items) {
          final url = item.getElement('enclosure')?.getAttribute('url')?.trim();
          if (url == null || url.isEmpty) continue;
          final streamUrl = Uri.parse(podcast.feedUrl).resolve(url);
          if (!streamUrl.isScheme('https') && !streamUrl.isScheme('http')) {
            continue;
          }
          final duration = item.getElement('itunes:duration')?.innerText.trim();
          final parts = duration?.split(':').map(int.tryParse).toList();
          final seconds = parts != null &&
                  parts.length <= 3 &&
                  parts.every((n) => n != null && n >= 0)
              ? parts.fold<int>(0, (total, n) => total * 60 + n!)
              : 0;
          final guid = item.getElement('guid')?.innerText.trim();
          episodes.add(PodcastEpisode(
            id: guid != null && guid.isNotEmpty ? guid : streamUrl.toString(),
            podcastId: podcast.id,
            title: item.getElement('title')?.innerText ?? 'Unknown Episode',
            description: item.getElement('description')?.innerText ?? '',
            streamUrl: streamUrl.toString(),
            publishedAt: _episodeDate(item.getElement('pubDate')?.innerText),
            durationMs: seconds * 1000,
            artworkUrl: item.getElement('itunes:image')?.getAttribute('href') ??
                podcast.artworkUrl,
          ));
          if (episodes.length == limit) break;
        }
        return episodes;
      } finally {
        cancel.cancel();
      }
    });
  }
}
