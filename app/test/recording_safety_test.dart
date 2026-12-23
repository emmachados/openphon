import 'dart:io';

import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/l10n/app_localizations.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/data/app_prefs.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/rust/frb_generated.dart';
import 'package:openphon/src/ui/home_page.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:record_platform_interface/record_platform_interface.dart';

import 'support/fake_platforms.dart';
import 'support/fake_rust.dart';

/// Opens without native work; the view shows its error state.
class _Analysis extends AnalysisController {
  _Analysis(super.recording) {
    error = StateError('analysis unavailable');
  }
  @override
  Future<void> open() async {}
}

void main() {
  late Directory root;
  late AppDatabase db;
  late FakeRecorder recorder;
  late PathProviderPlatform previousDirectories;
  late RecordPlatform previousRecorder;
  late FileSelectorPlatform previousPicker;

  String lib(String rel) => p.join(root.path, rel);

  setUpAll(installFakeRust);
  tearDownAll(RustLib.dispose);

  setUp(() async {
    root = await Directory.systemTemp.createTemp('openphon_safety_');
    await Directory(lib('recordings')).create();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    previousDirectories = PathProviderPlatform.instance;
    previousRecorder = RecordPlatform.instance;
    previousPicker = FileSelectorPlatform.instance;
    PathProviderPlatform.instance = FakeDirectories(root.path);
    RecordPlatform.instance = recorder = FakeRecorder()
      ..take = silentWav(frames: 16000);
    FileSelectorPlatform.instance = FakePicker();
  });

  tearDown(() async {
    await recorder.states.close();
    PathProviderPlatform.instance = previousDirectories;
    RecordPlatform.instance = previousRecorder;
    FileSelectorPlatform.instance = previousPicker;
    await db.close();
    await root.delete(recursive: true);
  });

  Future<List<Recording>> rows(WidgetTester tester) async =>
      (await tester.runAsync(() => db.watchLibrary().first))!;

  bool shown(String text) => find.textContaining(text).evaluate().isNotEmpty;

  Future<void> start(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(600, 900);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomePage(
          db: db,
          prefs: AppPrefs(fileOverride: File(lib('prefs.json'))),
          controllerFactory: _Analysis.new,
        ),
      ),
    );
    await pumpUntil(tester, () => find.byType(Scaffold).evaluate().isNotEmpty);
  }

  // The record plugin has one global semaphore: its disposal must finish before
  // the next test.
  Future<void> finish(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<void> record(WidgetTester tester) async {
    await tester.tap(find.text('Record'));
    await pumpUntil(tester, () => shown('Stop'));
  }

  Future<void> stop(WidgetTester tester) async {
    await tester.tap(find.textContaining('Stop  '));
    await pumpUntil(tester, () => find.text('Record').evaluate().isNotEmpty);
  }

  testWidgets('a recorder that fails keeps the take', (tester) async {
    await start(tester);
    await record(tester);
    // As the Android plugin does when a write fails or the input is lost.
    recorder.states.addError(
      PlatformException(code: 'record', message: 'ENOSPC'),
    );
    recorder.recording = false;
    recorder.states.add(RecordState.stop);
    await pumpUntil(tester, () => shown('The recording has stopped'));
    expect(shown('is in the library'), isTrue);
    expect(shown('ENOSPC'), isTrue);
    expect((await rows(tester)).single.durationMs, 1000);
    await tester.tap(find.text('Close'));
    await pumpUntil(tester, () => find.text('Record').evaluate().isNotEmpty);
    await finish(tester);
  });

  testWidgets('a recorder that fails at once keeps nothing', (tester) async {
    recorder.take = Uint8List(44);
    await start(tester);
    await record(tester);
    recorder.states.add(RecordState.stop);
    await pumpUntil(tester, () => shown('before any audio was stored'));
    expect(await rows(tester), isEmpty);
    await finish(tester);
  });

  testWidgets('a recorder that fails says when the take is kept but not in the '
      'library', (tester) async {
    await start(tester);
    await tester.runAsync(
      () => db.customStatement(
        'CREATE TRIGGER full BEFORE INSERT ON recordings BEGIN '
        "SELECT RAISE(FAIL, 'database or disk is full'); END",
      ),
    );
    await record(tester);
    recorder.states.add(RecordState.stop);
    await pumpUntil(tester, () => shown('The recording has stopped'));
    expect(shown('before any audio was stored'), isFalse);
    expect(shown('is in the library'), isFalse);
    expect(shown('It will be added the next time'), isTrue);
    expect(shown('not enough free space'), isTrue);
    await tester.runAsync(() => db.customStatement('DROP TRIGGER full'));
    await finish(tester);

    await start(tester);
    await pumpUntil(tester, () => shown('Recovered recording'));
    expect((await rows(tester)).single.durationMs, 1000);
    await finish(tester);
  });

  testWidgets('Back does not leave the app while it records', (tester) async {
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        calls.add(call.method);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await start(tester);
    await record(tester);
    calls.clear();
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 300));
    expect(calls, isNot(contains('SystemNavigator.pop')));
    expect(shown('A recording is running'), isTrue);
    await tester.tap(find.byType(FloatingActionButton));
    await pumpUntil(tester, () => find.text('Record').evaluate().isNotEmpty);
    await finish(tester);
  });

  testWidgets('a take can be stopped with another recording open', (
    tester,
  ) async {
    await tester.runAsync(
      () => db.addRecording(
        RecordingsCompanion.insert(
          name: 'earlier',
          relativePath: p.join('recordings', 'earlier.wav'),
          createdAt: DateTime(2026),
          sampleRate: 16000,
        ),
      ),
    );
    await start(tester);
    await pumpUntil(tester, () => shown('earlier'));
    await record(tester);
    await tester.tap(find.text('earlier'));
    await pumpUntil(
      tester,
      () => find.byType(FloatingActionButton).evaluate().isEmpty,
    );
    await tester.tap(find.textContaining('Stop  '));
    await pumpUntil(tester, () => !shown('Stop  '));
    var stored = 0;
    for (var i = 0; i < 50 && stored < 2; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      stored = (await rows(tester)).length;
    }
    expect(stored, 2);
    await finish(tester);
  });

  testWidgets('a take that was not stored is recovered', (tester) async {
    await start(tester);
    await tester.runAsync(
      () => db.customStatement(
        'CREATE TRIGGER full BEFORE INSERT ON recordings BEGIN '
        "SELECT RAISE(FAIL, 'database or disk is full'); END",
      ),
    );
    await record(tester);
    await stop(tester);
    await pumpUntil(tester, () => shown('Recording failed'));
    await tester.runAsync(() => db.customStatement('DROP TRIGGER full'));
    await finish(tester);

    await start(tester);
    await pumpUntil(tester, () => shown('Recovered recording'));
    expect((await rows(tester)).single.durationMs, 1000);
    await finish(tester);
  });

  testWidgets('a take cut short is repaired and recovered', (tester) async {
    await tester.runAsync(
      // Android writes 44 zero bytes and the audio; the header comes at stop.
      () => File(
        lib('recordings/rec_2026-12-22T10-00-00.000000.wav'),
      ).writeAsBytes(Uint8List(44 + 88200)..fillRange(44, 44 + 88200, 1)),
    );
    await start(tester);
    await pumpUntil(tester, () => shown('Recovered recording'));
    await pumpUntil(
      tester,
      () => shown('1 recording that had not been stored'),
    );
    expect((await rows(tester)).single.durationMs, 1000);
    await finish(tester);
  });

  testWidgets('an unreadable library is not shown as empty', (tester) async {
    await db.close();
    final file = File(lib('broken.sqlite'));
    await tester.runAsync(() => file.writeAsBytes(List.filled(8192, 0x41)));
    db = AppDatabase.forTesting(NativeDatabase(file));
    await start(tester);
    await pumpUntil(tester, () => shown('The library could not be read'));
    expect(shown('No recordings yet'), isFalse);
    await finish(tester);
  });
}
