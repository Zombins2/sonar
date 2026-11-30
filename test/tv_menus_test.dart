// Menus, sheets and dialogs with the TV remote (ui/tv_popup_focus.dart).
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/core/platform.dart';
import 'package:sonar/ui/tv_popup_focus.dart';
import 'package:sonar/ui/widgets/media_tiles.dart';

import 'tv_remote_test.dart' show back;
import 'visual/harness.dart';

FocusNode? get _focus => FocusManager.instance.primaryFocus;

/// Whether the highlighted control shows [text]. (A whole popup with focus
/// and nothing in it highlighted shows every item, and counts for none.)
bool on(String text) {
  final ctx = _focus?.context;
  return ctx != null &&
      _focus is! FocusScopeNode &&
      find.descendant(of: find.byElementPredicate((e) => e == ctx), matching: find.text(text)).evaluate().isNotEmpty;
}

Future<void> key(WidgetTester tester, LogicalKeyboardKey k, {int times = 1}) async {
  for (var i = 0; i < times; i++) {
    await tester.sendKeyEvent(k);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  group('in the app', () {
    testWidgets("a song's menu opens on its first choice; Back closes it, back where it was", (tester) async {
      debugTvOverride = true;
      addTearDown(() => debugTvOverride = null);
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final h = await pumpSonar(tester, size: const Size(1920, 1080), devicePixelRatio: 1.6, padding: FakeViewPadding.zero);
      h.router.go('/home');
      await h.settle(4);
      await tester.tap(find.text('Low Tide Letters').first);
      await h.settle(4);
      final at = h.router.state.matchedLocation;
      final more = find.descendant(of: find.byType(SongTile).first, matching: find.byIcon(Icons.more_vert_rounded));
      Focus.of(tester.element(more)).requestFocus();
      await tester.pump(); // Focus lands a moment later.
      await key(tester, LogicalKeyboardKey.enter);
      await h.settle(2);
      expect(on('Play next'), isTrue, reason: 'the highlight is in the menu, on its first choice');
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(on('Add to queue'), isTrue);
      await key(tester, LogicalKeyboardKey.arrowUp, times: 3);
      expect(on('Play next'), isTrue, reason: 'Up stops at the top, inside the menu');
      await back(tester);
      expect(find.text('Play next'), findsNothing, reason: 'Back closes the menu');
      expect(h.router.state.matchedLocation, at, reason: '...and only the menu');
      expect(_focus?.context?.widget, isA<Focus>());
      expect(
        find.descendant(of: find.byElementPredicate((e) => e == _focus?.context), matching: find.byIcon(Icons.more_vert_rounded)),
        findsOneWidget,
        reason: 'the highlight is back on the button that opened it',
      );
      await h.close();
      debugDefaultTargetPlatformOverride = null;
    });
  });

  group('anywhere', () {
    Future<void> pump(WidgetTester tester, {required bool tv, required void Function(BuildContext) open}) async {
      await tester.pumpWidget(
        MaterialApp(
          builder: (_, child) => TvPopupFocus(tv: tv, child: child!),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(onPressed: () => open(context), child: const Text('open')),
            ),
          ),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab); // The remote: keys, not touch.
      Focus.of(tester.element(find.text('open'))).requestFocus();
      await tester.pump();
      await key(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
    }

    void dialog(BuildContext context) => showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Delete playlist?'),
        actions: [
          TextButton(onPressed: () {}, child: const Text('Cancel')),
          TextButton(onPressed: () {}, child: const Text('Delete')),
        ],
      ),
    );

    void sheet(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      builder: (_) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const ListTile(title: Text('Heading')), // Not a choice: nothing to press.
          ListTile(title: const Text('First'), onTap: () {}),
          ListTile(title: const Text('Second'), onTap: () {}),
        ],
      ),
    );

    testWidgets('a sheet opens on its first choice', (tester) async {
      await pump(tester, tv: true, open: sheet);
      expect(on('First'), isTrue);
    });

    testWidgets('a dialog opens on its first button (Cancel, not Delete)', (tester) async {
      await pump(tester, tv: true, open: dialog);
      expect(on('Cancel'), isTrue);
    });

    testWidgets('a popup menu opens on its first choice', (tester) async {
      await pump(
        tester,
        tv: true,
        open: (context) => showMenu<int>(
          context: context,
          position: const RelativeRect.fromLTRB(10, 10, 10, 10),
          items: const [PopupMenuItem(value: 1, child: Text('Newest')), PopupMenuItem(value: 2, child: Text('A–Z'))],
        ),
      );
      expect(on('Newest'), isTrue);
    });

    testWidgets("a dropdown keeps Flutter's own choice: what's picked now", (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          builder: (_, child) => TvPopupFocus(tv: true, child: child!),
          home: Scaffold(
            body: DropdownButton<int>(
              value: 3,
              onChanged: (_) {},
              items: const [
                DropdownMenuItem(value: 1, child: Text('One')),
                DropdownMenuItem(value: 2, child: Text('Two')),
                DropdownMenuItem(value: 3, child: Text('Three')),
              ],
            ),
          ),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.tap(find.text('Three'));
      await tester.pumpAndSettle();
      expect(on('Three'), isTrue);
    });

    testWidgets('a text field that takes the highlight as it opens keeps it (New playlist)', (tester) async {
      await pump(
        tester,
        tv: true,
        open: (context) => showDialog<void>(
          context: context,
          builder: (_) => AlertDialog(
            title: const Text('New playlist'),
            content: const TextField(autofocus: true),
            actions: [TextButton(onPressed: () {}, child: const Text('Cancel'))],
          ),
        ),
      );
      expect(_focus?.context?.findAncestorWidgetOfExactType<TextField>(), isNotNull);
    });

    testWidgets('a choice the popup makes itself, after its first frame, stays', (tester) async {
      await pump(
        tester,
        tv: true,
        open: (context) => showModalBottomSheet<void>(
          context: context,
          builder: (_) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(title: const Text('First'), onTap: () {}),
              const _FocusAfterFirstFrame(child: Text('Picked')),
            ],
          ),
        ),
      );
      expect(on('Picked'), isTrue);
    });

    testWidgets('a whole page is left to itself (only popups)', (tester) async {
      await pump(
        tester,
        tv: true,
        open: (context) => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(body: TextButton(onPressed: () {}, child: const Text('On the page'))),
          ),
        ),
      );
      expect(on('On the page'), isFalse);
    });

    testWidgets('on a PC, a sheet is left as Flutter opens it', (tester) async {
      await pump(tester, tv: false, open: sheet);
      expect(on('First'), isFalse);
      expect(on('Second'), isFalse);
    });
  });
}

/// A button that takes the highlight itself, just after its first frame.
class _FocusAfterFirstFrame extends StatefulWidget {
  const _FocusAfterFirstFrame({required this.child});
  final Widget child;

  @override
  State<_FocusAfterFirstFrame> createState() => _FocusAfterFirstFrameState();
}

class _FocusAfterFirstFrameState extends State<_FocusAfterFirstFrame> {
  final _node = FocusNode();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _node.requestFocus());
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextButton(focusNode: _node, onPressed: () {}, child: widget.child);
}
