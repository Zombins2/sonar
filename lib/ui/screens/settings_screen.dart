import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../audio/transitions.dart';
import '../../core/nav.dart';
import '../../core/platform.dart';
import '../../core/scene_style.dart';
import '../../core/theme.dart';
import '../../data/discover/discover.dart';
import '../../data/subsonic/subsonic_client.dart';
import '../../state/providers.dart';
import '../../state/soulbeet_providers.dart';
import '../desktop_shortcuts.dart';
import '../guided_tour.dart';
import '../widgets/common.dart';
import '../widgets/cover_art.dart';

/// Image cache on disk + cached API responses in the DB.
final cacheSizeProvider = FutureProvider.autoDispose<int>((ref) async {
  var bytes = await ref.read(dbProvider).apiCacheBytes();
  final tmp = (await getTemporaryDirectory()).path;
  for (final key in [DefaultCacheManager.key, 'sonarCovers']) {
    final dir = Directory(p.join(tmp, key));
    if (!await dir.exists()) continue;
    await for (final f in dir.list(recursive: true, followLinks: false).handleError((Object _) {})) {
      // The image cache tidies itself while this counts: skip what's gone.
      if (f is File) bytes += await f.length().catchError((Object _) => 0);
    }
  }
  return bytes;
});

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final creds = ref.watch(sessionProvider).valueOrNull;
    final stream = ref.watch(settingsProvider);
    final cache = ref.watch(cacheSizeProvider);
    final host = creds == null ? '' : Uri.tryParse(creds.baseUrl)?.host ?? creds.baseUrl;

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      // A readable column on a wide desktop window, under the page title.
      body: Align(
        alignment: Alignment.topLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: _list(context, ref, creds: creds, host: host, stream: stream, cache: cache),
        ),
      ),
    );
  }

  Widget _list(
    BuildContext context,
    WidgetRef ref, {
    required ServerCredentials? creds,
    required String host,
    required StreamSettings stream,
    required AsyncValue<int> cache,
  }) => ListView(
    padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom + 24),
    children: [
      const _Header('Account'),
      ListTile(
        leading: const CircleAvatar(
          backgroundColor: SonarColors.surfaceElevated,
          child: Icon(Icons.person_rounded, color: SonarColors.textPrimary),
        ),
        title: Text(creds?.username ?? ''),
        subtitle: Text(host),
      ),
      ListTile(
        leading: const Icon(Icons.logout_rounded),
        title: const Text('Log out'),
        onTap: () async {
          final ok = await showDialog<bool>(
            context: context,
            builder: (d) => AlertDialog(
              title: const Text('Log out?'),
              content: const Text('This stops playback and clears the queue and cached library data.'),
              actions: [
                TextButton(onPressed: () => Navigator.of(d).pop(false), child: const Text('Cancel')),
                TextButton(onPressed: () => Navigator.of(d).pop(true), child: const Text('Log out')),
              ],
            ),
          );
          if (ok == true) await ref.read(sessionProvider.notifier).logout();
        },
      ),
      const _Header('Streaming quality'),
      _QualityTile(
        icon: Icons.wifi_rounded,
        // A PC is never on mobile data, so it has just the one setting.
        title: isDesktopPlatform ? 'Quality' : 'Wi-Fi',
        value: stream.wifi,
        onChanged: (v) => ref.read(settingsProvider.notifier).set(wifi: v),
      ),
      if (!isDesktopPlatform)
        _QualityTile(
          icon: Icons.signal_cellular_alt_rounded,
          title: 'Mobile data',
          value: stream.cellular,
          onChanged: (v) => ref.read(settingsProvider.notifier).set(cellular: v),
        ),
      const Padding(
        padding: EdgeInsets.fromLTRB(SonarSpacing.gutter, 4, SonarSpacing.gutter, 0),
        child: Text(
          'Applies to songs added to the queue from now on.',
          style: TextStyle(color: SonarColors.textSecondary, fontSize: 13),
        ),
      ),
      const _Header('Storage'),
      ListTile(
        leading: const Icon(Icons.sd_storage_outlined),
        title: const Text('Cache'),
        subtitle: Text(cache.when(data: formatBytes, loading: () => 'Calculating…', error: (_, _) => 'Unknown')),
        trailing: TextButton(
          onPressed: () async {
            await DefaultCacheManager().emptyCache();
            await coverCacheManager.emptyCache();
            await ref.read(dbProvider).clearApiCache();
            PaintingBinding.instance.imageCache.clear();
            ref.invalidate(cacheSizeProvider);
            // Re-fetch art for downloads so they still look right offline.
            final client = ref.read(clientProvider);
            if (client != null && ref.read(reachableProvider)) {
              for (final c in ref.read(downloadManagerProvider).collections) {
                if (c.coverArt != null) precacheCoverArt(client, c.coverArt!).catchError((_) {});
              }
            }
            if (context.mounted) showSnack(context, 'Cache cleared');
          },
          child: const Text('Clear'),
        ),
      ),
      const _Header('Playback'),
      SwitchListTile(
        secondary: const Icon(Icons.all_inclusive_rounded),
        title: const Text('Autoplay'),
        subtitle: const Text('When your queue ends, keep playing similar songs from your library'),
        value: stream.autoplay,
        onChanged: (v) => ref.read(settingsProvider.notifier).set(autoplay: v),
      ),
      // Not on the TV: it can play only one song at a time (audio_handler.dart).
      if (!onTv) const _CrossfadeTile(),
      SwitchListTile(
        secondary: const Icon(Icons.equalizer_rounded),
        title: const Text('Even out volume'),
        subtitle: const Text(
          'Uses the songs\' ReplayGain tags. Albums played in order keep their own loud and quiet moments',
        ),
        value: stream.levelVolume,
        onChanged: (v) => ref.read(settingsProvider.notifier).set(levelVolume: v),
      ),
      const _Header('Lyrics'),
      SwitchListTile(
        secondary: const Icon(Icons.lyrics_outlined),
        title: const Text('Find synced lyrics online'),
        subtitle: const Text(
          'When a song only has plain lyrics, look up timed ones on LRCLIB '
          '(sends the song title and artist)',
        ),
        value: stream.onlineLyrics,
        onChanged: (v) => ref.read(settingsProvider.notifier).set(onlineLyrics: v),
      ),
      const _Header('Visuals'),
      const _SceneTile(),
      if (ref.watch(soulbeetAvailableProvider)) ...[const _Header('Discover'), const _DiscoverTiles()],
      if (isDesktopPlatform) ...[
        const _Header('Keyboard shortcuts'),
        for (final (keys, does) in playerShortcutHelp)
          ListTile(
            dense: true,
            title: Text(does),
            trailing: Text(
              keys,
              style: const TextStyle(fontWeight: FontWeight.w700, color: SonarColors.textSecondary),
            ),
          ),
      ],
      if (!isDesktopPlatform) ...[
        const _Header('Downloads'),
        SwitchListTile(
          secondary: const Icon(Icons.signal_cellular_alt_rounded),
          title: const Text('Download over mobile data'),
          subtitle: const Text('Off: downloads wait for Wi-Fi'),
          value: stream.downloadOnCellular,
          onChanged: (v) => ref.read(settingsProvider.notifier).set(downloadOnCellular: v),
        ),
        ListTile(
          leading: const Icon(Icons.download_for_offline_outlined),
          title: const Text('Storage used'),
          subtitle: Text(
            '${ref.watch(downloadBytesProvider).when(data: formatBytes, loading: () => 'Calculating…', error: (_, _) => 'Unknown')}'
            ' · app storage',
          ),
          trailing: TextButton(
            onPressed: ref.watch(downloadManagerProvider).collections.isEmpty
                ? null
                : () async {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (d) => AlertDialog(
                        title: const Text('Remove all downloads?'),
                        content: const Text('Downloaded music will be deleted from this phone.'),
                        actions: [
                          TextButton(onPressed: () => Navigator.of(d).pop(false), child: const Text('Cancel')),
                          TextButton(onPressed: () => Navigator.of(d).pop(true), child: const Text('Remove all')),
                        ],
                      ),
                    );
                    if (ok == true) await ref.read(downloadManagerProvider).removeAll();
                  },
            child: const Text('Remove all'),
          ),
        ),
      ],
      const _Header('About'),
      ListTile(
        key: const ValueKey('tour-again'),
        leading: const Icon(Icons.tour_outlined),
        title: const Text('Feature tour'),
        subtitle: const Text('A walk around Sonar, pointing out where things are'),
        onTap: () => startGuidedTour(ref, context),
      ),
      const ListTile(
        leading: Icon(Icons.graphic_eq_rounded),
        title: Text('Sonar'),
        subtitle: Text('Navidrome client · Subsonic API 1.16.1'),
      ),
    ],
  );
}

