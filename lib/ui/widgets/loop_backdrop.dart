import 'dart:async';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

/// Makes the player for a loop; tests swap in their own.
VideoPlayerController Function(Uri url) loopPlayerFor = (url) =>
    VideoPlayerController.networkUrl(url, videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true));

/// A loop (a short video from Sonar Connect, lib/connect/loops.dart) behind
/// [child]: muted, repeating, filling the screen under a light dark wash so
/// text stays readable. Until it's ready, or if it can't play, [fallback]
/// draws the usual background instead.
class LoopBackdrop extends StatefulWidget {
  const LoopBackdrop({super.key, required this.url, required this.fallback, required this.child});
  final Uri url;
  final Widget Function(Widget child) fallback;
  final Widget child;

  @override
  State<LoopBackdrop> createState() => _LoopBackdropState();
}

/// The same loop, ignoring the session in its address (it changes when
/// Connect reconnects; the loop playing needn't start over).
bool sameLoop(Uri a, Uri b) => a.replace(query: '') == b.replace(query: '');

class _LoopBackdropState extends State<LoopBackdrop> {
  VideoPlayerController? _player;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _open(widget.url);
  }

  @override
  void didUpdateWidget(LoopBackdrop old) {
    super.didUpdateWidget(old);
    if (!sameLoop(old.url, widget.url)) _open(widget.url);
  }

  Future<void> _open(Uri url) async {
    final old = _player;
    final player = loopPlayerFor(url);
    _player = player;
    // Called from initState / didUpdateWidget, so a rebuild follows anyway.
    _ready = false;
    // The old one closes on its own time; the new one needn't wait for it.
    if (old != null) unawaited(old.dispose());
    try {
      await player.initialize();
      await player.setLooping(true);
      await player.setVolume(0);
      await player.play();
      if (mounted && _player == player) setState(() => _ready = true);
    } catch (_) {
      // Can't play here (offline, or no video support): keep the fallback.
    }
  }

  @override
  void dispose() {
    _player?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = _player;
    if (!_ready || player == null) return widget.fallback(widget.child);
    final size = player.value.size;
    return Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: Colors.black),
        ClipRect(
          child: FittedBox(
            fit: BoxFit.cover,
            child: SizedBox(
              key: const ValueKey('loop-video'),
              width: size.width <= 0 ? 16 : size.width,
              height: size.height <= 0 ? 9 : size.height,
              child: VideoPlayer(player),
            ),
          ),
        ),
        const ColoredBox(color: Color(0x4D000000)),
        widget.child,
      ],
    );
  }
}
