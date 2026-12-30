import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/router/app_router.dart';
import '../../core/providers/podcast_providers.dart';
import '../../core/playback/playback_providers.dart';
import '../../data/models/track.dart';

final podcastSearchProvider = FutureProvider.autoDispose.family<List<Track>, String>(
    (ref, query) => ref.watch(podcastRepositoryProvider).searchEpisodes(query));

class PodcastSearchScreen extends ConsumerStatefulWidget {
  const PodcastSearchScreen({super.key});

  @override
  ConsumerState<PodcastSearchScreen> createState() => _PodcastSearchScreenState();
}

class _PodcastSearchScreenState extends ConsumerState<PodcastSearchScreen> {
  final _searchController = TextEditingController();
  final _focusNode = FocusNode();
  Timer? _debounce;
  String _query = '';

  void _search(String input) {
    _debounce?.cancel();
    final term = input.trim();
    setState(() {});
    if (term.isEmpty || term == _query) return;
    _debounce = Timer(const Duration(milliseconds: 180), () {
      setState(() => _query = term);
    });
  }

  @override
  void initState() {
    super.initState();
    Future.microtask(() => _focusNode.requestFocus());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final term = _searchController.text.trim();
    final searchResults = term == _query && term.isNotEmpty
        ? ref.watch(podcastSearchProvider(term))
        : const AsyncLoading<List<Track>>();

    return Scaffold(
      backgroundColor: context.colors.ink,
      appBar: AppBar(
        backgroundColor: context.colors.ink,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back, color: context.colors.paper),
          onPressed: () => context.pop(),
        ),
        title: TextField(
          controller: _searchController,
          focusNode: _focusNode,
          style: AuxTypography.body.copyWith(color: context.colors.paper),
          decoration: InputDecoration(
            hintText: 'Search podcast episodes',
            hintStyle: AuxTypography.body.copyWith(color: context.colors.paperMuted),
            border: InputBorder.none,
          ),
          onChanged: _search,
        ),
        actions: [
          if (_searchController.text.isNotEmpty)
            IconButton(
              icon: Icon(Icons.clear, color: context.colors.paperMuted),
              onPressed: () {
                _searchController.clear();
                _search('');
                _focusNode.requestFocus();
              },
            ),
        ],
      ),
      body: term.isEmpty
          ? Center(
              child: Text(
                'Search for podcast episodes.',
                style: AuxTypography.body.copyWith(color: context.colors.paperMuted),
              ),
            )
          : searchResults.when(
              loading: () => const Center(
                child: CircularProgressIndicator(color: AuxColors.ember),
              ),
              error: (_, __) => Center(
                child: Text(
                  'Couldn’t load podcast episodes. Try again.',
                  style: AuxTypography.body.copyWith(color: context.colors.paperMuted),
                  textAlign: TextAlign.center,
                ),
              ),
              data: (tracks) {
                if (tracks.isEmpty) {
                  return Center(
                    child: Text(
                      'No podcasts found.',
                      style: AuxTypography.body.copyWith(color: context.colors.paperMuted),
                    ),
                  );
                }
                return ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: AuxSpacing.md),
                  itemCount: tracks.length,
                  itemBuilder: (context, index) {
                    final track = tracks[index];
                    return ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: AuxSpacing.lg, vertical: AuxSpacing.xs),
                      leading: ClipRRect(
                        borderRadius: BorderRadius.circular(AuxSpacing.sm),
                        child: track.artworkUrl != null
                            ? Image.network(
                                track.artworkUrl!,
                                width: 50,
                                height: 50,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => const Icon(Icons.podcasts_rounded, size: 50, color: Colors.white54),
                              )
                            : const Icon(Icons.podcasts_rounded, size: 50, color: Colors.white54),
                      ),
                      title: Text(
                        track.title,
                        style: AuxTypography.bodySemiBold.copyWith(color: context.colors.paper),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        track.artistName,
                        style: AuxTypography.caption.copyWith(color: context.colors.paperMuted),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () {
                        final handler = ref.read(audioHandlerProvider);
                        handler.playTracks(tracks, startIndex: index);
                        context.push(AppRoutes.nowPlaying);
                      },
                    );
                  },
                );
              },
            ),
    );
  }
}
