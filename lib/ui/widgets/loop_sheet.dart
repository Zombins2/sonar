import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../connect/connect_client.dart';
import '../../connect/loops.dart';
import '../../core/theme.dart';
import '../../data/subsonic/models.dart';
import '../../state/providers.dart';

/// Picks a video or GIF on this device; tests swap in their own.
Future<File?> Function() pickLoopFile = () async {
  final picked = await FilePicker.pickFile(
    type: FileType.custom,
    allowedExtensions: const ['mp4', 'mov', 'm4v', 'webm', 'mkv', 'avi', 'gif'],
  );
  final path = picked?.path;
  return path == null ? null : File(path);
};

/// Add a loop for [song], its album, its artist or any song, or remove the
/// one that plays for it now. Loops live on Sonar Connect, so every device
/// (the TV too) shows them.
Future<void> showLoopSheet(BuildContext context, Song song) {
  // Outlives the sheet: the upload carries on after it closes.
  final container = ProviderScope.containerOf(context, listen: false);
  final messenger = ScaffoldMessenger.of(context);
  void snack(String m, {Duration duration = const Duration(seconds: 3)}) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(m), duration: duration));

  Future<void> add(LoopKind kind, String target) async {
    final file = await pickLoopFile();
    if (file == null) return;
    snack('Adding the loop. The server is converting it…', duration: const Duration(minutes: 5));
    try {
      await container.read(loopsProvider.notifier).add(kind, target, file);
      snack('Loop added');
    } on ConnectUnavailable catch (e) {
      snack(e.message);
    }
  }

  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    builder: (sheet) => Consumer(
      builder: (sheet, ref, _) {
        final loops = ref.watch(loopsProvider).valueOrNull ?? const [];
        final now = loopFor(loops, songId: song.id, albumId: song.albumId, artistId: song.artistId);
        void close() => Navigator.of(sheet).pop();
        Widget addTile(LoopKind kind, String target, String subtitle) => ListTile(
          key: ValueKey('loop-add-${kind.name}'),
          leading: const Icon(Icons.add_rounded, color: SonarColors.textPrimary),
          title: Text('Add for ${kind.label.toLowerCase()}'),
          subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
          contentPadding: const EdgeInsets.symmetric(horizontal: 24),
          onTap: () {
            close();
            add(kind, target);
          },
        );

        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(24, 0, 24, 4),
                  child: Text(
                    'Loop video',
                    style: TextStyle(fontFamily: SonarFonts.family, fontSize: 20, fontWeight: FontWeight.w700),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(24, 0, 24, 12),
                  child: Text(
                    'A short video or GIF that plays behind Now Playing, on every device. '
                    'The server keeps up to 30 seconds of it, without sound.',
                    style: TextStyle(color: SonarColors.textSecondary),
                  ),
                ),
                addTile(LoopKind.song, song.id, song.title),
                if (song.albumId != null) addTile(LoopKind.album, song.albumId!, song.album),
                if (song.artistId != null) addTile(LoopKind.artist, song.artistId!, song.artist),
                addTile(LoopKind.pool, '', 'Plays where nothing more particular has one'),
                if (now != null)
                  ListTile(
                    key: const ValueKey('loop-remove'),
                    leading: const Icon(Icons.delete_outline_rounded, color: SonarColors.textPrimary),
                    title: const Text('Remove the loop playing for it'),
                    subtitle: Text('Added for ${now.kind.label.toLowerCase()}'),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                    onTap: () async {
                      close();
                      try {
                        await container.read(loopsProvider.notifier).remove(now.id);
                        snack('Loop removed');
                      } on ConnectUnavailable catch (e) {
                        snack(e.message);
                      }
                    },
                  ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        );
      },
    ),
  );
}