class _Header extends StatelessWidget {
  const _Header(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(SonarSpacing.gutter, SonarSpacing.section, SonarSpacing.gutter, 4),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium?.copyWith(color: SonarColors.accentDefault)),
  );
}

/// Discover's settings: on or off, how much it may download, and whether it
/// makes room by itself (docs/DISCOVER_PLAN.md).
class _DiscoverTiles extends ConsumerWidget {
  const _DiscoverTiles();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(discoverSettingsProvider);
    final d = ref.watch(discoverProvider);
    void set(DiscoverSettings v) => ref.read(discoverSettingsProvider.notifier).set(v);
    final missing = d?.available == false;
    Widget choose(int value, List<int> options, String Function(int) label, ValueChanged<int> onChanged) =>
        DropdownButton<int>(
          value: value,
          underline: const SizedBox(),
          dropdownColor: SonarColors.surfaceElevated,
          borderRadius: BorderRadius.circular(SonarRadius.art),
          items: [for (final o in options) DropdownMenuItem(value: o, child: Text(label(o)))],
          onChanged: (v) => v == null ? null : onChanged(v),
        );
    return Column(
      children: [
        SwitchListTile(
          secondary: const Icon(Icons.explore_rounded),
          title: const Text('Download songs to try'),
          subtitle: Text(
            missing
                ? 'Your server has no Discover folder yet. Run the server installer again with Get music to add one'
                : 'Songs you don\'t have, by artists like the ones you play, downloaded to a Discover folder '
                      'apart from your library until you keep or remove them (sends the names of artists you play '
                      'to Deezer)',
          ),
          value: s.on && !missing,
          onChanged: missing ? null : (v) => set(s.copyWith(on: v)),
        ),
        if (s.on && !missing) ...[
          ListTile(
            leading: const Icon(Icons.queue_music_rounded),
            title: const Text('Songs at most'),
            trailing: choose(
              s.maxSongs,
              DiscoverSettings.songOptions,
              (n) => '$n',
              (n) => set(s.copyWith(maxSongs: n)),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.sd_storage_outlined),
            title: const Text('Space at most'),
            subtitle: const Text('Whichever limit comes first'),
            trailing: choose(s.maxGb, DiscoverSettings.gbOptions, (n) => '$n GB', (n) => set(s.copyWith(maxGb: n))),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.autorenew_rounded),
            title: const Text('Make room by itself'),
            subtitle: const Text(
              'When Discover is full, remove the oldest songs you haven\'t kept to fit new ones (never songs from '
              'the last day). Off: new songs wait until you keep or remove some',
            ),
            value: s.makeRoom,
            onChanged: (v) => set(s.copyWith(makeRoom: v)),
          ),
        ],
        if (!missing)
          ListTile(
            leading: const Icon(Icons.library_music_outlined),
            title: const Text('Open Discover'),
            subtitle: d == null || d.available != true ? null : Text(discoverCount(d)),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => context.openDiscover(),
          ),
      ],
    );
  }
}

