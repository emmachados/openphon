import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/editor_screen.dart';
import 'support/fake_platforms.dart';
import 'support/fake_rust.dart';
import 'support/home_harness.dart';

/// Dialogs on small screens, with large text and with the keyboard open.
void main() {
  final home = HomeHarness();
  setUpAll(loadRoboto);

  const bars = EdgeInsets.symmetric(vertical: 24);

  for (final (window, keyboard, scale) in [
    (const Size(780, 360), 244.0, 1.0),
    (const Size(640, 360), 244.0, 1.0),
    (const Size(320, 568), 284.0, 1.3),
    (const Size(320, 568), 284.0, 2.0),
    (const Size(360, 640), 300.0, 1.3),
    (const Size(360, 640), 300.0, 2.0),
  ]) {
    testWidgets('rename with the keyboard open on $window, text $scale', (
      tester,
    ) async {
      // Enough recordings for the search field.
      for (var i = 0; i < 5; i++) {
        await home.add(tester, 'other $i', created: DateTime(2025));
      }
      await home.add(tester, 'take', wav: silentWav());
      await home.start(
        tester,
        size: window,
        language: 'es',
        textScale: scale,
        padding: bars,
      );
      await home.tileMenu(tester, 'take', 'Cambiar nombre');
      await tester.pumpAndSettle();
      final field = find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(TextField),
      );
      await tester.showKeyboard(field);
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final rename = find.widgetWithText(FilledButton, 'Cambiar nombre');
      final free = Rect.fromLTRB(
        0,
        bars.top,
        window.width,
        window.height - keyboard,
      );
      for (final part in [field, find.text('Cancelar'), rename]) {
        final box = tester.getRect(part);
        expect(free.intersect(box), box, reason: '$part');
      }
      expect(tester.getRect(field).width, greaterThan(150));
      await tester.enterText(field, 'vocal');
      await tester.tap(rename);
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();
      await pumpUntil(tester, () => find.text('vocal').evaluate().isNotEmpty);
      await home.finish(tester);
    });
  }

  testWidgets('rotation keeps the name being typed', (tester) async {
    await home.add(tester, 'take', wav: silentWav());
    await home.start(tester, size: const Size(360, 780), padding: bars);
    await home.tileMenu(tester, 'take', 'Rename');
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'half a na');
    tester.view.physicalSize = const Size(780, 360);
    await tester.pumpAndSettle();
    expect(find.text('half a na'), findsOneWidget);
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tap(find.widgetWithText(FilledButton, 'Rename'));
    await tester.pumpAndSettle();
    await home.finish(tester);
  });

  for (final window in const [Size(640, 360), Size(320, 568)]) {
    /// The text can be scrolled to its end.
    void expectWhole(WidgetTester tester, String start) {
      expect(tester.takeException(), isNull);
      final text = find.textContaining(start);
      final painted = tester.renderObject<RenderParagraph>(
        find.descendant(of: text, matching: find.byType(RichText)),
      );
      expect(painted.size.height, painted.textSize.height);
    }

    testWidgets('long questions scroll on $window at text size 2', (
      tester,
    ) async {
      await home.add(tester, 'take', wav: silentWav());
      final c = longRecording();
      await home.start(
        tester,
        size: window,
        language: 'es',
        textScale: 2,
        padding: bars,
        controller: (_) => c,
      );
      await home.tileMenu(tester, 'take', 'Eliminar');
      await tester.pumpAndSettle();
      expectWhole(tester, 'El archivo de audio');
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('take'));
      await home.frames(tester);
      c.annotation = tiers(1, 1205);
      await tester.tap(find.byType(BackButton));
      await home.frames(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      expectWhole(tester, 'cambios sin guardar');
      await home.finish(tester);
    });
  }
}
