// The lyrics stage over a scene: one line at a time, each scene its own look
// and entrance (widgets/scene_lyrics.dart).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonar/core/theme.dart';
import 'package:sonar/data/subsonic/models.dart';
import 'package:sonar/state/providers.dart';
import 'package:sonar/ui/screens/lyrics_sheet.dart';
import 'package:sonar/ui/widgets/scene_lyrics.dart';
import 'package:sonar/ui/widgets/scenes.dart';

const _lines = [
  LyricLine('First light', Duration(seconds: 2)),
  LyricLine('Second wave', Duration(seconds: 6)),
  LyricLine('', Duration(seconds: 10)),
  LyricLine('Last call', Duration(seconds: 14)),
];
final _palette = ScenePalette.from(const [Color(0xFF5A2A20), Color(0xFF2A4A40), Color(0xFF603818)]);

void main() {
  test('the line playing is the last one started', () {
    expect(SceneLyrics.lineAt(_lines, const Duration(seconds: 1)), -1);
    expect(SceneLyrics.lineAt(_lines, const Duration(seconds: 2)), 0);
    expect(SceneLyrics.lineAt(_lines, const Duration(seconds: 9)), 1);
    expect(SceneLyrics.lineAt(_lines, const Duration(minutes: 3)), 3);
  });

  Future<StreamController<PositionData>> pump(
    WidgetTester tester,
    SceneStyle style, {
    bool synced = true,
    Duration at = const Duration(seconds: 7),
    List<LyricLine> lines = _lines,
  }) async {
    // Broadcast: closing it finishes even when nothing listens any more.
    final position = StreamController<PositionData>.broadcast();
    addTearDown(position.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentLyricsProvider.overrideWith((_) => AsyncData(Lyrics(synced: synced, lines: lines))),
          positionProvider.overrideWith((_) => position.stream),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SceneLyrics(style: style, palette: _palette),
          ),
        ),
      ),
    );
    position.add(PositionData(at, const Duration(minutes: 3)));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    return position;
  }

  TextStyle styleOf(WidgetTester tester, String text) => tester.widget<Text>(find.text(text)).style!;

  testWidgets('one line large, the one before and the next small', (tester) async {
    await pump(tester, SceneStyle.lavaLamp);
    expect(find.text('Second wave'), findsOneWidget);
    expect(find.text('First light'), findsOneWidget);
    expect(find.text('Last call'), findsNothing, reason: 'only the line just after');
    expect(styleOf(tester, 'Second wave').fontSize, greaterThan(styleOf(tester, 'First light').fontSize! * 1.8));
    expect(find.byIcon(Icons.music_note_rounded), findsOneWidget, reason: 'the gap after it, as a note');
  });

  testWidgets('moves on with the song, the new line arriving with its effect', (tester) async {
    final position = await pump(tester, SceneStyle.lavaLamp);
    position.add(const PositionData(Duration(seconds: 15), Duration(minutes: 3)));
    await tester.pump();
    await tester.pump(SceneLyrics.leave + const Duration(milliseconds: 60));
    final scale = tester.widget<ScaleTransition>(
      find.ancestor(of: find.text('Last call'), matching: find.byType(ScaleTransition)).first,
    );
    expect(scale.scale.value, lessThan(0.95), reason: 'still popping in');
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Second wave'), findsNothing);
    expect(
      tester
          .widget<ScaleTransition>(
            find.ancestor(of: find.text('Last call'), matching: find.byType(ScaleTransition)).first,
          )
          .scale
          .value,
      closeTo(1, 0.02),
    );
  });

  testWidgets('each scene has its own look', (tester) async {
    await pump(tester, SceneStyle.lavaLamp);
    final lava = styleOf(tester, 'Second wave');
    await pump(tester, SceneStyle.aurora);
    final aurora = styleOf(tester, 'Second wave');
    await pump(tester, SceneStyle.gradientDrift);
    final drift = styleOf(tester, 'Second wave');
    // Each its own font, and the variable ones at their weight.
    expect(lava.fontFamily, SonarFonts.fredoka, reason: 'round, bubbly');
    expect(aurora.fontFamily, SonarFonts.quicksand, reason: 'light, airy');
    expect(drift.fontFamily, SonarFonts.dmSerif, reason: 'elegant serif');
    expect(lava.fontVariations, [const FontVariation.weight(600)]);
    expect(aurora.letterSpacing, greaterThan(2), reason: 'aurora is spaced wide');
    expect(lava.shadows!.first.color.toARGB32(), isNot(aurora.shadows!.first.color.toARGB32()), reason: 'own glow');
    expect(
      find.ancestor(of: find.text('Second wave'), matching: find.byType(ShaderMask)),
      findsOneWidget,
      reason: 'drift fills the words with the cover colours',
    );
  });

  testWidgets('aurora lines rise out of a blur', (tester) async {
    final position = await pump(tester, SceneStyle.aurora);
    position.add(const PositionData(Duration(seconds: 15), Duration(minutes: 3)));
    await tester.pump();
    await tester.pump(SceneLyrics.leave + const Duration(milliseconds: 80));
    expect(find.ancestor(of: find.text('Last call'), matching: find.byType(ImageFiltered)), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(
      find.ancestor(of: find.text('Last call'), matching: find.byType(ImageFiltered)),
      findsNothing,
      reason: 'sharp once in',
    );
  });

  /// How visible [f] is: every fade above it multiplied (0 when it's gone).
  double shown(WidgetTester tester, Finder f) {
    if (f.evaluate().isEmpty) return 0;
    var o = 1.0;
    for (final fade in tester.widgetList<FadeTransition>(
      find.ancestor(of: f.first, matching: find.byType(FadeTransition)),
    )) {
      o *= fade.opacity.value;
    }
    return o;
  }

  for (final style in SceneStyle.values) {
    testWidgets('${style.name}: the old line is gone before the new one shows', (tester) async {
      final position = await pump(tester, style, at: const Duration(seconds: 3));
      position.add(const PositionData(Duration(seconds: 7), Duration(minutes: 3)));
      await tester.pump();
      // The big line ('First light' to 'Second wave') and the small one under
      // it ('Second wave' to the note).
      for (final was in ['now-0', 'next-0']) {
        expect(shown(tester, find.byKey(ValueKey(was))), greaterThan(0.9), reason: '$was still there at first');
      }
      for (var ms = 0; ms < 1400; ms += 20) {
        for (final (was, now) in [('now-0', 'now-1'), ('next-0', 'next-1')]) {
          final both = [shown(tester, find.byKey(ValueKey(was))), shown(tester, find.byKey(ValueKey(now)))];
          expect(both.reduce((a, b) => a < b ? a : b), lessThan(0.02), reason: '$was and $now overlap at ${ms}ms: $both');
        }
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('now-0')), findsNothing);
      expect(shown(tester, find.byKey(const ValueKey('now-1'))), closeTo(1, 0.01));
      expect(shown(tester, find.byKey(const ValueKey('next-1'))), closeTo(1, 0.01));
    });
  }

  const sung = [
    LyricLine('We come from Trench Town (Trench Town)', Duration(seconds: 2)),
    LyricLine('(Sweet music)', Duration(seconds: 6)),
    LyricLine('Free the people (with music)', Duration(seconds: 10)),
  ];

  testWidgets('the line being sung shows its adlibs under it, smaller; the lines around it hide theirs', (
    tester,
  ) async {
    await pump(tester, SceneStyle.aurora, lines: sung, at: const Duration(seconds: 3));
    final lead = styleOf(tester, 'We come from Trench Town');
    final backing = styleOf(tester, 'Trench Town');
    expect(backing.fontSize, lessThan(lead.fontSize! * 0.6));
    expect(backing.color!.a, lessThan(lead.color!.a));
    expect(
      tester.getTopLeft(find.text('Trench Town')).dy,
      greaterThan(tester.getBottomLeft(find.text('We come from Trench Town')).dy - 1),
    );
    // The next line is all backing vocals, so it shows them.
    expect(find.text('Sweet music'), findsOneWidget);
  });

  testWidgets('a faint line around the one being sung hides its adlibs', (tester) async {
    await pump(tester, SceneStyle.aurora, lines: sung, at: const Duration(seconds: 7));
    expect(find.text('Free the people'), findsOneWidget, reason: 'the next line, faint');
    expect(find.text('with music'), findsNothing);
    expect(find.text('Sweet music'), findsOneWidget);
  });

  testWidgets('untimed lyrics show adlibs under their line too', (tester) async {
    await pump(tester, SceneStyle.aurora, synced: false, lines: sung);
    final lead = styleOf(tester, 'Free the people');
    final backing = styleOf(tester, 'with music');
    expect(backing.fontSize, lessThan(lead.fontSize!));
    expect(find.textContaining('('), findsNothing);
  });

  testWidgets('untimed lyrics scroll as before', (tester) async {
    await pump(tester, SceneStyle.aurora, synced: false);
    expect(find.byType(LyricsPanel), findsOneWidget);
  });
}
