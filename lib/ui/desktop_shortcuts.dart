import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/platform.dart';

enum PlayerShortcut {
  playPause,
  play,
  pause,
  next,
  previous,
  seekForward,
  seekBack,
  volumeUp,
  volumeDown,
  search,
  shuffle,
  repeat,
  close,
}

/// The desktop keys, also listed in Settings.
const playerShortcuts = <SingleActivator, PlayerShortcut>{
  SingleActivator(LogicalKeyboardKey.space): PlayerShortcut.playPause,
  SingleActivator(LogicalKeyboardKey.arrowRight, control: true): PlayerShortcut.next,
  SingleActivator(LogicalKeyboardKey.arrowLeft, control: true): PlayerShortcut.previous,
  SingleActivator(LogicalKeyboardKey.arrowRight, shift: true): PlayerShortcut.seekForward,
  SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true): PlayerShortcut.seekBack,
  SingleActivator(LogicalKeyboardKey.arrowUp, control: true): PlayerShortcut.volumeUp,
  SingleActivator(LogicalKeyboardKey.arrowDown, control: true): PlayerShortcut.volumeDown,
  SingleActivator(LogicalKeyboardKey.keyF, control: true): PlayerShortcut.search,
  SingleActivator(LogicalKeyboardKey.keyL, control: true): PlayerShortcut.search,
  SingleActivator(LogicalKeyboardKey.keyS, control: true): PlayerShortcut.shuffle,
  SingleActivator(LogicalKeyboardKey.keyR, control: true): PlayerShortcut.repeat,
  SingleActivator(LogicalKeyboardKey.escape): PlayerShortcut.close,
};

/// The remote's media keys on the TV. A PC leaves its media keys to the
/// system (Windows' media controls), which would otherwise act twice.
const tvShortcuts = <SingleActivator, PlayerShortcut>{
  SingleActivator(LogicalKeyboardKey.mediaPlayPause): PlayerShortcut.playPause,
  SingleActivator(LogicalKeyboardKey.mediaPlay): PlayerShortcut.play,
  SingleActivator(LogicalKeyboardKey.mediaPause): PlayerShortcut.pause,
  SingleActivator(LogicalKeyboardKey.mediaTrackNext): PlayerShortcut.next,
  SingleActivator(LogicalKeyboardKey.mediaTrackPrevious): PlayerShortcut.previous,
  SingleActivator(LogicalKeyboardKey.mediaFastForward): PlayerShortcut.seekForward,
  SingleActivator(LogicalKeyboardKey.mediaRewind): PlayerShortcut.seekBack,
};

/// Whether [s] should take its key right now. The TV remote's Back arrives
/// as Esc; if nothing takes it, the TV turns it into "go back" (a screen,
/// Now Playing, a dialog or a sheet). So on the TV, Esc's "close" only takes
/// it when there's a side panel to close.
bool shortcutApplies(PlayerShortcut s, {required bool tv, required bool panelOpen}) =>
    !tv || s != PlayerShortcut.close || panelOpen;

/// Labels for the Settings list.
const playerShortcutHelp = [
  ('Space', 'Play / pause'),
  ('Ctrl + → / ←', 'Next / previous song'),
  ('Shift + → / ←', 'Forward / back 10 seconds'),
  ('Ctrl + ↑ / ↓', 'Volume up / down'),
  ('Ctrl + F', 'Search'),
  ('Ctrl + S', 'Shuffle'),
  ('Ctrl + R', 'Repeat'),
  ('Esc', 'Close Now Playing'),
];

class _PlayerIntent extends Intent {
  const _PlayerIntent(this.shortcut);
  final PlayerShortcut shortcut;
}

/// Turns [playerShortcuts] into calls to [onShortcut] anywhere below it,
/// except while a text field has focus (so Space still types a space).
class DesktopShortcuts extends StatelessWidget {
  const DesktopShortcuts({super.key, required this.onShortcut, required this.child, this.applies, this.tv});
  final void Function(PlayerShortcut) onShortcut;
  final Widget child;

  /// Whether a shortcut takes its key right now ([shortcutApplies]); one
  /// that doesn't lets the key go on.
  final bool Function(PlayerShortcut)? applies;

  /// Adds [tvShortcuts] (default: [onTv]).
  final bool? tv;

  @override
  Widget build(BuildContext context) => Shortcuts(
    shortcuts: {
      for (final e in playerShortcuts.entries) e.key: _PlayerIntent(e.value),
      if (tv ?? onTv)
        for (final e in tvShortcuts.entries) e.key: _PlayerIntent(e.value),
    },
    child: Actions(
      actions: {_PlayerIntent: _PlayerAction(onShortcut, applies)},
      // Something below must hold focus for the keys to arrive here.
      child: Focus(autofocus: true, child: child),
    ),
  );
}

class _PlayerAction extends Action<_PlayerIntent> {
  _PlayerAction(this.onShortcut, this.applies);
  final void Function(PlayerShortcut) onShortcut;
  final bool Function(PlayerShortcut)? applies;

  static bool get _typing {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return false;
    return context.widget is EditableText || context.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  // Disabled while typing: the key then goes on to the text field.
  @override
  bool isEnabled(_PlayerIntent intent) => !_typing && (applies?.call(intent.shortcut) ?? true);

  @override
  Object? invoke(_PlayerIntent intent) {
    onShortcut(intent.shortcut);
    return null;
  }
}
