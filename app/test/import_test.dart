import 'dart:io';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'analysis_harness.dart' hide FakeSound;
import 'support/fake_platforms.dart';
import 'support/fake_rust.dart';
import 'support/home_harness.dart';

void main() {
  final home = HomeHarness();

  /// A picked file as on Android: a copy in the app's cache.
  XFile picked(String name, List<int> bytes, {int n = 0}) {
    final folder = Directory(
      home.lib('tmp/0f8fad5b-d9cb-369f-a165-70867728950$n'),
    )..createSync(recursive: true);
    return XFile(
      (File(p.join(folder.path, name))..writeAsBytesSync(bytes)).path,
    );
  }

  /// Files left in temporary storage.
  Iterable<String> left() =>
      Directory(home.lib('tmp')).listSync().map((f) => f.path);

  Future<void> import(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.library_add_outlined));
    await tester.pump();
  }

  testWidgets('imported and refused files leave no copy in the cache', (
    tester,
  ) async {
    home.picker.pick = () => [
      picked('good.wav', silentWav()),
      picked('bad.wav', 'not audio'.codeUnits, n: 1),
    ];
    await home.start(tester);
    await import(tester);
    await home.waitFor(tester, 'good');
    await pumpUntil(tester, () => left().isEmpty);
    expect(await home.rows(tester), hasLength(1));
    await home.finish(tester);
  });

  testWidgets('a failed import leaves no copy', (tester) async {
    home.picker.pick = () => [
      picked('a.wav', silentWav()),
      picked('b.wav', silentWav(), n: 1),
    ];
    await home.start(tester);
    await tester.runAsync(
      () => home.db.customStatement(
        'CREATE TRIGGER full BEFORE INSERT ON recordings BEGIN '
        "SELECT RAISE(FAIL, 'database or disk is full'); END",
      ),
    );
    await import(tester);
    await home.waitFor(tester, 'Import failed');
    await pumpUntil(tester, () => left().isEmpty);
    await home.finish(tester);
  });

  testWidgets('a WAV named .wav (1) can be imported', (tester) async {
    home.picker.pick = () => [picked('vowel.wav (1)', silentWav())];
    await home.start(tester);
    await import(tester);
    await home.waitFor(tester, 'Imported 1');
    expect(
      home.picker.accepted!.single.mimeTypes,
      contains('application/octet-stream'),
    );
    final row = (await home.rows(tester)).single;
    expect(row.name, 'vowel');
    expect(p.basename(row.relativePath), 'vowel.wav');
    await home.finish(tester);
  });

  testWidgets('an original is left where it was', (tester) async {
    final original = File(home.lib('out/good.wav'))
      ..writeAsBytesSync(silentWav());
    home.picker.pick = () => [XFile(original.path)];
    await home.start(tester);
    await import(tester);
    await home.waitFor(tester, 'Imported 1');
    expect(original.readAsBytesSync(), silentWav());
    await home.finish(tester);
  });

  testWidgets('a refused restore leaves no copy', (tester) async {
    await home.start(tester);
    for (final count in [1, 2]) {
      home.picker.pick = () => [
        for (var n = 0; n < count; n++)
          picked('backup.zip', 'not a zip'.codeUnits, n: n),
      ];
      await home.menu(tester, 'Restore library backup…');
      await home.waitFor(tester, 'Restore failed');
      await pumpUntil(tester, () => left().isEmpty);
      await tester.pumpAndSettle(const Duration(seconds: 1));
    }
    await home.finish(tester);
  });

  testWidgets('the files that were refused are named, with the reason', (
    tester,
  ) async {
    home.bridge.wavInfo = (path) => switch (p.basename(path).split('.').first) {
      'music' =>
        throw '$path: unsupported audio format tag 85 (PCM or IEEE float)',
      'talk' =>
        throw '$path: recording is about 40 min; openphon can open up to '
            '~37 min at this sample rate. Trim the file and retry',
      _ => wavInfoFromHeader(path),
    };
    home.picker.pick = () => [
      picked('good.wav', silentWav()),
      picked('notes.wav', 'not audio'.codeUnits, n: 1),
      picked('music.wav', silentWav(), n: 2),
      picked('talk.wav', silentWav(), n: 3),
    ];
    await home.start(tester, language: 'es');
    await import(tester);
    await home.waitFor(tester, 'Informe de importación');
    expect(
      find.text(
        '1 archivo importado\n\nNo se han importado:\n\n'
        'notes.wav: El archivo no es un WAV válido.\n\n'
        'music.wav: Formatos admitidos: WAV PCM de 16, 24 o 32 bits y WAV de '
        'coma flotante de 32 bits.\n\n'
        'talk.wav: Dura 40 min. openphon puede abrir hasta 37 min con esta '
        'frecuencia de muestreo.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Cerrar'));
    await home.finish(tester);
  });

  testWidgets('an incomplete file is imported with its real duration', (
    tester,
  ) async {
    final whole = silentWav(frames: 28800);
    home.picker.pick = () => [picked('cut.wav', whole.sublist(0, 44 + 28801))];
    await home.start(tester, language: 'es');
    await import(tester);
    await home.waitFor(tester, 'Informe de importación');
    expect(
      find.text(
        '1 archivo importado\n\n'
        'cut.wav: El archivo está incompleto: contiene 0,90 s de los 1,80 s '
        'que indica la cabecera.',
      ),
      findsOneWidget,
    );
    final row = (await home.rows(tester)).single;
    expect(row.durationMs, 900);
    // The header is corrected; the audio is the same.
    final copy = File(home.lib(row.relativePath)).readAsBytesSync();
    expect(copy.sublist(0, 44), silentWav(frames: 14400).sublist(0, 44));
    expect(copy.sublist(44), whole.sublist(44, 44 + 28801));
    await tester.tap(find.text('Cerrar'));
    await home.finish(tester);
  });

  testWidgets('an unused TextGrid leaves no copy', (tester) async {
    home.picker.pick = () => [picked('grid.TextGrid', 'grid'.codeUnits)];
    final c = TestController();
    await pumpAnalysisView(tester, c, db: home.db);
    c.newAnnotation();
    await tester.pump();
    await openTab(tester, 'Annotate');
    await tester.tap(find.byTooltip(RegExp('^TextGrid')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Import TextGrid…'));
    await home.waitFor(tester, 'Replace current TextGrid?');
    expect(left(), isNotEmpty);
    await tester.tap(find.text('Cancel'));
    await pumpUntil(tester, () => left().isEmpty);
    await home.finish(tester);
  });
}
