import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/di/providers.dart';
import '../../core/playback/playback_providers.dart';
import '../../data/models/track.dart';
import 'package:go_router/go_router.dart';
import '../../core/router/app_router.dart';
import '../../core/providers/listening_providers.dart';
import '../../services/auth_service.dart';
import 'home_rotation.dart';

// ── Dynamic Recommendations Provider ──────────────────────────────────────

final homeRotationProvider = FutureProvider<HomeRotation>((ref) {
  final user =
      ref.watch(authStateProvider.select((auth) => auth.valueOrNull?.uid));
  return user == null ? Future.value(HomeRotation()) : HomeRotation.load(user);
});

// Switching tabs replaces the route and its default PageStorage bucket.
// Keep this bucket with the current account's Home session instead.
final _homeScrollStorageProvider = Provider((ref) {
  ref.watch(homeRotationProvider);
  return PageStorageBucket();
});

final _homeRecommendationsProvider =
    FutureProvider<Map<String, List<Track>>>((ref) async {
  final aggregator = ref.read(aggregatorProvider);
  final rotation = await ref.watch(homeRotationProvider.future);
  final shelves = await aggregator
      .getHomeRecommendations(round: rotation.round)
      .timeout(const Duration(seconds: 30), onTimeout: () => []);
  return {
    for (final shelf in shelves)
      if ((shelf['tracks'] as List<Track>).isNotEmpty)
        shelf['title'] as String: shelf['tracks'] as List<Track>,
  };
});

final _relatedProvider = FutureProvider.autoDispose
    .family<List<Track>, ({String id, String artist})>((ref, seed) async {
  return ref
      .read(aggregatorProvider)
      .relatedMusic(seed.id, seed.artist)
      .timeout(const Duration(seconds: 15), onTimeout: () => []);
});

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  HomeRotation? _rotation;

  @override
  Widget build(BuildContext context) {
    final rotation = ref.watch(homeRotationProvider).asData?.value;
    _rotation = rotation;
    final recommendationsAsync = ref.watch(_homeRecommendationsProvider);
    final taste = ref.watch(tasteProvider);
    final seeds = taste.discoverySeeds;
    final relatedPools = <String, List<Track>>{};
    final savedMix = rotation?.displayed('Made for you');
    var loadingMix = false;
    if (savedMix == null) {
      for (final seed in seeds) {
        final result = ref.watch(_relatedProvider(seed));
        if (result.isLoading) loadingMix = true;
        final tracks = result.valueOrNull;
        relatedPools[seed.id] = tracks != null && tracks.isNotEmpty
            ? tracks
            : rotation?.relatedPools[seed.id] ?? [];
      }
    }
    final related = savedMix ??
        rotation?.select(
            'Made for you',
            taste.discoveryMix(
                relatedPools.values.toList(), relatedPools.keys.toSet(),
                limit: 75)) ??
        const <Track>[];
    // Keep a failed category available without mixing it into other genres.
    final pools = {
      ...?rotation?.pools,
      ...?recommendationsAsync.asData?.value,
    };
    final shelves = {
      if (rotation != null)
        for (final entry in pools.entries)
          entry.key: rotation.displayed(entry.key) ??
              rotation.select(entry.key,
                  taste.rankShelf(entry.key, entry.value, limit: 75)),
    };
    final titles = shelves.keys.toList();
    // Don't freeze a partial mix or the previous batch shown during a pull.
    final saveMix = savedMix == null && !loadingMix && related.isNotEmpty;
    final saveShelves = !recommendationsAsync.isLoading &&
        shelves.keys.any((key) => rotation?.displayed(key) == null);
    if (rotation != null && (saveShelves || saveMix)) {
      final round = rotation.round;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _rotation != rotation || rotation.round != round) {
          return;
        }
        if (saveShelves) rotation.pools.addAll(pools);
        if (saveMix) {
          rotation.relatedPools
            ..clear()
            ..addAll(relatedPools);
        }
        unawaited(rotation.record({
          if (saveMix) 'Made for you': related,
          if (saveShelves) ...shelves,
        }));
      });
    }

    final page = Scaffold(
      body: RefreshIndicator(
        color: AuxColors.ember,
        backgroundColor: context.colors.inkRaised,
        onRefresh: () async {
          // Rotate cached candidates immediately, even for rows off screen.
          if (rotation == null) return;
          setState(rotation.advance);
          ref.invalidate(_homeScrollStorageProvider);
          try {
            await Future.wait<Object>([
              ref.refresh(_homeRecommendationsProvider.future),
              for (final seed in seeds)
                ref.refresh(_relatedProvider(seed).future),
            ]);
          } catch (error) {
            // Failed rows retain their last pool. Other rows update normally.
            debugPrint('Home refresh failed: $error');
          }
        },
        child: CustomScrollView(
          key: const PageStorageKey('home'),
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            // ── Header ───────────────────────────────────────────
            SliverAppBar(
              floating: true,
              snap: true,
              toolbarHeight: 80,
              titleSpacing: AuxSpacing.lg,
              title: Text(
                'Aux',
                style: AuxTypography.display.copyWith(
                  color: AuxColors.ember,
                  fontSize: 56,
                  fontWeight: FontWeight.bold,
                  letterSpacing: -1.0,
                ),
              ),
              actions: [
                IconButton(
                  icon: const Icon(Icons.bar_chart_rounded,
                      color: AuxColors.ember),
                  tooltip: 'Listening analytics',
                  onPressed: () {
                    ref.read(audioHandlerProvider).checkpointListening();
                    context.push(AppRoutes.analytics);
                  },
                ),
                Padding(
                  padding: const EdgeInsets.only(right: AuxSpacing.sm),
                  child: IconButton(
                    iconSize: 30,
                    icon: const Icon(Icons.person_outline_rounded),
                    tooltip: 'My Profile',
                    onPressed: () => context.push(AppRoutes.profile),
                  ),
                ),
              ],
            ),

            // ── Dynamic Shelves ────────────────────────────────────

            if (related.isNotEmpty)
              SliverToBoxAdapter(
                  child:
                      _buildCategorySection(context, 'Made for you', related)),
            if (shelves.isNotEmpty)
              SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final title = titles[index];
                    return _buildCategorySection(
                        context, title, shelves[title]!);
                  },
                  childCount: titles.length,
                ),
              )
            else
              recommendationsAsync.when(
                loading: () => SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (context, index) => _buildShimmerSection(context),
                    childCount: 3,
                  ),
                ),
                error: (e, _) => SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(AuxSpacing.xl),
                    child: Center(
                      child: Text(
                        'Temporarily unavailable.',
                        style: AuxTypography.body
                            .copyWith(color: context.colors.paperMuted),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                ),
                data: (_) => SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(AuxSpacing.xl),
                    child: Center(
                      child: Text(
                        'No recommendations found.',
                        style: AuxTypography.body
                            .copyWith(color: context.colors.paperMuted),
                      ),
                    ),
                  ),
                ),
              ),

            const SliverToBoxAdapter(child: SizedBox(height: AuxSpacing.xxxl)),
          ],
        ),
      ),
    );
    return PageStorage(
      bucket: ref.watch(_homeScrollStorageProvider),
      child: page,
    );
  }

  Widget _buildCategorySection(
      BuildContext context, String title, List<Track> tracks) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AuxSpacing.lg,
            AuxSpacing.xl,
            AuxSpacing.lg,
            AuxSpacing.md,
          ),
          child: Text(
            title,
            style: AuxTypography.titleMd.copyWith(color: context.colors.paper),
          ),
        ),
        SizedBox(
          height: 200,
          child: _TrackShelf(
              key: PageStorageKey((title, _rotation?.round)), tracks: tracks),
        ),
      ],
    );
  }

  Widget _buildShimmerSection(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AuxSpacing.lg,
            AuxSpacing.xl,
            AuxSpacing.lg,
            AuxSpacing.md,
          ),
          child: Container(
            width: 150,
            height: 24,
            decoration: BoxDecoration(
              color: context.colors.inkRaised,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
        SizedBox(
          height: 200,
          child: _buildShimmerShelf(),
        ),
      ],
    );
  }

  Widget _buildShimmerShelf() {
    return ListView.builder(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: AuxSpacing.lg),
      itemCount: 5,
      itemBuilder: (context, i) => Container(
        width: 160,
        height: 200,
        margin: const EdgeInsets.only(right: AuxSpacing.sm),
        decoration: BoxDecoration(
          color: context.colors.inkRaised,
          borderRadius: BorderRadius.circular(AuxSpacing.radiusCard),
        ),
      ),
    );
  }
}

