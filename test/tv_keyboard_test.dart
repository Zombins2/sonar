// Typing on the TV through Sonar's own keyboard connection (TvKeyboard and
// packages/tv_keyboard_tizen). The native side is stood in for over its
// channel; the message sequences are the ones the SmartThings phone keyboard
// sent on a real TV (2026-11-18): delete everything, then the whole text,
// after every keypress.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/core/tv_keyboard.dart';
import 'package:sonar/data/subsonic/server_finder.dart';
import 'package:sonar/data/subsonic/subsonic_client.dart';
import 'package:sonar/state/providers.dart';
import 'package:sonar/ui/screens/login_screen.dart';

const channel = MethodChannel('sonar/tv_keyboard');

final logins = <(String, String, String)>[];

class _Session extends SessionNotifier {
  @override
  Future<ServerCredentials?> build() async => null;

  @override
  Future<void> login({required String url, required String username, required String password}) async =>
      logins.add((url, username, password));
}

/// What Dart asked the native side, in order.
final calls = <MethodCall>[];

Future<void> pumpLogin(WidgetTester tester) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sessionProvider.overrideWith(_Session.new),
        serverFinderProvider.overrideWithValue(
          ServerFinder(
            ownAddresses: () async => ['192.168.1.60'],
            probe: (host, port) async => host == '192.168.1.40' && port == 4533
                ? const FoundServer(url: 'http://192.168.1.40:4533', kind: 'navidrome')
                : null,
          ),
        ),
      ],
      child: const MaterialApp(home: LoginScreen(tv: true)),
    ),
  );
  await tester.pumpAndSettle();
}

/// The native side sending [method] to Dart.
Future<void> native(WidgetTester tester, String method, [Object? args]) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    channel.name,
    const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
    (_) {},
  );
  await tester.pump();
}

/// The SmartThings keyboard typing [word]: for each letter, delete
/// everything, then the whole text so far.
Future<void> smartThingsTypes(WidgetTester tester, String word) async {
  for (var i = 1; i <= word.length; i++) {
    await native(tester, 'changed', {'text': ''});
    await native(tester, 'changed', {'text': word.substring(0, i)});
  }
}

Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

String typedBox(WidgetTester tester) =>
    tester.widget<Text>(find.descendant(of: find.byKey(const Key('tv-typed')), matching: find.byType(Text))).data!;

void main() {
  setUp(() {
    logins.clear();
    calls.clear();
    TvKeyboard.instance = TvKeyboard();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
  });

  tearDown(() {
    TvKeyboard.instance = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  testWidgets('OK on a row opens the TV keyboard in the right layout, starting empty', (tester) async {
    await pumpLogin(tester);
    await press(tester, LogicalKeyboardKey.enter);
    expect(find.byType(TextField), findsNothing, reason: "typing never goes through Flutter's text box on the TV");
    expect(calls.single.method, 'show');
    expect(calls.single.arguments, {'text': '', 'layout': 'url'});
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await press(tester, LogicalKeyboardKey.arrowDown);
    calls.clear();
    await press(tester, LogicalKeyboardKey.enter);
    expect(calls.first.arguments, {'text': '', 'layout': 'normal'});
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await press(tester, LogicalKeyboardKey.arrowDown);
    calls.clear();
    await press(tester, LogicalKeyboardKey.enter);
    expect(calls.first.arguments, {'text': '', 'layout': 'password'});
  });

  testWidgets("SmartThings typing shows once, and Done keeps it", (tester) async {
    await pumpLogin(tester);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.enter);
    await smartThingsTypes(tester, 'listener');
    expect(typedBox(tester), 'listener|');
    await press(tester, LogicalKeyboardKey.select);
    expect(find.byType(TvTextEntry), findsNothing);
    expect(find.widgetWithText(TvFieldRow, 'listener'), findsOneWidget);
    expect(calls.last.method, 'hide', reason: 'the TV keyboard is closed');
  });

  testWidgets('a password shows as dots while it is typed', (tester) async {
    await pumpLogin(tester);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.enter);
    await smartThingsTypes(tester, 'secret');
    expect(find.textContaining('secret'), findsNothing);
    expect(typedBox(tester), '••••••|');
    await press(tester, LogicalKeyboardKey.select);
    expect(find.text('••••••'), findsOneWidget);
  });

  testWidgets('the keyboard closing by itself keeps what was typed', (tester) async {
    await pumpLogin(tester);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.enter);
    await native(tester, 'panel', 'show');
    await smartThingsTypes(tester, 'zom');
    await native(tester, 'panel', 'hide');
    await tester.pumpAndSettle();
    expect(find.byType(TvTextEntry), findsNothing);
    expect(find.widgetWithText(TvFieldRow, 'zom'), findsOneWidget);
  });

  testWidgets('Back keeps the old value and closes the keyboard', (tester) async {
    await pumpLogin(tester);
    await press(tester, LogicalKeyboardKey.enter);
    await smartThingsTypes(tester, 'http://10.0.0.9:4533');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TvFieldRow, 'http://192.168.1.40:4533'), findsOneWidget);
    expect(calls.last.method, 'hide');
  });

  testWidgets('Done with nothing typed keeps the old value', (tester) async {
    await pumpLogin(tester);
    await press(tester, LogicalKeyboardKey.enter);
    await press(tester, LogicalKeyboardKey.select);
    expect(find.widgetWithText(TvFieldRow, 'http://192.168.1.40:4533'), findsOneWidget);
  });

  testWidgets('signing in with SmartThings typing uses the text exactly as typed', (tester) async {
    await pumpLogin(tester);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.enter);
    await smartThingsTypes(tester, 'listener');
    await press(tester, LogicalKeyboardKey.select);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.enter);
    await smartThingsTypes(tester, 'secret');
    await press(tester, LogicalKeyboardKey.select);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.enter);
    expect(logins, [('http://192.168.1.40:4533', 'listener', 'secret')]);
  });
}
