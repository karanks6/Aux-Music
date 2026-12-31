'use strict';

const { resolveStreamUrl: _resolveStream, getInnertube } = require('./stream_resolver');

// Cache to prevent needing a full API call during fallback
const metadataCache = new Map();
let homeRequest = 0;

function parseTrack(song) {
  if (!song || (!song.id && !song.video_id)) return null;

  // youtubei.js returns song titles sometimes as strings, sometimes as Text object
  let title = song.title || song.name;
  if (typeof title === 'object' && title.text) {
    title = title.text;
  } else if (typeof title === 'object') {
    title = title.toString();
  }

  const videoId = song.id || song.video_id;
  if (!videoId || !title) return null;

  try {
    let artworkUrl = null;
    let thumbnailUrl = null;

    if (song.thumbnails?.length) {
      artworkUrl = song.thumbnails[song.thumbnails.length - 1].url;
      thumbnailUrl = song.thumbnails[0].url;
    } else if (song.thumbnail) {
      artworkUrl = song.thumbnail[0]?.url || song.thumbnail;
      thumbnailUrl = artworkUrl;
    }

    if (artworkUrl && typeof artworkUrl === 'string') {
      artworkUrl = artworkUrl.replace(/w\d+-h\d+/, 'w500-h500');
    }

    let artistName = 'Unknown Artist';
    let artistId = '';

    if (song.artists && song.artists.length > 0) {
      artistName = song.artists.map(a => a.name).join(', ');
      if (song.artists[0].channel_id) {
        artistId = `youtube_music_artist:${song.artists[0].channel_id}`;
      }
    } else if (song.authors && song.authors.length > 0) {
      artistName = song.authors.map(a => a.name).join(', ');
      if (song.authors[0].channel_id) {
        artistId = `youtube_music_artist:${song.authors[0].channel_id}`;
      }
    } else if (song.author) {
      artistName = typeof song.author === 'string' ? song.author : (song.author.name || 'Unknown Artist');
      if (song.author && song.author.channel_id) {
        artistId = `youtube_music_artist:${song.author.channel_id}`;
      }
    }

    const parsed = {
      id: `youtube_music:${videoId}`,
      title: title,
      artistName: artistName,
      artistId: artistId,
      albumName: song.album?.name || '',
      artworkUrl: artworkUrl,
      thumbnailUrl: thumbnailUrl,
      sourceId: 'youtube_music',
      licenseType: 'CUSTOM',
      attributionString: `${artistName} · YouTube Music`,
      sourceUrl: `https://music.youtube.com/watch?v=${videoId}`,
      durationMs: song.duration?.seconds ? song.duration.seconds * 1000 : 0,
      playCount: 0,
      offlineAllowed: false,
      streamUrl: null,
      genres: [],
      language: '',
    };

    // Cache for fallback mechanism
    metadataCache.set(videoId, { title: parsed.title, artistName: parsed.artistName });

    return parsed;
  } catch (e) {
    console.error('parseTrack error for song', song.id || song.video_id, e);
    return null;
  }
}

function getTracksFromResult(res) {
  if (!res) return [];
  if (res.contents && res.contents.length > 0) {
    if (res.contents[0].type === 'MusicShelf' || res.contents[0].type === 'SectionList') {
      return res.contents.flatMap(shelf => shelf.contents || []).filter(item => item.type === 'MusicResponsiveListItem' || item.type === 'PlaylistPanelVideo');
    }
    return res.contents.filter(item => item.type === 'MusicResponsiveListItem' || item.type === 'PlaylistPanelVideo');
  }
  return [];
}

