import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:aux_music/data/local/database.dart';
import 'package:aux_music/data/adapters/adapter_aggregator.dart';
import 'package:aux_music/data/models/track.dart';
import 'package:aux_music/data/models/podcast.dart';
import 'package:aux_music/data/repositories/library_repository.dart';
import 'package:aux_music/data/repositories/podcast_repository.dart';
import 'package:aux_music/services/download_manager.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:drift/native.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:sqlite3/open.dart';

class _SignedOut extends Fake implements FirebaseAuth {
  @override
  User? get currentUser => null;
}

class _Firestore extends Fake implements FirebaseFirestore {}

class _LocalStream extends Fake implements MusicAdapterAggregator {
  _LocalStream(this.url);
  final String url;
  @override
  Future<({String url, Track? fallbackTrack})> resolveStreamUrl(String trackId,
          {String? title, String? artistName}) async =>
      (url: url, fallbackTrack: null);
}

class _TestDocuments extends PathProviderPlatform {
  _TestDocuments(this.path);
  final String path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}

void main() {
  late AuxDatabase db;
  late LibraryRepository library;
  const song =
      Track(id: 'test:1', title: 'First', artistName: 'Band', sourceId: 'test');
  final second = song.copyWith(id: 'test:2', title: 'Second');
  setUpAll(() {
    if (Platform.isWindows) {
      open.overrideFor(
          OperatingSystem.windows, () => DynamicLibrary.open('winsqlite3.dll'));
    }
  });
  setUp(() {
    db = AuxDatabase.forTesting(NativeDatabase.memory());
    library = LibraryRepository(db, _SignedOut(), _Firestore());
  });
  tearDown(() => db.close());

  test('likes, download records and M3U export', () async {
    await library.toggleLikeTrack(song);
    expect(await library.isTrackLiked(song.id), isTrue);
    expect((await library.watchLikedTracks().first).single.title, song.title);
    await library.markDownloaded(song, '/music/first.m4a', 1200);
    expect((await library.getDownload(song.id))?.sizeBytes, 1200);
    expect(await library.generateM3uExport(),
        contains('Band - First\n/music/first.m4a'));
    await library.removeDownload(song.id);
    await library.toggleLikeTrack(song);
    expect(await library.getDownload(song.id), isNull);
    expect(await library.isTrackLiked(song.id), isFalse);
  });

  test('playlist creation, rename, ordering, removal and deletion', () async {
    final id = await library.createPlaylist('Mix');
    await library.renamePlaylist(id, 'Updated mix');
    expect((await library.watchPlaylists().first).single.name, 'Updated mix');
    await library.addTrackToPlaylist(id, song);
    await library.addTrackToPlaylist(id, second);
    await library.reorderPlaylistTracks(id, 0, 2);
    expect((await library.getPlaylistTracks(id)).map((t) => t.id),
        [second.id, song.id]);
    await library.removeTrackFromPlaylist(id, second.id);
    expect((await library.getPlaylistTracks(id)).single.id, song.id);
    await library.deletePlaylist(id);
    expect(await library.watchPlaylists().first, isEmpty);
    expect(await library.getPlaylistTracks(id), isEmpty,
        reason: 'Deleting a playlist should remove its track rows');
  });

  test('recent search trim, deduplication and clearing', () async {
    await library.addRecentSearch(' Aux ');
    await library.addRecentSearch('Aux');
    expect(await library.watchRecentSearches().first, ['Aux']);
    await library.clearRecentSearches();
    expect(await library.watchRecentSearches().first, isEmpty);
  });

  test('download persists bytes for offline access and deletes only its file',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('aux-download-test-');
    final original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestDocuments(directory.path);
    addTearDown(() async {
      PathProviderPlatform.instance = original;
      await directory.delete(recursive: true);
    });
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final bytes = List.generate(256, (i) => i);
    server.listen((request) {
      request.response.headers.contentType = ContentType('audio', 'mpeg');
      request.response.add(bytes);
      request.response.close();
    });
    final manager = DownloadManager(
        library, _LocalStream('http://127.0.0.1:${server.port}/test.mp3'));
    await manager.downloadTrack(song);
    final record = (await library.getDownload(song.id))!;
    expect(record.sizeBytes, bytes.length);
    expect(await File(record.localPath).readAsBytes(), bytes);
    await expectLater(manager.downloadTrack(song), throwsException);
    await manager.deleteDownload(song.id);
    expect(await File(record.localPath).exists(), isFalse);
    expect(await library.getDownload(song.id), isNull);
  });

  test('a playable preview arrives before the RSS archive finishes', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final finish = Completer<void>();
    addTearDown(() async {
      finish.complete();
      await server.close(force: true);
    });
    server.listen((req) async {
      req.response.bufferOutput = false;
      req.response.write('<rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel>'
          '<item><title>Trailer</title></item>'
          '<item><title>First</title><itunes:duration>01:xx</itunes:duration>'
          '<enclosure url="/first.mp3"/></item>\n');
      await req.response.flush();
      await finish.future;
      await req.response.close();
    });
    final url = 'http://127.0.0.1:${server.port}/feed';
    final show = Podcast(id: url, feedUrl: url, title: 'Show', author: 'Host', description: '');
    final result = await PodcastRepository(db).fetchEpisodes(show, limit: 1)
        .timeout(const Duration(seconds: 3));
    expect(result.single.title, 'First');
    expect(result.single.streamUrl, 'http://127.0.0.1:${server.port}/first.mp3');
    expect(result.single.durationMs, 0);
  });

  test('podcast subscription, RSS episode duration and publication date',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var feedRequests = 0;
    server.listen((req) {
      feedRequests++;
      req.response.headers.contentType = ContentType('application', 'xml');
      req.response.write(
          '''<rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
        <channel><title>QA feed</title><itunes:author>Test author</itunes:author>
        <item><title>Episode A</title><guid>episode-a</guid>
        <pubDate>Tue, 01 Dec 2020 12:00:00 GMT</pubDate><itunes:duration>12:34</itunes:duration>
        <enclosure url="https://example.invalid/audio.mp3" type="audio/mpeg" /></item>
        <item><title>Numeric offset</title><pubDate>1 Dec 2020 17:30:00 +0530</pubDate>
        <enclosure url="https://example.invalid/offset.mp3"/></item>
        <item><title>Unknown date</title><pubDate>unavailable</pubDate>
        <enclosure url="https://example.invalid/unknown.mp3"/></item>
        <item><title>Entry without audio</title></item></channel></rss>''');
      req.response.close();
    });
    final podcasts = PodcastRepository(db);
    final feed =
        await podcasts.parseFeedUrl('http://127.0.0.1:${server.port}/feed');
    expect(feed.title, 'QA feed');
    await podcasts.subscribe(feed);
    expect((await podcasts.watchSubscriptions().first).single.id, feed.id);
    final requestsBeforeEpisodes = feedRequests;
    final results = await Future.wait([podcasts.fetchEpisodes(feed), podcasts.fetchEpisodes(feed)]);
    final episodes = results.first;
    expect(episodes.length, 3);
    expect(episodes[1].publishedAt, DateTime.utc(2020, 12, 1, 12));
    expect(episodes[2].publishedAt, isNull);
    await podcasts.fetchEpisodes(feed);
    expect(feedRequests - requestsBeforeEpisodes, 1);
    final episode = episodes.first;
    expect(episode.durationMs, 754000);
    await podcasts.unsubscribe(feed.id);
    expect(await podcasts.watchSubscriptions().first, isEmpty);
    expect(episode.publishedAt?.toUtc(), DateTime.utc(2020, 12, 1, 12));
  });
}