/// "12 songs to try".
String discoverCount(Discover d) => switch (d.songs.length) {
  0 => 'No songs to try yet',
  1 => '1 song to try',
  final n => '$n songs to try',
};

/// Crossfade length, 0 (off) to [crossfadeMax] seconds.
class _CrossfadeTile extends ConsumerStatefulWidget {
  const _CrossfadeTile();

  @override
  ConsumerState<_CrossfadeTile> createState() => _CrossfadeTileState();
}

class _CrossfadeTileState extends ConsumerState<_CrossfadeTile> {
  double? _dragging;

  @override
  Widget build(BuildContext context) {
    final seconds = (_dragging ?? ref.watch(settingsProvider).crossfade.toDouble()).round();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          leading: const Icon(Icons.swap_horiz_rounded),
          title: const Text('Crossfade'),
          subtitle: const Text(
            'Blend the end of a song into the next. Tracks of an album played in order stay gapless',
          ),
          trailing: SizedBox(
            // As wide as a switch, so the value lines up with the toggles.
            width: 52,
            child: Text(
              seconds == 0 ? 'Off' : '$seconds s',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
        Padding(
          // The track starts under the title text and ends under the switches.
          padding: const EdgeInsets.fromLTRB(38, 0, 12, 0),
          child: ArrowsLeaveSlider(
            child: Slider(
              value: seconds.toDouble(),
              max: crossfadeMax.toDouble(),
              divisions: crossfadeMax,
              onChanged: (v) => setState(() => _dragging = v),
              onChangeEnd: (v) {
                ref.read(settingsProvider.notifier).set(crossfade: v.round());
                setState(() => _dragging = null);
              },
            ),
          ),
        ),
      ],
    );
  }
}