module.exports = {
  sourceId: 'youtube_music',
  displayName: 'YouTube Music',
  isEnabled: true,

  async searchTracks(query, { limit = 20, genre, language } = {}) {
    try {
      const yt = await getInnertube();

      let finalQuery = query;
      if (!query && genre) {
        finalQuery = `${genre} top hits`;
      } else if (!query && language) {
        finalQuery = `${language} top hits`;
      }

      const results = await yt.music.search(finalQuery, { type: 'song' });
      const tracks = getTracksFromResult(results);
      return tracks.slice(0, limit).map(parseTrack).filter(Boolean);
    } catch (e) {
      console.error('[YouTube Music] searchTracks error:', e.message);
      return [];
    }
  },

  async trending({ genre, language, limit = 20 } = {}) {
    try {
      const yt = await getInnertube();
      if (genre) {
        const genreMap = {
          'bollywood': 'top bollywood songs',
          'hip-hop': 'top hip hop music',
          'desi hip-hop': 'desi hip hop hits',
          'electronic': 'top edm hits',
          'english': 'top global english pop hits',
          'global pop': 'global pop music',
          'kannada': 'top kannada songs',
          'classical': 'top classical music',
          'rock': 'top rock songs',
          'jazz': 'top jazz songs',
          'punjabi': 'top punjabi hits',
          'ambient': 'relaxing ambient music',
        };
        const query = genreMap[genre.toLowerCase()] || `${genre} hit songs`;
        const results = await yt.music.search(query, { type: 'song' });
        return getTracksFromResult(results).slice(0, limit).map(parseTrack).filter(Boolean);
      }

      const query = language ? `top ${language} songs` : 'global top 50 songs';
      const results = await yt.music.search(query, { type: 'song' });
      return getTracksFromResult(results).slice(0, limit).map(parseTrack).filter(Boolean);
    } catch (e) {
      console.error('[YouTube Music] trending error:', e.message);
      return [];
    }
  },

  async getUpNext(trackId) {
    try {
      const yt = await getInnertube();
      const nativeId = trackId.replace('youtube_music:', '');
      const results = await yt.music.getUpNext(nativeId);
      return getTracksFromResult(results).map(parseTrack).filter(Boolean);
    } catch (e) {
      console.error(`[YouTube Music] getUpNext error for ${trackId}:`, e.message);
      return [];
    }
  },

  async getHomeRecommendations(requestedRound) {
    // Flutter persists the rotation across restarts of the embedded server.
    // Older clients without a round still rotate on each request.
    const round = Number.isSafeInteger(requestedRound) && requestedRound >= 0 &&
      requestedRound <= 1000000000 ? requestedRound : homeRequest++;
    const yt = await getInnertube();
    const categories = [
      { title: 'Bollywood Hits', playlist: 'Bollywood Hitlist', theme: /bollywood|hindi film/i, fallback: 'popular Bollywood film songs' },
      { title: 'Global Hits', chartId: 'PL4fGSI1pDJn5kI81J1fYWK5eZRl1zJ5kM', fallback: 'global chart hits this week' },
      { title: 'Desi Hip-Hop', playlist: 'Desi Hip Hop hits', theme: /desi hip.?hop|indian hip.?hop|desi rap/i, fallback: 'desi hip hop songs' },
      { title: 'Lofi', playlist: 'Lofi beats', theme: /lo.?fi/i, fallback: 'lofi chill beats' },
      { title: 'English Hip-Hop', playlist: 'On Everything hip hop', theme: /on everything|english hip.?hop|us hip.?hop/i, fallback: 'English rap hip hop hits' },
      { title: 'Indie', playlist: 'Indie songs', theme: /indie|independent/i, fallback: 'indie pop and indie rock songs' },
      { title: 'Trending Today', chartId: 'PL4fGSI1pDJn6t3TXLGiiJdD-sZbrG3tG0', fallback: 'viral songs trending today' },
      { title: 'Acoustic', playlist: 'Acoustic hits', theme: /acoustic|unplugged/i, fallback: 'acoustic unplugged songs' },
      { title: 'Punjabi Hits', playlist: 'Punjabi Hitlist', theme: /punjabi|panjabi/i, fallback: 'latest Punjabi hit songs' },
    ];

    async function playlistId(category) {
      if (category.chartId) return category.chartId;
      const results = await yt.music.search(category.playlist, { type: 'playlist' });
      const matches = (results.contents || []).flatMap(shelf => shelf.contents || []).filter(item =>
        item.item_type === 'playlist' && item.id && category.theme.test(item.title));
      const curated = matches.filter(item => /^(VL)?RDCLAK/.test(item.id));
      const ids = [...new Set((curated.length ? curated : matches).map(item => item.id))];
      // Give Home three batches of 25 before changing the genre playlist.
      return ids.length ? ids[Math.floor(round / 3) % ids.length] : undefined;
    }

    async function fetchCategory(category) {
      let tracks = [];
      try {
        const id = await playlistId(category);
        if (id) {
          const page = await yt.music.getPlaylist(id);
          // Include deeper cuts on long playlists without changing chart IDs.
          const items = page.items;
          const offset = items.length > 75 ? (round * 25) % items.length : 0;
          const window = items.slice(offset, offset + 75);
          if (offset && window.length < 75) window.push(...items.slice(0, 75 - window.length));
          tracks = window.map(parseTrack).filter(Boolean);
          const artists = new Set(tracks.map(track => track.artistName));
          const enoughChoices = !round || new Set(tracks.map(track => track.id)).size >= 50;
          if (tracks.length && (category.chartId || (artists.size >= 5 && enoughChoices))) {
            return { title: category.title, tracks };
          }
        }
      } catch (error) {
        console.warn('[YouTube Music] Playlist lookup failed for', category.title, error.message);
      }
      try {
        const query = [category.fallback, 'new ' + category.fallback, category.fallback + ' this month'][round % 3];
        const result = await yt.music.search(query, { type: 'song' });
        const songs = getTracksFromResult(result).slice(0, 75).map(parseTrack).filter(Boolean);
        // Spread a narrow playlist across the other relevant search results.
        const blended = [];
        for (let i = 0; i < Math.max(tracks.length, songs.length); i++) {
          if (tracks[i]) blended.push(tracks[i]);
          if (songs[i]) blended.push(songs[i]);
        }
        tracks = blended;
      } catch (error) {
        console.warn('[YouTube Music] Song lookup failed for', category.title, error.message);
      }
      return { title: category.title, tracks };
    }

    // Keep requests bounded on mobile and preserve Home's category order.
    const shelves = [];
    for (let i = 0; i < categories.length; i += 2) {
      shelves.push(...await Promise.all(categories.slice(i, i + 2).map(fetchCategory)));
    }
    return shelves.filter(shelf => shelf.tracks.length);
  },

  async getAlbumTracks(albumId) {
    return [];
  },

  async resolveStreamUrl(trackId, options = {}) {
    const nativeId = trackId.replace('youtube_music:', '');
    try {
      return await _resolveStream(nativeId, options.poToken, options.visitorData);
    } catch (e) {
      throw new Error(`[YouTube Music] Failed to resolve stream URL for ${trackId}: ${e.message}`);
    }
  },

  async getTrackInfo(trackId) {
    const nativeId = trackId.replace('youtube_music:', '');
    if (metadataCache.has(nativeId)) {
      return metadataCache.get(nativeId);
    }

    try {
      const yt = await getInnertube();
      const info = await yt.music.getInfo(nativeId);
      return {
        title: info.basic_info.title,
        artistName: info.basic_info.author,
      };
    } catch (e) {
      throw new Error(`[YouTube Music] Failed to get track info for ${trackId}: ${e.message}`);
    }
  },

  async healthCheck() {
    const yt = await getInnertube();
    const results = await yt.music.search('adele', { type: 'song' });
    if (!results.contents || !results.contents.length) throw new Error('YouTube Music returned no results');
  },
};
