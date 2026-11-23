import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme.dart';

/// The rows of Now Playing on the TV, top to bottom.
enum TvRow { top, seek, controls, tabs }

/// The remote on Now Playing (TV): a fixed grid built around Play, instead
/// of Flutter guessing by position (which wandered into the Up next list
/// and back out somewhere else).
///
/// - It opens on Play, and waking from lean-back comes back to Play.
/// - Left and Right move along a row and stop at its ends.
/// - Up from the buttons is the seek bar (Left and Right there jump
///   [seekStep]), then the top row; Down is the Lyrics / Up next switch.
/// - Right from "Up next" goes into the list; Left, Back, or Up past its
///   top come back out.
///
/// Rows are marked with [TvPlayerNav.row]; screens without the nav (phones,
/// PCs) get their child unchanged.
class TvPlayerNav {
  TvPlayerNav({required this.onSeekBy});

  /// Moves playback by this much (negative: back).
  final void Function(Duration by) onSeekBy;

  static const seekStep = Duration(seconds: 10);

  final _rows = {
    for (final r in TvRow.values)
      r: FocusNode(debugLabel: 'TV row ${r.name}', canRequestFocus: false, skipTraversal: true),
  };
  final _play = FocusNode(debugLabel: 'TV play', canRequestFocus: false, skipTraversal: true);
  final _queue = FocusNode(debugLabel: 'TV queue', canRequestFocus: false, skipTraversal: true);

  /// The seek bar's own stop (the slider itself is out of reach: it would
  /// take Left and Right in steps of 5% of the song).
  final seekBar = FocusNode(debugLabel: 'Seek bar');

  /// Where the highlight last was in each row, to come back to.
  final _last = <TvRow, FocusNode>{};

  void dispose() {
    for (final n in [..._rows.values, _play, _queue, seekBar]) {
      n.dispose();
    }
  }

  static TvPlayerNav? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_NavScope>()?.nav;

  /// Around the whole screen: the arrows go through [_onKey] first.
  Widget scope(Widget child) => _NavScope(
    nav: this,
    child: Focus(canRequestFocus: false, skipTraversal: true, onKeyEvent: _onKey, child: child),
  );

  /// Marks [child] as row [r] (unchanged without the nav).
  static Widget row(BuildContext context, TvRow r, Widget child) {
    final nav = maybeOf(context);
    return nav == null ? child : Focus(focusNode: nav._rows[r], child: child);
  }

  /// Marks the Play button, where the highlight starts.
  static Widget play(BuildContext context, Widget child) {
    final nav = maybeOf(context);
    return nav == null ? child : Focus(focusNode: nav._play, child: child);
  }

  /// Marks the Up next list.
  static Widget queue(BuildContext context, Widget child) {
    final nav = maybeOf(context);
    return nav == null ? child : Focus(focusNode: nav._queue, child: child);
  }

