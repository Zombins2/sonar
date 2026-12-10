import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/discovery.dart';
import '../data/made_mixes.dart';
import '../data/soulbeet/get_music_suggestions.dart';
import '../data/subsonic/models.dart';
import 'providers.dart';
import 'soulbeet_providers.dart';

// "Made for you" mixes: one for the time of day, some genres and a decade,
// then some artists. New ones each time the app opens and on each pull to
// refresh, each with a few songs Discover downloaded to try.

/// Which round of mixes is showing. Starts somewhere new each launch; Home's
/// pull to refresh moves it on.
final mixRoundProvider = StateProvider<int>((_) => Random().nextInt(1 << 20));

/// The time, as the mixes read it (tests fix it).
final clockProvider = Provider<DateTime Function()>((_) => DateTime.now);

/// The part of the day it is. Moves on by itself when the next one starts,
/// so the evening's mix replaces the afternoon's with the app left open.
final dayPartProvider = Provider<DayPart>((ref) {
  final now = ref.watch(clockProvider)();
  final next = Timer(DayPart.nextChange(now).difference(now), ref.invalidateSelf);
  ref.onDispose(next.cancel);
  return DayPart.at(now);
});

/// The artists this round's artist mixes are around: some of the most played.
final mixSeedsProvider = FutureProvider<List<MixSeed>>((ref) async {
  final round = ref.watch(mixRoundProvider);
  return pickMixes(await ref.watch(topArtistsProvider.future), mixRandom('seeds', round: round), count: 5);
});

/// The library's songs (not Discover's), with their genres and plays.
/// Read again each round, so play counts keep up.
final mixLibraryProvider = FutureProvider<List<Song>>((ref) {
  ref.watch(mixRoundProvider);
  return requireClient(ref).songsIn(null);
});

/// When this device played what (see [PlayTimes]). Read again each round.
final playTimesProvider = FutureProvider<PlayTimes>((ref) {
  ref.watch(mixRoundProvider);
  return PlayTimes.load(ref.watch(dbProvider));
});

/// This round's time-of-day, genre and decade mixes. None, rather than an
/// error, if the library can't be read: the artist mixes still show.
final themedMixesProvider = FutureProvider<List<MadeMix>>((ref) async {
  final round = ref.watch(mixRoundProvider);
  ref.watch(dayPartProvider);
  final library = ref.watch(mixLibraryProvider.future);
  final times = ref.watch(playTimesProvider.future);
  try {
    final (songs, played) = await (library, times).wait;
    return themedMixes(songs, played, ref.read(clockProvider)(), round: round);
  } on Object {
    return const [];
  }
});

/// Home's "Made for you" row: the themed mixes, then the artist mixes.
final madeForYouProvider = FutureProvider<List<MadeMix>>((ref) async {
  final themed = ref.watch(themedMixesProvider.future);
  final seeds = ref.watch(mixSeedsProvider.future);
  return [
    ...await themed,
    for (final s in await seeds) MadeMix(id: s.artistId, name: s.artist, coverArt: s.coverArt),
  ];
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

/// One mix per id ([MadeMix.id]), kept until the round changes so it
/// doesn't reshuffle on every visit. Discover's songs are read once they've
/// arrived, not watched: keeping or removing one doesn't reshuffle a mix.
final mixProvider = FutureProvider.family<List<Song>, String>((ref, id) async {
  final client = requireClient(ref);
  final round = ref.watch(mixRoundProvider);
  ref.watch(discoverSongsProvider.select((s) => s.isNotEmpty));
  final discover = ref.read(discoverSongsProvider);
  if (isThemedMix(id)) {
    final library = ref.watch(mixLibraryProvider.future);
    final times = ref.watch(playTimesProvider.future);
    final random = mixRandom(id, now: ref.read(clockProvider)(), round: round);
    return themedMix(id, await library, await times, random: random, discover: discover);
  }
  final seeds = await ref.watch(mixSeedsProvider.future);
  var seed = seeds.where((s) => s.artistId == id).firstOrNull;
  if (seed == null) {
    // Opened from a link, or playing from an earlier round.
    final a = await client.getArtist(id);
    seed = MixSeed(artistId: a.id, artist: a.name, coverArt: a.coverArt);
  }
  final related = discover.isEmpty ? const <String>{} : await ref.watch(mixRelatedProvider(seed.artist).future);
  return artistMix(client, seed, round: round, discover: discover, related: related);
});
