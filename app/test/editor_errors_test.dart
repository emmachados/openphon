import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/l10n/app_localizations.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/ui/analysis/analysis_view.dart';

import 'analysis_harness.dart';

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> pump(WidgetTester tester, TestController c, String language) {
    setWindowSize(tester, const Size(1200, 900));
    return tester.pumpWidget(
      MaterialApp(
        locale: Locale(language),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: AnalysisView(
            recording: testRecording,
            db: db,
            prefs: MemoryPrefs(),
            controllerFactory: (_) => c,
          ),
        ),
      ),
    );
  }

  testWidgets('a failed analysis is named as on the screen', (tester) async {
    final c = TestController(
      trackLoader: FakeTrackLoader()..pitchError = StateError('sin tramas'),
    );
    await pump(tester, c, 'es');
    await tester.pump();
    expect(find.text('Error en el análisis: F0: sin tramas'), findsOneWidget);
  });

  testWidgets('saving without a TextGrid is explained in Spanish', (
    tester,
  ) async {
    final c = TestController(trackLoader: FakeTrackLoader());
    await pump(tester, c, 'es');
    await tester.pump();
    c.newAnnotation();
    await tester.pump();
    c.annotationPath = null;
    final state = tester.state<AnalysisViewState>(find.byType(AnalysisView));
    expect(await state.prepareLibraryExport(), isFalse);
    await tester.pump();
    expect(
      find.text('Error al guardar: no hay ningún TextGrid'),
      findsOneWidget,
    );
  });

  test('an import before opening gives a reason', () async {
    final c = AnalysisController(testRecording);
    expect(
      await c.importTextGrid('x.TextGrid'),
      AnnotationProblem.recordingNotOpen,
    );
  });
}
