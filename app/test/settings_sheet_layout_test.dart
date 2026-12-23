import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/l10n/app_localizations.dart';
import 'package:openphon/src/analysis/analysis_settings.dart';
import 'package:openphon/src/ui/analysis/settings_sheet.dart';

import 'analysis_harness.dart';
import 'support/editor_screen.dart';

void main() {
  setUpAll(loadRoboto);

  for (final (window, keyboard, scale, least) in [
    (const Size(320, 568), 260.0, 1.0, 180.0),
    (const Size(320, 568), 260.0, 1.3, 180.0),
    (const Size(360, 780), 300.0, 2.0, 280.0),
    (const Size(780, 360), 200.0, 1.0, 70.0),
    (const Size(568, 320), 180.0, 1.0, 50.0),
  ]) {
    testWidgets('fields stay visible over the keyboard, $window, text $scale', (
      tester,
    ) async {
      setWindowSize(tester, window);
      tester.view.padding = const FakeViewPadding(top: 24);
      tester.view.viewPadding = const FakeViewPadding(top: 24);
      addTearDown(tester.view.reset);
      AnalysisSettings? result;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async => result = await showAnalysisSettings(
                  context,
                  const AnalysisSettings(),
                ),
                child: const Text('abrir'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('abrir'));
      await tester.pumpAndSettle();
      expect(find.text('Restablecer valores'), findsOneWidget);
      final field = find.widgetWithText(TextField, '5');
      await tester.dragUntilVisible(
        field,
        find.byType(SingleChildScrollView).first,
        const Offset(0, -40),
      );
      await tester.showKeyboard(field);
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final fields = tester
          .getSize(find.byType(SingleChildScrollView).first)
          .height;
      expect(fields, greaterThanOrEqualTo(least));
      final apply = tester.getRect(find.text('Aplicar'));
      expect(apply.bottom, lessThan(window.height - keyboard));
      final typed = tester.getRect(field);
      expect(typed.bottom, lessThan(apply.top));
      expect(typed.top, greaterThanOrEqualTo(24));
      await tester.enterText(field, '6');
      await tester.tap(find.text('Aplicar'));
      await tester.pumpAndSettle();
      expect(result!.spectrogramWindowS, closeTo(0.006, 1e-12));
    });
  }

  testWidgets('the fields widen with the text', (tester) async {
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final (window, scale) in [
      (const Size(360, 780), 2.0),
      (const Size(402, 874), 3.1), // the largest of iOS
    ]) {
      setWindowSize(tester, window);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    showAnalysisSettings(context, const AnalysisSettings()),
                child: const Text('abrir'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('abrir'));
      await tester.pumpAndSettle();
      final fields = find.byType(InputDecorator, skipOffstage: false);
      expect(fields, findsNWidgets(11));
      for (final field in fields.evaluate()) {
        final width = field.size!.width;
        expect(width, closeTo(math.min(140 * scale, window.width - 40), 0.1));
        if (scale > 2) continue;
        final name = (field.widget as InputDecorator).decoration.labelText!;
        final label = find.text(name, skipOffstage: false);
        for (final text in tester.renderObjectList<RenderParagraph>(label)) {
          expect(text.didExceedMaxLines, isFalse, reason: name);
        }
      }
      await tester.pumpWidget(const SizedBox());
    }
  });
}
