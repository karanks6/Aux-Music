import 'dart:convert';
import 'dart:io';

import 'package:aux_music/core/proxy/lazy_audio_source.dart';
import 'package:aux_music/data/models/track.dart';
import 'package:aux_music/services/playback_resume.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const song = Track(
    id: 'youtube_music:one',
    title: 'First song',
    artistName: 'First artist',
    artworkUrl: 'https://example.invalid/art.jpg',
    sourceId: 'youtube_music',
    streamUrl: 'http://127.0.0.1:1234/stale',
    durationMs: 120000,
  );
  const episode = Track(
    id: 'podcast:two',
    title: 'Second item',
    artistName: 'Second artist',
    sourceId: 'podcast',
    streamUrl: 'https://example.invalid/podcast.mp3',
  );
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('aux-resume-test-');
  });
  tearDown(() async => root.delete(recursive: true));

  test(
      'unfinished episodes persist most recent first, without duplicate aliases',
      () async {
    final a = episode.copyWith(durationMs: 180000);
    final b = episode.copyWith(
        id: 'podcast:b', streamUrl: 'https://example.invalid/b');
    final store = PlaybackResumeStore(root: root);
    var changes = 0;
    store.addListener(() => changes++);
    await store.saveEpisode('u', a, const Duration(seconds: 15));
    await store.saveEpisode('u', b, const Duration(seconds: 23));
    final fromSearch = a.copyWith(id: 'podcast:other');
    await store.saveEpisode('u', fromSearch, const Duration(minutes: 1));
    await store.save(
        'u', const PlaybackResume([song], 0, Duration(seconds: 14)));
    expect(changes, 3);
    final reopened = PlaybackResumeStore(root: root);
    await reopened.read('u');
    expect(reopened.unfinishedEpisodes('other'), isEmpty);
    final items = reopened.unfinishedEpisodes('u');
    expect(items.map((e) => e.track), [fromSearch, b]);
    expect(items.first.remaining, const Duration(minutes: 2));
    expect(items.last.remaining, isNull);
    await reopened.saveEpisode('u', a, const Duration(minutes: 3));
    expect(reopened.unfinishedEpisodes('u').single.track, b);
    await reopened.saveEpisode('u', b, Duration.zero);
    expect(reopened.unfinishedEpisodes('u'), isEmpty);
  });

  test(
      'old positions recover from the queue and feeds without changing progress',
      () async {
    final store = PlaybackResumeStore(root: root);
    final a = episode.copyWith(albumId: 'https://example.invalid/feed');
    final b =
        a.copyWith(id: 'podcast:b', streamUrl: 'https://example.invalid/b');
    await store.saveEpisode('u', a, const Duration(seconds: 7));
    await store.save('u', PlaybackResume([b], 0, const Duration(seconds: 24)));
    final path = await root
        .list(recursive: true)
        .firstWhere((file) => file.path.endsWith('episodes.json'));
    final file = File(path.path);
    final rows = jsonDecode(await file.readAsString()) as List;
    for (final row in rows) {
      row.remove('track');
    }
    await file.writeAsString(jsonEncode(rows));
    final upgraded = PlaybackResumeStore(root: root);
    await upgraded.read('u');
    expect(upgraded.unfinishedEpisodes('u').single.track, b);
    expect(upgraded.missingEpisodeFeeds('u'), {a.albumId});
    await upgraded.recoverEpisodes('u', [a, b]);
    expect(upgraded.missingEpisodeFeeds('u'), isEmpty);
    final reopened = PlaybackResumeStore(root: root);
    await reopened.read('u');
    expect(reopened.unfinishedEpisodes('u').map((e) => e.position.inSeconds),
        [24, 7]);
  });

  test(
      'episodes keep independent positions across songs, accounts and restarts',
      () async {
    final first = episode.copyWith(albumId: 'https://example.invalid/show');
    final second = first.copyWith(
        id: 'podcast:three', streamUrl: 'https://example.invalid/three.mp3');
    final store = PlaybackResumeStore(root: root);
    await store.save(
        'a', PlaybackResume([first], 0, const Duration(minutes: 16)));
    await store.save(
        'a', PlaybackResume([first, second], 1, const Duration(minutes: 7)));
    await store.save(
        'b', PlaybackResume([first], 0, const Duration(minutes: 2)));
    await store.save(
        'a', const PlaybackResume([song], 0, Duration(seconds: 42)));

    final reopened = PlaybackResumeStore(root: root);
    expect((await reopened.read('a'))!.tracks.single.id, song.id);
    await reopened.read('b');
    expect(reopened.episodePosition('a', first), const Duration(minutes: 16));
    expect(reopened.episodePosition('a', second), const Duration(minutes: 7));
    expect(reopened.episodePosition('a', song), Duration.zero);
    expect(reopened.episodePosition('b', first), const Duration(minutes: 2));
    expect(reopened.episodePosition('b', second), Duration.zero);
    expect(reopened.episodePosition('a', first.copyWith(albumId: 'other-feed')),
        Duration.zero);

    await reopened.saveEpisode('a', first, Duration.zero);
    expect(reopened.episodePosition('a', first), Duration.zero);
    expect(reopened.episodePosition('a', second), const Duration(minutes: 7));
    await reopened.saveEpisode(
        'a', second.copyWith(durationMs: 420000), const Duration(minutes: 7));
    final finished = PlaybackResumeStore(root: root);
    await finished.read('a');
    expect(finished.episodePosition('a', first), Duration.zero);
    expect(finished.episodePosition('a', second), Duration.zero);
  });

  test('a publisher ID or matching enclosure links search and RSS playback',
      () async {
    final store = PlaybackResumeStore(root: root);
    final rss =
        episode.copyWith(id: 'guid', albumId: 'http://example.invalid/rss/');
    final search = episode.copyWith(
        id: 'podcast:guid', albumId: 'https://example.invalid/rss');
    const saved = Duration(milliseconds: 241345);
    await store.saveEpisode('a', rss, saved);
    expect(
        store.episodePosition('a',
            search.copyWith(streamUrl: 'https://example.invalid/updated.mp3')),
        saved);
    expect(
        store.episodePosition('a', search.copyWith(id: 'podcast:123')), saved);
    expect(store.episodePosition('a', search.copyWith(durationMs: 150000)),
        Duration.zero);
    final directory = search.copyWith(id: 'podcast:123');
    await store.saveEpisode('a', directory, const Duration(minutes: 6));
    final reopened = PlaybackResumeStore(root: root);
    await reopened.read('a');
    expect(reopened.episodePosition('a', rss), const Duration(minutes: 6));
    await reopened.saveEpisode('a', rss, Duration.zero);
    expect(reopened.episodePosition('a', directory), Duration.zero);
  });

  test('a new player restores the right account, queue, index and last seek',
      () async {
    final store = PlaybackResumeStore(root: root);
    expect(await store.read('user'), isNull);
    await Future.wait([
      store.save('user', const PlaybackResume([song], 0, Duration(seconds: 6))),
      store.save(
          'user',
          const PlaybackResume(
              [episode, song], 1, Duration(milliseconds: 48732))),
    ]);
    final reopened = PlaybackResumeStore(root: root);
    expect(await reopened.read('another-user'), isNull);
    final saved = (await reopened.read('user'))!;
    expect(saved.index, 1);
    expect(saved.position.inMilliseconds, 48732);
    expect(saved.tracks, [episode, song.copyWith(streamUrl: null)]);
    await reopened.save('user', null);
    expect(await store.read('user'), isNull);
  });

  test('invalid, finished or missing positions cannot break startup', () async {
    final store = PlaybackResumeStore(root: root);
    for (final ms in [-1, 120000, 140000]) {
      await store.save(
          'user', PlaybackResume([song], 0, Duration(milliseconds: ms)));
      expect((await store.read('user'))!.position, Duration.zero);
    }
    await store.save('user', const PlaybackResume([song], 9, Duration.zero));
    expect(await store.read('user'), isNull);
    final file =
        await root.list(recursive: true).where((f) => f is File).single;
    await File(file.path).writeAsString('{"tracks":');
    expect(await store.read('user'), isNull);
  });

  test('seeking reports real byte ranges and handles servers ignoring Range',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final ranges = <String?>[];
    server.listen((request) async {
      ranges.add(request.headers.value('range'));
      if (request.uri.path == '/partial') {
        request.response.statusCode = 206;
        request.response.headers.set('content-range', 'bytes 2-4/6');
        request.response.add([2, 3, 4]);
      } else {
        request.response.contentLength = 6;
        request.response.add([0, 1, 2, 3, 4, 5]);
      }
      await request.response.close();
    });
    LazyAudioSource source(String path) => LazyAudioSource(
        resolveUrl: () async => 'http://127.0.0.1:${server.port}/$path');
    final partial = await source('partial').request(2, 5);
    expect(await partial.stream.expand((chunk) => chunk).toList(), [2, 3, 4]);
    expect(partial.offset, 2);
    expect(partial.contentLength, 3);
    expect(partial.sourceLength, 6);
    final full = await source('full').request(2);
    await full.stream.drain<void>();
    expect(full.offset, isNull);
    expect(full.contentLength, 6);
    expect(full.sourceLength, 6);
    expect(ranges, ['bytes=2-4', 'bytes=2-']);
  });
}
