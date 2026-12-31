import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/repositories/podcast_repository.dart';
import '../../data/models/podcast.dart';
import '../../data/repositories/featured_podcasts.dart';
import '../../services/auth_service.dart';
import '../../services/playback_resume.dart';
import 'library_providers.dart';

final playbackResumeStoreProvider =
    ChangeNotifierProvider((ref) => PlaybackResumeStore());

final unfinishedEpisodesProvider =
    Provider.autoDispose<List<EpisodeProgress>>((ref) {
  final user = ref.watch(authStateProvider).valueOrNull?.uid;
  if (user == null) return const [];
  final store = ref.watch(playbackResumeStoreProvider);
  for (final feed in store.missingEpisodeFeeds(user)) {
    ref.watch(_recoverFeed((user, feed)));
  }
  return store.unfinishedEpisodes(user);
});

// Only older bookmarks outside the saved queue need a feed lookup. A slow
// publisher should never delay the rest of Continue listening.
final _recoverFeed =
    FutureProvider.autoDispose.family<void, (String, String)>((ref, key) async {
  final (user, feed) = key;
  final store = ref.read(playbackResumeStoreProvider);
  final repo = ref.watch(podcastRepositoryProvider);
  final known =
      featuredPodcasts.where((show) => show.feedUrl == feed).firstOrNull;
  final show = known ?? await repo.parseFeedUrl(feed);
  final episodes = await repo.fetchEpisodes(show);
  await store.recoverEpisodes(
      user,
      episodes.map((episode) => episode.toTrack(
          podcastTitle: show.title, podcastAuthor: show.author)));
});

final podcastRepositoryProvider = Provider<PodcastRepository>((ref) {
  return PodcastRepository(ref.watch(databaseProvider));
});

final subscribedPodcastsProvider = StreamProvider<List<Podcast>>((ref) {
  return ref.watch(podcastRepositoryProvider).watchSubscriptions();
});

final podcastEpisodesProvider = StreamProvider.autoDispose
    .family<List<PodcastEpisode>, Podcast>((ref, podcast) async* {
  final repo = ref.watch(podcastRepositoryProvider);
  final recent = await repo.fetchEpisodes(podcast, limit: 15);
  yield recent;
  if (recent.length == 15) {
    try {
      final archive = await repo.fetchEpisodes(podcast);
      if (archive.length > recent.length) yield archive;
    } catch (_) {
      // The recent episodes remain playable if the archive transfer fails.
    }
  }
});
