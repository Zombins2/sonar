// The TV's sign-in, driven the way a remote drives it: arrows, OK (Enter),
// the TV keyboard's Done, and Back. Found on a real TV (2026-11-18): in the
// normal form the remote couldn't leave the first text box (the arrows move
// its cursor), and the keyboard kept reopening on it, doubling what it held.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/data/subsonic/server_finder.dart';
import 'package:sonar/data/subsonic/subsonic_client.dart';
import 'package:sonar/state/providers.dart';
import 'package:sonar/ui/screens/login_screen.dart';

final logins = <(String, String, String)>[];

class _Session extends SessionNotifier {
  @override
  Future<ServerCredentials?> build() async => null;

  @override
  Future<void> login({required String url, required String username, required String password}) async =>
      logins.add((url, username, password));
}

/// What the look around the network finds (none unless a test says).
var onNetwork = <FoundServer>[];
var looks = 0;

Future<void> pumpLogin(WidgetTester tester, {bool tv = true}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sessionProvider.overrideWith(_Session.new),
        serverFinderProvider.overrideWithValue(
          ServerFinder(
            ownAddresses: () async {
              looks++;
              return ['192.168.1.60'];
            },
            probe: (host, port) async => onNetwork.where((s) => s.url == 'http://$host:$port').firstOrNull,
          ),
        ),
      ],
      child: MaterialApp(home: LoginScreen(tv: tv)),
    ),
  );
  await tester.pumpAndSettle();
}

/// Which sign-in row the remote is on (null: none, or something else).
Key? focusedRow() => FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<TvFieldRow>()?.key;

bool loginFocused() =>
    FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<FilledButton>() != null;

Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

/// OK on the focused row, type [value], Done.
Future<void> typeHere(WidgetTester tester, String value) async {
  await press(tester, LogicalKeyboardKey.enter);
  expect(find.byType(TvTextEntry), findsOneWidget);
  await tester.enterText(find.byType(TextField), value);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await tester.pumpAndSettle();
  expect(find.byType(TvTextEntry), findsNothing, reason: 'Done goes back to the form');
}

void main() {
  setUp(() {
    logins.clear();
    // The usual home: one server, found and filled in.
    onNetwork = [const FoundServer(url: 'http://192.168.1.40:4533', kind: 'navidrome', version: '0.64.2')];
    looks = 0;
  });

  testWidgets('one server on the network fills in the server row', (tester) async {
    onNetwork = [const FoundServer(url: 'http://192.168.1.40:4533', kind: 'navidrome', version: '0.64.2')];
    await pumpLogin(tester);
    expect(find.text('http://192.168.1.40:4533'), findsOneWidget);
    expect(find.textContaining('Found on this network: navidrome 0.64.2'), findsOneWidget);
    expect(focusedRow(), const Key('tv-server'), reason: 'still starts on the server row');
  });

  testWidgets('several servers are listed to pick from, and picking one fills it in', (tester) async {
    onNetwork = [
      const FoundServer(url: 'http://192.168.1.10:4040', kind: 'subsonic'),
      const FoundServer(url: 'http://192.168.1.40:4533', kind: 'navidrome'),
    ];
    await pumpLogin(tester);
    expect(find.text('http://192.168.1.20:4533'), findsOneWidget, reason: 'server row still empty');
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.enter);
    expect(find.widgetWithText(TvFieldRow, 'http://192.168.1.40:4533'), findsOneWidget);
  });

  testWidgets('nothing found says so, and Look again looks again', (tester) async {
    onNetwork = [];
    await pumpLogin(tester);
    expect(find.text('http://192.168.1.20:4533'), findsOneWidget, reason: 'server row left empty to type');
    expect(find.textContaining('No music server answered'), findsOneWidget);
    expect(looks, 1);
    await tester.tap(find.byKey(const Key('tv-find-again')));
    await tester.pumpAndSettle();
    expect(looks, 2);
  });

  testWidgets('phones and PCs never look around the network', (tester) async {
    await pumpLogin(tester, tv: false);
    expect(looks, 0, reason: 'phones and PCs never look around the network');
  });

  testWidgets('the remote starts on Server and moves down the rows to Log in', (tester) async {
    await pumpLogin(tester);
    expect(find.byType(TextField), findsNothing, reason: 'no text box on the form itself');
    expect(focusedRow(), const Key('tv-server'));
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusedRow(), const Key('tv-username'));
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusedRow(), const Key('tv-password'));
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(loginFocused(), isTrue);
    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(focusedRow(), const Key('tv-password'));
  });

  testWidgets('OK types a field on its own screen; Done brings it back to the same row', (tester) async {
    await pumpLogin(tester);
    await typeHere(tester, 'http://192.168.1.50:4533');
    expect(find.text('http://192.168.1.50:4533'), findsOneWidget);
    expect(focusedRow(), const Key('tv-server'), reason: 'the remote is back where it was');
  });

  testWidgets('typing again starts from an empty box, and Back keeps what was there', (tester) async {
    await pumpLogin(tester);
    await typeHere(tester, 'http://192.168.1.50:4533');
    await press(tester, LogicalKeyboardKey.enter);
    final box = tester.widget<TextField>(find.byType(TextField));
    expect(box.controller!.text, isEmpty, reason: 'the TV keyboard is never handed old text');
    expect(find.textContaining('Now: http://192.168.1.50:4533'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(TvTextEntry), findsNothing);
    expect(find.text('http://192.168.1.50:4533'), findsOneWidget);
  });

  testWidgets('the password shows as dots and is typed hidden', (tester) async {
    await pumpLogin(tester);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.enter);
    expect(tester.widget<TextField>(find.byType(TextField)).obscureText, isTrue);
    await tester.enterText(find.byType(TextField), 'secret');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('secret'), findsNothing);
    expect(find.text('••••••'), findsOneWidget);
  });

  testWidgets('Log in signs in with what was typed', (tester) async {
    await pumpLogin(tester);
    await typeHere(tester, 'http://192.168.1.50:4533');
    await press(tester, LogicalKeyboardKey.arrowDown);
    await typeHere(tester, 'listener');
    await press(tester, LogicalKeyboardKey.arrowDown);
    await typeHere(tester, 'secret');
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(loginFocused(), isTrue);
    await press(tester, LogicalKeyboardKey.enter);
    expect(logins, [('http://192.168.1.50:4533', 'listener', 'secret')]);
  });

  testWidgets('phones and PCs keep the normal form', (tester) async {
    await pumpLogin(tester, tv: false);
    expect(find.byType(TextField), findsNWidgets(3));
    expect(find.byType(TvFieldRow), findsNothing);
  });
}