class _QualityTile extends StatelessWidget {
  const _QualityTile({required this.icon, required this.title, required this.value, required this.onChanged});
  final IconData icon;
  final String title;
  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: Icon(icon),
    title: Text(title),
    trailing: DropdownButton<int>(
      value: value,
      underline: const SizedBox(),
      dropdownColor: SonarColors.surfaceElevated,
      borderRadius: BorderRadius.circular(SonarRadius.art),
      items: [for (final b in bitrateOptions) DropdownMenuItem(value: b, child: Text(bitrateLabel(b)))],
      onChanged: (v) => v == null ? null : onChanged(v),
    ),
  );
}

/// Now Playing's moving background (widgets/scenes.dart).
class _SceneTile extends ConsumerWidget {
  const _SceneTile();

  static String label(String setting) => switch (setting) {
    sceneOff => "Off: the cover's colors glow softly",
    sceneAuto => 'Changes with each song',
    _ => SceneStyle.values.where((s) => s.name == setting).firstOrNull?.label ?? 'Off',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final setting = ref.watch(sceneSettingProvider);
    return ListTile(
      key: const ValueKey('scene-setting'),
      leading: const Icon(Icons.blur_on_rounded),
      title: const Text('Moving background'),
      subtitle: Text(label(setting)),
      // Opens a list of styles: shown like the other rows that open a choice.
      trailing: const Icon(Icons.arrow_drop_down_rounded, color: SonarColors.textSecondary),
      onTap: () => showModalBottomSheet<void>(
        context: context,
        builder: (sheet) => SafeArea(
          child: RadioGroup<String>(
            groupValue: setting,
            onChanged: (v) {
              if (v != null) ref.read(sceneSettingProvider.notifier).set(v);
              Navigator.of(sheet).pop();
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
                  child: Text(
                    "Behind Now Playing, in the colours of the song's cover. Lyrics show on top.",
                    style: TextStyle(color: SonarColors.textSecondary),
                  ),
                ),
                for (final v in [sceneOff, sceneAuto, for (final s in SceneStyle.values) s.name])
                  RadioListTile<String>(
                    key: ValueKey('scene-$v'),
                    value: v,
                    title: Text(v == sceneOff ? 'Off' : label(v)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
