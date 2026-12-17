import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/repositories/podcast_repository.dart';
import '../../data/models/podcast.dart';
import 'library_providers.dart';

final podcastRepositoryProvider = Provider<PodcastRepository>((ref) {
  return PodcastRepository(ref.watch(databaseProvider));
});

final subscribedPodcastsProvider = StreamProvider<List<Podcast>>((ref) {
  return ref.watch(podcastRepositoryProvider).watchSubscriptions();
});

final podcastEpisodesProvider = StreamProvider.autoDispose.family<List<PodcastEpisode>, Podcast>((ref, podcast) async* {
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