// ── Track Shelf ───────────────────────────────────────────────────────────

class _TrackShelf extends ConsumerWidget {
  const _TrackShelf({super.key, required this.tracks});
  final List<Track> tracks;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (tracks.isEmpty) {
      return Center(
        child: Text(
          'Nothing here yet. Check back soon.',
          style: AuxTypography.body.copyWith(color: context.colors.paperMuted),
        ),
      );
    }

    return ListView.builder(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: AuxSpacing.lg),
      itemCount: tracks.length,
      itemBuilder: (context, index) {
        final track = tracks[index];
        return GestureDetector(
          onTap: () {
            final handler = ref.read(audioHandlerProvider);
            final currentItem = handler.mediaItem.value;
            final currentTrackId =
                currentItem?.extras?['trackId'] as String? ?? currentItem?.id;

            if (currentTrackId != track.id) {
              handler.playTracks(tracks, startIndex: index);
            }
            context.push(AppRoutes.nowPlaying);
          },
          child: Container(
            width: 160,
            margin: const EdgeInsets.only(right: AuxSpacing.sm),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AuxSpacing.radiusCard),
              color: context.colors.inkRaised,
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Album Art
                ClipRRect(
                  borderRadius: BorderRadius.circular(AuxSpacing.radiusCard),
                  child: track.artworkUrl != null
                      ? Image.network(
                          track.artworkUrl!,
                          fit: BoxFit.cover,
                          errorBuilder: (context, error, stackTrace) =>
                              const Center(
                            child: Icon(
                              Icons.music_note_rounded,
                              color: Colors.white54,
                              size: 40,
                            ),
                          ),
                        )
                      : const Center(
                          child: Icon(
                            Icons.music_note_rounded,
                            color: Colors.white54,
                            size: 40,
                          ),
                        ),
                ),
                // Gradient Overlay
                Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AuxSpacing.radiusCard),
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        Colors.black.withValues(alpha: 0.1),
                        Colors.black.withValues(alpha: 0.9),
                      ],
                      stops: const [0.0, 0.5, 1.0],
                    ),
                  ),
                  padding: const EdgeInsets.all(AuxSpacing.md),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Text(
                        track.title,
                        style: AuxTypography.bodySemiBold.copyWith(
                          color: Colors.white,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        track.artistName,
                        style: AuxTypography.caption.copyWith(
                          color: Colors.white70,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