  /// The seek bar as one stop with its own highlight; [slider] can't be
  /// reached by the remote.
  static Widget seek(BuildContext context, Widget slider) {
    final nav = maybeOf(context);
    if (nav == null) return slider;
    return Focus(
      focusNode: nav._rows[TvRow.seek],
      child: Focus(
        focusNode: nav.seekBar,
        child: ListenableBuilder(
          listenable: nav.seekBar,
          builder: (_, child) => Container(
            key: const ValueKey('tv-seek'),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              // The TV's highlight (theme.dart).
              border: Border.all(
                color: nav.seekBar.hasPrimaryFocus ? tvFocusRing.color : const Color(0x00000000),
                width: tvFocusRing.width,
              ),
              color: nav.seekBar.hasPrimaryFocus ? tvFocusColor : null,
            ),
            child: child,
          ),
          child: ExcludeFocus(child: slider),
        ),
      ),
    );
  }

  /// What the remote can reach inside [group], left to right.
  static List<FocusNode> _stops(FocusNode group) {
    final stops = group.traversalDescendants.where((n) => n.context?.mounted ?? false).toList();
    stops.sort((a, b) => a.rect.center.dx.compareTo(b.rect.center.dx));
    return stops;
  }

  /// Puts the highlight on Play; false if there's no Play to go to.
  bool focusPlay() {
    final play = _stops(_play).firstOrNull;
    play?.requestFocus();
    return play != null;
  }

  bool _enter(TvRow r) {
    final stops = _stops(_rows[r]!);
    if (stops.isEmpty) return false;
    final last = _last[r];
    final target = last != null && stops.contains(last)
        ? last
        : r == TvRow.controls
        ? (_stops(_play).firstOrNull ?? stops[stops.length ~/ 2])
        : stops.first;
    target.requestFocus();
    return true;
  }

  /// Steps [by] rows from [from], past any with nothing to reach.
  void _move(TvRow from, int by) {
    for (var i = from.index + by; i >= 0 && i < TvRow.values.length; i += by) {
      if (_enter(TvRow.values[i])) return;
    }
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final key = e.logicalKey;
    final here = FocusManager.instance.primaryFocus;
    if (here == null) return KeyEventResult.ignored;
    final back = key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack;
    if (_queue.hasFocus) {
      if (back || key == LogicalKeyboardKey.arrowLeft) {
        _enter(TvRow.tabs);
        return KeyEventResult.handled;
      }
      final dir = _direction(key);
      if (dir == null) return KeyEventResult.ignored;
      // Off the list's edge (nothing that way, or somewhere outside it): Up
      // from the top comes back to the switch, anything else stays put.
      void offEdge() => dir == TraversalDirection.up ? _enter(TvRow.tabs) : here.requestFocus();
      final moved = FocusTraversalGroup.maybeOf(here.context!)?.inDirection(here, dir) ?? false;
      if (!moved) {
        offEdge();
      } else {
        // Focus lands a moment later; see where it went then.
        scheduleMicrotask(() {
          if (!_queue.hasFocus) offEdge();
        });
      }
      return KeyEventResult.handled;
    }
    final dir = _direction(key);
    if (dir == null) return KeyEventResult.ignored;
    final at = TvRow.values.where((r) => _rows[r]!.hasFocus).firstOrNull;
    if (at == null) {
      // Lost somewhere (nothing highlighted yet): any arrow starts at Play.
      focusPlay();
      return KeyEventResult.handled;
    }
    switch (dir) {
      case TraversalDirection.up || TraversalDirection.down:
        _last[at] = here;
        _move(at, dir == TraversalDirection.up ? -1 : 1);
      case TraversalDirection.left || TraversalDirection.right:
        final step = dir == TraversalDirection.left ? -1 : 1;
        if (at == TvRow.seek) {
          onSeekBy(seekStep * step);
          break;
        }
        final stops = _stops(_rows[at]!);
        final i = stops.indexOf(here) + step;
        if (i >= 0 && i < stops.length) {
          stops[i].requestFocus();
        } else if (at == TvRow.tabs && step > 0) {
          // Right from "Up next": into the list, at its top.
          final list = _queue.traversalDescendants.where((n) => n.context?.mounted ?? false).toList()
            ..sort((a, b) => a.rect.top.compareTo(b.rect.top));
          if (list.isNotEmpty) {
            _last[at] = here;
            list.first.requestFocus();
          }
        }
    }
    return KeyEventResult.handled;
  }

  static TraversalDirection? _direction(LogicalKeyboardKey key) => switch (key) {
    LogicalKeyboardKey.arrowUp => TraversalDirection.up,
    LogicalKeyboardKey.arrowDown => TraversalDirection.down,
    LogicalKeyboardKey.arrowLeft => TraversalDirection.left,
    LogicalKeyboardKey.arrowRight => TraversalDirection.right,
    _ => null,
  };
}

class _NavScope extends InheritedWidget {
  const _NavScope({required this.nav, required super.child});
  final TvPlayerNav nav;

  @override
  bool updateShouldNotify(_NavScope old) => old.nav != nav;
}
