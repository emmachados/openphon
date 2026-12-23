import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/l10n/app_localizations.dart';
import 'package:openphon/l10n/app_localizations_es.dart';
import 'package:openphon/main.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/analysis/analysis_settings.dart';
import 'package:openphon/src/data/app_prefs.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/rust/api/core.dart' show QualityData;
import 'package:openphon/src/ui/analysis/analysis_view.dart';
import 'package:openphon/src/ui/analysis/settings_sheet.dart';
import 'package:openphon/src/ui/numbers.dart';
import 'package:openphon/src/ui/tile_meta.dart';
import 'package:record_platform_interface/record_platform_interface.dart';

import 'analysis_harness.dart';
import 'support/fake_platforms.dart';

Map<String, dynamic> _texts(String language) =>
    jsonDecode(File('lib/l10n/app_$language.arb').readAsStringSync())
        as Map<String, dynamic>;

Widget _spanish(Widget body) => MaterialApp(
  locale: const Locale('es'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  // The test font is about twice as wide as a real one.
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(
      context,
    ).copyWith(textScaler: const TextScaler.linear(0.55)),
    child: child!,
  ),
  home: Scaffold(body: body),
);

void main() {
  test('both languages have the same texts and placeholders', () {
    final en = _texts('en');
    final es = _texts('es');
    Set<String> keys(Map<String, dynamic> m) => {
      for (final k in m.keys)
        if (!k.startsWith('@')) k,
    };
    expect(keys(es), keys(en));
    Set<String> names(String text) => {
      for (final m in RegExp(r'\{(\w+)[,}]').allMatches(text)) m[1]!,
    };
    for (final k in keys(en)) {
      expect(names(es[k] as String), names(en[k] as String), reason: k);
    }
  });

  test('Spanish shows numbers with a comma', () {
    final l = AppLocalizationsEs();
    expect(l.number(193.62, 1), '193,6');
    expect(formatSampleRate(44100, l), '44,1 kHz');
    expect(formatBytes(12400000, l), '12,4 MB');
    expect(
      formatQuality(
        const QualityData(peakDbfs: 0, clippedPct: 1.23, estSnrDb: 34),
        l,
      ),
      ['1,2 % de saturación', 'SNR ~34 dB'],
    );
    expect(l.restoreDone(1), startsWith('1 grabación restaurada.'));
    expect(l.restoreDone(3), startsWith('3 grabaciones restauradas.'));
  });

  testWidgets('the editor fits a phone in Spanish in every tab', (
    tester,
  ) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final c = TestController(
      trackLoader: FakeTrackLoader(
        f0: candidates(times: frameTimes(3), f0: [200, 200, 200]),
      ),
    );
    for (final size in const [
      Size(360, 740),
      Size(914, 380),
      Size(1280, 800),
    ]) {
      setWindowSize(tester, size);
      await tester.pumpWidget(
        _spanish(
          AnalysisView(
            recording: testRecording,
            db: db,
            prefs: MemoryPrefs(),
            controllerFactory: (_) => c,
          ),
        ),
      );
      await tester.pump();
      if (c.annotation == null) c.newAnnotation();
      c
        ..setCursor(0.01, freqHz: 1500)
        ..setSelection(const TimeSelection(0.1, 0.4));
      await tester.pump();
      expect(find.text('Cursor 0,010 s; 1500 Hz'), findsOneWidget);
      expect(find.text('F0 200,0 Hz'), findsOneWidget);
      expect(find.text('Selección 0,300 s'), findsOneWidget);
      for (final tab in ['Ver', 'Anotar', 'F0', 'Medir']) {
        await openTab(tester, tab);
        expect(tester.takeException(), isNull, reason: '$tab at $size');
      }
    }
  });

  testWidgets('settings are read and written with a comma', (tester) async {
    setWindowSize(tester, const Size(411, 914));
    AnalysisSettings? result;
    await tester.pumpWidget(
      _spanish(
        Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await showAnalysisSettings(
              context,
              const AnalysisSettings(spectrogramWindowS: 0.0055),
            ),
            child: const Text('abrir'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, '5,5'), '6,5');
    await tester.tap(find.text('Aplicar'));
    await tester.pumpAndSettle();
    expect(result!.spectrogramWindowS, closeTo(0.0065, 1e-12));
  });

  testWidgets('the chosen language is applied and stored', (tester) async {
    final previous = RecordPlatform.instance;
    final recorder = FakeRecorder();
    RecordPlatform.instance = recorder;
    addTearDown(() {
      RecordPlatform.instance = previous;
      return recorder.states.close();
    });
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('openphon_language_'),
    );
    addTearDown(() => dir!.deleteSync(recursive: true));
    final file = File('${dir!.path}/prefs.json');
    final prefs = AppPrefs(fileOverride: file);
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.pumpWidget(OpenphonApp(db: db, prefs: prefs));
    await tester.pumpAndSettle();
    expect(find.text('Record'), findsOneWidget);
    await tester.runAsync(() => prefs.setLanguage('es'));
    await tester.pumpAndSettle();
    expect(find.text('Grabar'), findsOneWidget);
    final again = AppPrefs(fileOverride: file);
    await tester.runAsync(again.load);
    expect(again.language, 'es');
    await tester.runAsync(() => file.writeAsString('{"language":"xx"}'));
    await tester.runAsync(again.load);
    expect(again.language, isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
}
