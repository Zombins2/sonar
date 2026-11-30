import 'package:flutter/material.dart';

import '../core/platform.dart';

/// On the TV, a sheet, menu or dialog opens with the highlight on its first
/// choice (top, then left: a dialog's Cancel before its Delete).
///
/// Flutter opens them with nothing highlighted (only a dropdown picks its
/// current choice), so the remote's first arrow had to guess (Up landed on
/// the last item) and OK did nothing. Whatever has already taken the
/// highlight (a dropdown's choice, a text field) stays.
class TvPopupFocus extends StatefulWidget {
  const TvPopupFocus({super.key, required this.child, this.tv});
  final Widget child;

  /// Default: [onTv].
  final bool? tv;

  @override
  State<TvPopupFocus> createState() => _TvPopupFocusState();
}

class _TvPopupFocusState extends State<TvPopupFocus> {
  bool get _on => widget.tv ?? onTv;

  @override
  void initState() {
    super.initState();
    if (_on) FocusManager.instance.addListener(_changed);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;

  /// A popup that just opened has the focus itself, with nothing in it
  /// highlighted yet.
  void _changed() {
    final scope = FocusManager.instance.primaryFocus;
    final ctx = scope?.context;
    if (scope is! FocusScopeNode || ctx == null || !ctx.mounted) return;
    if (ModalRoute.of(ctx) is! PopupRoute) return;
    // Its content is built by now. (A choice the popup makes itself, a text
    // field's or one after its first frame, comes after this one and wins.)
    firstChoice(scope)?.requestFocus();
  }
}

/// What the remote can reach in [scope], top first, then left.
FocusNode? firstChoice(FocusScopeNode scope) {
  final stops = scope.traversalDescendants.where((n) => n.context?.mounted ?? false).toList()
    ..sort((a, b) {
      final top = a.rect.top.compareTo(b.rect.top);
      return top != 0 ? top : a.rect.left.compareTo(b.rect.left);
    });
  return stops.firstOrNull;
}
