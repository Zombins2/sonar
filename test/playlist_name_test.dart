// The "New playlist" name dialog: typing a name and closing it, either way,
// with nothing used after it's gone.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/ui/widgets/song_menu.dart';

void main() {
  Future<Future<String?>> ask(WidgetTester tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            ctx = c;
            return const SizedBox();
          },
        ),
      ),
    );
    final name = askPlaylistName(ctx);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '  Road trip ');
    return name;
  }

  testWidgets('Create gives the trimmed name, and closing it uses nothing thrown away', (tester) async {
    final name = await ask(tester);
    await tester.tap(find.text('Create'));
    // Through the closing animation, frame by frame: the field is still there.
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(await name, 'Road trip');
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('Done on the keyboard does the same; Cancel gives nothing', (tester) async {
    var name = await ask(tester);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(await name, 'Road trip');

    name = await ask(tester);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(await name, isNull);
  });
}
