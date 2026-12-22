import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../shell/window_frame.dart';

/// Lean-back on big screens (the TV, a PC monitor): while [active] (music
/// playing) and nothing is pressed or moved for [idle], [builder] gets
/// `lean: true` and the screen shows only the music: big cover, title,
/// lyrics. Any key, mouse move or touch brings the controls back.
///
/// The key that wakes the screen does only that, so an arrow or OK can't
/// press a control that wasn't visible: while lean, focus rests on this
/// widget, which takes that key, and then goes back where it was. Back and
/// the media keys still act straight away.
class LeanBack extends StatefulWidget {
  const LeanBack({super.key, required this.active, required this.builder, this.idle = leanBackIdle, this.onWake});
  final bool active;
  final Widget Function(BuildContext context, bool lean) builder;
  final Duration idle;

  /// Puts focus somewhere on waking by a key (the TV: Play), true if it did.
  /// Without it, or if it didn't, focus goes back where it was.
  final bool Function()? onWake;

  @override
  State<LeanBack> createState() => _LeanBackState();
}

/// How long with nothing pressed before the controls fade.
const leanBackIdle = Duration(seconds: 8);

/// Keys that act even while lean: they don't need to see a control.
final _actStraightAway = <LogicalKeyboardKey>{
  LogicalKeyboardKey.escape,
  LogicalKeyboardKey.goBack,
  LogicalKeyboardKey.browserBack,
  LogicalKeyboardKey.mediaPlayPause,
  LogicalKeyboardKey.mediaPlay,
  LogicalKeyboardKey.mediaPause,
  LogicalKeyboardKey.mediaTrackNext,
  LogicalKeyboardKey.mediaTrackPrevious,
  LogicalKeyboardKey.mediaFastForward,
  LogicalKeyboardKey.mediaRewind,
  LogicalKeyboardKey.mediaStop,
};

class _LeanBackState extends State<LeanBack> {
  bool _lean = false;
  Timer? _timer;

  /// Holds focus while lean; [_before] is where it was.
  final _holder = FocusNode(debugLabel: 'Lean back');
  FocusNode? _before;

  @override
  void initState() {
    super.initState();
    _restart();
  }

  @override
  void didUpdateWidget(LeanBack old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active || old.idle != widget.idle) {
      if (!widget.active) _setLean(false);
      _restart();
    }
  }

  @override
  void dispose() {
    // Closed while lean (Esc): not during the build that removes this.
    if (_lean) WidgetsBinding.instance.addPostFrameCallback((_) => windowButtonsFaded.value = false);
    _timer?.cancel();
    _holder.dispose();
    super.dispose();
  }

  /// Only while this screen is on top (not under a menu or sheet).
  bool get _onTop => mounted && (ModalRoute.of(context)?.isCurrent ?? true);

  void _restart() {
    _timer?.cancel();
    if (!widget.active) return;
    _timer = Timer(widget.idle, () {
      if (_onTop) _setLean(true);
    });
  }

  void _setLean(bool lean) {
    if (lean == _lean || !mounted) return;
    if (lean) {
      _before = FocusManager.instance.primaryFocus;
      _holder.requestFocus();
    } else if (_holder.hasPrimaryFocus) {
      final before = _before;
      if (widget.onWake?.call() ?? false) {
        // onWake chose where.
      } else if (before != null && before.context != null && before.canRequestFocus) {
        before.requestFocus();
      } else {
        _holder.unfocus();
      }
    }
    _before = lean ? _before : null;
    setState(() => _lean = lean);
    windowButtonsFaded.value = lean;
  }

  void _wake() {
    _setLean(false);
    _restart();
  }

  /// Keys reach here from whatever has focus inside the screen (and while
  /// lean, from [_holder] itself).
  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (!_lean) {
      _restart();
      return KeyEventResult.ignored;
    }
    if (_actStraightAway.contains(e.logicalKey)) return KeyEventResult.ignored;
    if (e is KeyDownEvent) _wake();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _holder,
    onKeyEvent: _onKey,
    child: MouseRegion(
      cursor: _lean ? SystemMouseCursors.none : MouseCursor.defer,
      onHover: (_) => _wake(),
      child: Listener(
        onPointerDown: (_) => _wake(),
        onPointerSignal: (_) => _wake(),
        behavior: HitTestBehavior.translucent,
        child: widget.builder(context, _lean),
      ),
    ),
  );
}

/// How long the controls take to fade and fold away (and come back).
const leanBackFade = Duration(milliseconds: 600);

/// [child] folding away to nothing while [open] is false: it fades and its
/// height shrinks, but stays in the tree, so whatever had focus in it still
/// has it when it comes back.
class FoldAway extends StatelessWidget {
  const FoldAway({super.key, required this.open, required this.child, this.alignment = Alignment.topCenter});
  final bool open;
  final Widget child;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: !open,
    child: TweenAnimationBuilder<double>(
      tween: Tween(end: open ? 1 : 0),
      duration: leanBackFade,
      curve: Curves.easeInOutCubic,
      child: child,
      builder: (_, t, child) => ClipRect(
        child: Align(
          alignment: alignment,
          heightFactor: t,
          child: Opacity(opacity: t, child: child),
        ),
      ),
    ),
  );
}
