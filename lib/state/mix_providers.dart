import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/discovery.dart';
import '../data/soulbeet/get_music_suggestions.dart';
import '../data/subsonic/models.dart';
import 'providers.dart';
import 'soulbeet_providers.dart';

// "Made for you" mixes: new ones each time the app opens and on each pull
// to refresh, each with songs Discover downloaded to try.

/// Which round of mixes is showing. Starts somewhere new each launch; Home's
/// pull to refresh moves it on.
final mixRoundProvider = StateProvider<int>((_) => Random().nextInt(1 << 20));

/// The artists this round's mixes are around: some of the most played.
final mixSeedsProvider = FutureProvider<List<MixSeed>>((ref) async {
  final round = ref.watch(mixRoundProvider);
  return pickMixes(await ref.watch(topArtistsProvider.future), mixRandom('seeds', round: round));
});

/// Discover's songs to try, in the order Discover has them. Only its ids
/// are watched: Discover replaces the list on every check.
final discoverSongsProvider = Provider<List<Song>>((ref) {
  ref.watch(discoverProvider.select((d) => d?.songs.map((s) => s.id).join(',')));
  return ref.read(discoverProvider)?.songs ?? const [];
});

/// Whom Discover picks songs by for listeners of an artist (see
/// [relatedNames]). Empty when Deezer can't be reached.
final mixRelatedProvider = FutureProvider.family<Set<String>, String>((ref, artist) async {
  try {
    return await relatedNames(ref.watch(deezerClientProvider), artist);
  } on Object {
    return const {};
  }
});

/// One mix per artist, kept until the round changes so it doesn't reshuffle
/// on every visit. Discover's songs are read once they've arrived, not
/// watched: keeping or removing one doesn't reshuffle a mix.
final mixProvider = FutureProvider.family<List<Song>, String>((ref, artistId) async {
  final client = requireClient(ref);
  final round = ref.watch(mixRoundProvider);
  ref.watch(discoverSongsProvider.select((s) => s.isNotEmpty));
  final discover = ref.read(discoverSongsProvider);
  final seeds = await ref.watch(mixSeedsProvider.future);
  var seed = seeds.where((s) => s.artistId == artistId).firstOrNull;
  if (seed == null) {
    // Opened from a link, or playing from an earlier round.
    final a = await client.getArtist(artistId);
    seed = MixSeed(artistId: a.id, artist: a.name, coverArt: a.coverArt);
  }
  final related = discover.isEmpty ? const <String>{} : await ref.watch(mixRelatedProvider(seed.artist).future);
  return artistMix(client, seed, round: round, discover: discover, related: related);
});
