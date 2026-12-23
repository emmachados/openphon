import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/l10n/app_localizations.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/audio/recorder_service.dart';
import 'package:openphon/src/data/app_prefs.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/rust/api/core.dart' as rust;
import 'package:openphon/src/rust/frb_generated.dart';
import 'package:openphon/src/ui/analysis/analysis_view.dart';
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

/// Details of a tile, joined by no-break spaces.
String _details(String text) =>
    text.split(', ').map((s) => s.replaceAll(' ', '\u00a0')).join(', ');

void main() {
  late FakeRustApi bridge;
  late Directory root;
  late AppDatabase db;
  late AppPrefs prefs;
  late FakeRecorder recorder;
  late FakePicker picker;
  late PathProviderPlatform previousDirectories;
  late RecordPlatform previousRecorder;
  late FileSelectorPlatform previousPicker;

  String lib(String rel) => p.join(root.path, rel);

  setUpAll(() => bridge = installFakeRust());
  tearDownAll(RustLib.dispose);

  setUp(() async {
    bridge.reset();
    bridge.wavInfo = wavInfoFromHeader;
    root = await Directory.systemTemp.createTemp('openphon_home_lib_');
    await Directory(lib('recordings')).create();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    prefs = AppPrefs(fileOverride: File(lib('prefs.json')));
    previousDirectories = PathProviderPlatform.instance;
    previousRecorder = RecordPlatform.instance;
    previousPicker = FileSelectorPlatform.instance;
    PathProviderPlatform.instance = FakeDirectories(root.path);
    RecordPlatform.instance = recorder = FakeRecorder();
    FileSelectorPlatform.instance = picker = FakePicker();
  });

  tearDown(() async {
    await recorder.states.close();
    PathProviderPlatform.instance = previousDirectories;
    RecordPlatform.instance = previousRecorder;
    FileSelectorPlatform.instance = previousPicker;
    await db.close();
    await root.delete(recursive: true);
  });

  Future<int> add(
    WidgetTester tester,
    String name, {
    DateTime? created,
    int? durationMs,
    int sampleRate = 44100,
    int channels = 1,
    String? file,
  }) async => (await tester.runAsync(
    () => db.addRecording(
      RecordingsCompanion.insert(
        name: name,
        relativePath: p.join('recordings', file ?? '$name.wav'),
        createdAt: created ?? DateTime(2026),
        durationMs: Value.absentIfNull(durationMs),
        sampleRate: sampleRate,
        channels: Value(channels),
      ),
    ),
  ))!;

  Future<List<Recording>> rows(WidgetTester tester) async =>
      (await tester.runAsync(() => db.watchLibrary().first))!;

  Future<void> start(
    WidgetTester tester, {
    Size size = const Size(600, 900),
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomePage(db: db, prefs: prefs, controllerFactory: _Analysis.new),
      ),
    );
    await pumpUntil(tester, () => find.byType(Scaffold).evaluate().isNotEmpty);
    await tester.pumpAndSettle();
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

  Future<void> tileAction(
    WidgetTester tester,
    String name,
    String action,
  ) async {
    await tester.tap(
      find.descendant(
        of: find.ancestor(of: find.text(name), matching: find.byType(ListTile)),
        matching: find.byTooltip('Recording actions'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(action).last);
    await tester.pumpAndSettle();
  }

  group('library list', () {
    testWidgets('an empty library explains how to start', (tester) async {
      await start(tester);
      expect(find.text('No recordings yet'), findsOneWidget);
      expect(
        find.text('Tap Record to capture audio for analysis.'),
        findsOneWidget,
      );
      expect(find.byTooltip('Recording actions'), findsNothing);
      expect(find.text('Record'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('a recording shows its duration and format', (tester) async {
      await add(
        tester,
        'Vowels',
        durationMs: 65000,
        sampleRate: 48000,
        channels: 2,
        created: DateTime(2026, 3, 5, 14, 30),
      );
      await start(tester);
      expect(find.text('Vowels'), findsOneWidget);
      expect(find.text('Mar 5, 2026 14:30'), findsOneWidget);
      expect(find.text(_details('1 min 5 s, 48 kHz, stereo')), findsOneWidget);
      expect(find.byIcon(Icons.graphic_eq), findsOneWidget);
      expect(find.text('No recordings yet'), findsNothing);
      await finish(tester);
    });

    testWidgets('recordings are listed newest first', (tester) async {
      await add(tester, 'March', created: DateTime(2026, 3));
      await add(tester, 'January', created: DateTime(2026, 1));
      await add(tester, 'February', created: DateTime(2026, 2));
      await start(tester);
      double top(String name) => tester.getTopLeft(find.text(name)).dy;
      expect(top('March'), lessThan(top('February')));
      expect(top('February'), lessThan(top('January')));
      await finish(tester);
    });

    testWidgets('a longer library can be searched by name', (tester) async {
      for (final n in ['Ana 1', 'Ana 2', 'Bruno', 'Carla', 'Dario']) {
        await add(tester, n);
      }
      await start(tester);
      expect(find.byType(TextField), findsNothing);
      await add(tester, 'Elena');
      await pumpUntil(
        tester,
        () => find.byType(TextField).evaluate().isNotEmpty,
      );
      await tester.enterText(find.byType(TextField), ' ANA');
      await tester.pump();
      expect(find.byType(ListTile), findsNWidgets(2));
      await tester.enterText(find.byType(TextField), 'zz');
      await tester.pump();
      expect(find.text('No recording name contains “zz”'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear search'));
      await tester.pump();
      expect(find.byType(ListTile), findsNWidgets(6));
      await finish(tester);
    });

    testWidgets('a tile shows size, quality, badge and waveform', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await File(lib('recordings/take.wav')).writeAsBytes(silentWav());
        await File(lib('recordings/take.TextGrid')).writeAsString('grid');
      });
      bridge.wavQuality = (_) =>
          const rust.QualityData(peakDbfs: -0.1, clippedPct: 1.2, estSnrDb: 34);
      await add(tester, 'take', durationMs: 100, sampleRate: 16000);
      await start(tester);
      // 44 + 1600 * 2 bytes = 3244 B.
      final subtitle = _details(
        '0.1 s, 16 kHz, mono, 3 kB, 1.2% clipped, SNR ~34 dB',
      );
      await pumpUntil(tester, () => find.text(subtitle).evaluate().isNotEmpty);
      final text = tester.widget<Text>(find.text(subtitle));
      final scheme = Theme.of(tester.element(find.text(subtitle))).colorScheme;
      expect(text.style?.color, scheme.error);
      expect(
        tester.widget<Icon>(find.byIcon(Icons.notes)).semanticLabel,
        'Has TextGrid',
      );
      expect(find.byIcon(Icons.graphic_eq), findsNothing);
      expect(
        find.descendant(
          of: find.byType(ListTile),
          matching: find.byType(CustomPaint),
        ),
        findsWidgets,
      );
      await finish(tester);
    });

    testWidgets('a clean recording is not emphasised', (tester) async {
      await tester.runAsync(
        () => File(lib('recordings/take.wav')).writeAsBytes(silentWav()),
      );
      bridge.wavQuality = (_) =>
          const rust.QualityData(peakDbfs: -6, clippedPct: 0, estSnrDb: 40);
      await add(tester, 'take', durationMs: 100, sampleRate: 16000);
      await start(tester);
      final subtitle = _details('0.1 s, 16 kHz, mono, 3 kB, SNR ~40 dB');
      await pumpUntil(tester, () => find.text(subtitle).evaluate().isNotEmpty);
      expect(tester.widget<Text>(find.text(subtitle)).style, isNull);
      expect(find.byIcon(Icons.notes), findsNothing);
      await finish(tester);
    });
  });

  group('rename', () {
    testWidgets('the trimmed name is stored; cancel and blank change nothing', (
      tester,
    ) async {
      await add(tester, 'Take one');
      await start(tester);
      await tileAction(tester, 'Take one', 'Rename');
      expect(find.text('Rename recording'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Take one',
      );
      await tester.enterText(find.byType(TextField), '  Vowel sweep  ');
      await tester.tap(find.widgetWithText(FilledButton, 'Rename'));
      await pumpUntil(
        tester,
        () => find.text('Vowel sweep').evaluate().isNotEmpty,
      );
      expect((await rows(tester)).single.name, 'Vowel sweep');

      await tileAction(tester, 'Vowel sweep', 'Rename');
      await tester.enterText(find.byType(TextField), '   ');
      await tester.tap(find.widgetWithText(FilledButton, 'Rename'));
      await tester.pumpAndSettle();
      expect((await rows(tester)).single.name, 'Vowel sweep');

      await tileAction(tester, 'Vowel sweep', 'Rename');
      await tester.enterText(find.byType(TextField), 'Discarded');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect((await rows(tester)).single.name, 'Vowel sweep');
      await finish(tester);
    });

    testWidgets('the keyboard action confirms a rename', (tester) async {
      await add(tester, 'Take one');
      await start(tester);
      await tileAction(tester, 'Take one', 'Rename');
      await tester.enterText(find.byType(TextField), 'From keyboard');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await pumpUntil(
        tester,
        () => find.text('From keyboard').evaluate().isNotEmpty,
      );
      expect((await rows(tester)).single.name, 'From keyboard');
      await finish(tester);
    });

    testWidgets('renaming the open recording renames its phone title', (
      tester,
    ) async {
      await add(tester, 'Take one');
      await start(tester, size: const Size(1100, 900));
      await tester.tap(find.text('Take one'));
      await tester.pumpAndSettle();
      expect(find.byType(AnalysisView), findsOneWidget);
      await tileAction(tester, 'Take one', 'Rename');
      await tester.enterText(find.byType(TextField), 'Renamed');
      await tester.tap(find.widgetWithText(FilledButton, 'Rename'));
      await pumpUntil(tester, () => find.text('Renamed').evaluate().isNotEmpty);
      tester.view.physicalSize = const Size(600, 900);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.text('Renamed'),
        ),
        findsOneWidget,
      );
      await finish(tester);
    });
  });

  group('delete', () {
    Future<void> files(WidgetTester tester, String stem) =>
        tester.runAsync(() async {
          await File(lib('recordings/$stem.wav')).writeAsBytes(silentWav());
          await File(lib('recordings/$stem.TextGrid')).writeAsString('grid');
          await File(lib('recordings/$stem.pitchedits.csv')).writeAsString('e');
        });

    bool exists(String rel) => File(lib(rel)).existsSync();

    testWidgets('delete asks first and cancel keeps everything', (
      tester,
    ) async {
      await files(tester, 'take');
      await add(tester, 'take');
      await start(tester);
      await tileAction(tester, 'take', 'Delete');
      expect(find.text('Delete "take"?'), findsOneWidget);
      expect(
        find.text(
          'The audio file, its TextGrid annotations and its F0 corrections '
          'are removed permanently.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await rows(tester), hasLength(1));
      expect(exists('recordings/take.wav'), isTrue);
      expect(exists('recordings/take.TextGrid'), isTrue);
      expect(exists('recordings/take.pitchedits.csv'), isTrue);
      await finish(tester);
    });

    testWidgets('delete removes the files of one recording', (tester) async {
      await files(tester, 'take');
      await files(tester, 'other');
      await add(tester, 'take');
      await add(tester, 'other');
      await start(tester);
      await tileAction(tester, 'take', 'Delete');
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await pumpUntil(tester, () => find.text('take').evaluate().isEmpty);
      expect((await rows(tester)).map((r) => r.name), ['other']);
      expect(exists('recordings/take.wav'), isFalse);
      expect(exists('recordings/take.TextGrid'), isFalse);
      expect(exists('recordings/take.pitchedits.csv'), isFalse);
      expect(exists('recordings/other.wav'), isTrue);
      expect(exists('recordings/other.TextGrid'), isTrue);
      expect(exists('recordings/other.pitchedits.csv'), isTrue);
      await finish(tester);
    });

    testWidgets('a recording whose files are already gone can be deleted', (
      tester,
    ) async {
      await add(tester, 'ghost');
      await start(tester);
      await tileAction(tester, 'ghost', 'Delete');
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await pumpUntil(
        tester,
        () => find.text('No recordings yet').evaluate().isNotEmpty,
      );
      expect(await rows(tester), isEmpty);
      await finish(tester);
    });

    testWidgets('deleting the open recording closes it', (tester) async {
      await add(tester, 'take');
      await add(tester, 'other', created: DateTime(2025));
      await start(tester, size: const Size(1100, 900));
      await tester.tap(find.text('take'));
      await tester.pumpAndSettle();
      expect(find.byType(AnalysisView), findsOneWidget);
      await tileAction(tester, 'take', 'Delete');
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await pumpUntil(
        tester,
        () => find.byType(AnalysisView).evaluate().isEmpty,
      );
      expect(find.text('Select a recording to analyze'), findsOneWidget);
      await finish(tester);
    });
  });

  testWidgets('WAVs missing from the library are recovered at the start', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await File(lib('recordings/known.wav')).writeAsBytes(silentWav());
      await File(
        lib('recordings/found.wav'),
      ).writeAsBytes(silentWav(sampleRate: 22050, frames: 11025));
      await File(lib('recordings/junk.wav')).writeAsString('junk');
      await File(lib('recordings/notes.txt')).writeAsString('notes');
    });
    await add(tester, 'known');
    await start(tester);
    await pumpUntil(
      tester,
      () => find
          .textContaining('1 recording that had not been stored')
          .evaluate()
          .isNotEmpty,
    );
    final found = (await rows(tester)).singleWhere((r) => r.name == 'found');
    expect(found.relativePath, p.join('recordings', 'found.wav'));
    expect(found.sampleRate, 22050);
    expect(found.durationMs, 500);
    expect(await rows(tester), hasLength(2));
    await finish(tester);
  });

  testWidgets('the settings button opens the settings page', (tester) async {
    await start(tester);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Appearance'), findsOneWidget);
    expect(find.text('Default analysis settings'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('No recordings yet'), findsOneWidget);
    await finish(tester);
  });

  group('import', () {
    late Directory picked;

    setUp(() async {
      picked = Directory(p.join(root.path, 'picked'))..createSync();
      File(p.join(picked.path, 'good.wav')).writeAsBytesSync(silentWav());
      File(p.join(picked.path, 'bad.wav')).writeAsStringSync('not audio');
    });

    XFile pick(String name) => XFile(p.join(picked.path, name));

    testWidgets('a bad WAV is skipped and reported', (tester) async {
      picker.pick = () => [pick('good.wav'), pick('bad.wav')];
      await start(tester);
      await tester.tap(find.byTooltip('Import audio'));
      await pumpUntil(
        tester,
        () => find.text('Import report').evaluate().isNotEmpty,
      );
      expect(
        find.text(
          'Imported 1 file\n\nNot imported:\n\n'
          'bad.wav: The file is not a valid WAV.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      final row = (await rows(tester)).single;
      expect(row.name, 'good');
      expect(row.relativePath, p.join('recordings', 'good.wav'));
      expect(row.durationMs, 100);
      expect(row.sampleRate, 16000);
      expect(row.channels, 1);
      expect(File(lib('recordings/good.wav')).readAsBytesSync(), silentWav());
      expect(File(lib('recordings/bad.wav')).existsSync(), isFalse);
      await finish(tester);
    });

    testWidgets('a single rejected file shows the reason', (tester) async {
      picker.pick = () => [pick('bad.wav')];
      await start(tester);
      await tester.tap(find.byTooltip('Import audio'));
      await pumpUntil(
        tester,
        () => find.textContaining('Import failed: ').evaluate().isNotEmpty,
      );
      expect(find.textContaining('not a valid WAV'), findsOneWidget);
      expect(await rows(tester), isEmpty);
      await finish(tester);
    });

    testWidgets('a second import is named "(2)"', (tester) async {
      picker.pick = () => [pick('good.wav')];
      await start(tester);
      for (var i = 1; i <= 2; i++) {
        await tester.tap(find.byTooltip('Import audio'));
        await pumpUntil(
          tester,
          () =>
              find.byTooltip('Recording actions').evaluate().length == i &&
              find.text('Imported 1 file').evaluate().isNotEmpty,
        );
        for (var s = 0; s < 6; s++) {
          await tester.pump(const Duration(seconds: 1));
        }
        await tester.pumpAndSettle();
      }
      final names = (await rows(tester)).map((r) => r.name).toSet();
      expect(names, {'good', 'good (2)'});
      expect(File(lib('recordings/good (2).wav')).existsSync(), isTrue);
      await finish(tester);
    });

    testWidgets('a cancelled picker imports nothing', (tester) async {
      await start(tester);
      await tester.tap(find.byTooltip('Import audio'));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      expect(await rows(tester), isEmpty);
      await finish(tester);
    });
  });

  group('recording', () {
    Future<void> record(WidgetTester tester) async {
      await tester.tap(find.text('Record'));
      await pumpUntil(
        tester,
        () => find.textContaining('Stop').evaluate().isNotEmpty,
      );
    }

    Future<void> stop(WidgetTester tester) async {
      await tester.tap(find.textContaining('Stop'));
      await pumpUntil(tester, () => find.text('Record').evaluate().isNotEmpty);
    }

    testWidgets('a denied microphone is reported and nothing starts', (
      tester,
    ) async {
      recorder.permission = false;
      await start(tester);
      await tester.tap(find.text('Record'));
      await pumpUntil(
        tester,
        () => find.text('Microphone permission denied').evaluate().isNotEmpty,
      );
      expect(recorder.starts, 0);
      expect(find.text('Record'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('a take is stored with the format of its header', (
      tester,
    ) async {
      // Not the requested 44.1 kHz.
      recorder.take = silentWav(sampleRate: 48000, frames: 4800);
      await start(tester);
      await record(tester);
      expect(recorder.config!.sampleRate, 44100);
      expect(recorder.config!.numChannels, 1);
      expect(recorder.config!.autoGain, isFalse);
      expect(recorder.config!.echoCancel, isFalse);
      expect(recorder.config!.noiseSuppress, isFalse);
      expect(p.dirname(recorder.path!), lib('recordings'));
      await stop(tester);
      await pumpUntil(
        tester,
        () => find.byTooltip('Recording actions').evaluate().isNotEmpty,
      );
      final row = (await rows(tester)).single;
      expect(row.sampleRate, 48000);
      expect(row.durationMs, 100);
      expect(row.channels, 1);
      expect(
        row.relativePath,
        p.join('recordings', p.basename(recorder.path!)),
      );
      expect(
        row.name,
        matches(RegExp(r'^Recording \d{4}-\d{2}-\d{2} \d{2}:\d{2}$')),
      );
      await finish(tester);
    });

    testWidgets('a take is named after its start', (tester) async {
      recorder.take = silentWav();
      await start(tester);
      await record(tester);
      final began = lib('recordings/rec_2026-03-01T09-05-00.123456.wav');
      await tester.runAsync(() => File(recorder.path!).rename(began));
      recorder.path = began;
      await stop(tester);
      await pumpUntil(
        tester,
        () => find.byTooltip('Recording actions').evaluate().isNotEmpty,
      );
      final row = (await rows(tester)).single;
      expect(row.name, 'Recording 2026-03-01 09:05');
      expect(row.createdAt, DateTime(2026, 3, 1, 9, 5));
      await finish(tester);
    });

    testWidgets('an unreadable header takes the requested rate', (
      tester,
    ) async {
      bridge.wavInfo = (_) => throw const FormatException('bad header');
      await tester.runAsync(
        () => prefs.setRecordingOptions(
          const RecordingOptions(sampleRate: 16000, echoCancel: true),
        ),
      );
      recorder.take = Uint8List(44 + 32000);
      await start(tester);
      await record(tester);
      expect(recorder.config!.sampleRate, 16000);
      expect(recorder.config!.echoCancel, isTrue);
      await tester.runAsync(
        () => prefs.setRecordingOptions(
          const RecordingOptions(sampleRate: 48000),
        ),
      );
      await stop(tester);
      await pumpUntil(
        tester,
        () => find.byTooltip('Recording actions').evaluate().isNotEmpty,
      );
      final row = (await rows(tester)).single;
      // 32000 payload bytes / (16000 Hz * 2 bytes) = 1 s.
      expect(row.sampleRate, 16000);
      expect(row.durationMs, 1000);
      expect(row.channels, 1);
      await finish(tester);
    });

    testWidgets('a failed start can be retried', (tester) async {
      recorder.startError = StateError('microphone busy');
      await start(tester);
      await tester.tap(find.text('Record'));
      await pumpUntil(
        tester,
        () => find.textContaining('Recording failed: ').evaluate().isNotEmpty,
      );
      expect(find.textContaining('microphone busy'), findsOneWidget);
      expect(find.text('Record'), findsOneWidget);
      for (var s = 0; s < 6; s++) {
        await tester.pump(const Duration(seconds: 1));
      }
      await tester.pumpAndSettle();
      await record(tester);
      expect(recorder.starts, 2);
      await stop(tester);
      await finish(tester);
    });

    testWidgets('nothing is stored when the recorder returns no file', (
      tester,
    ) async {
      recorder.returnNoFile = true;
      await start(tester);
      await record(tester);
      await stop(tester);
      await tester.pumpAndSettle();
      expect(await rows(tester), isEmpty);
      expect(find.text('No recordings yet'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('a second tap while the start is pending is ignored', (
      tester,
    ) async {
      recorder.finishStart = Completer<void>();
      await start(tester);
      await tester.tap(find.text('Record'));
      await pumpUntil(tester, () => recorder.starts == 1);
      await tester.tap(find.text('Record'));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      expect(recorder.starts, 1);
      expect(recorder.stops, 0);
      recorder.finishStart!.complete();
      await pumpUntil(
        tester,
        () => find.textContaining('Stop').evaluate().isNotEmpty,
      );
      expect(recorder.stops, 0);
      await stop(tester);
      await finish(tester);
    });

    testWidgets('a recorder state error is reported during capture', (
      tester,
    ) async {
      await start(tester);
      await record(tester);
      await tester.pump(const Duration(seconds: 1));
      recorder.states.addError(StateError('input device lost'));
      await pumpUntil(
        tester,
        () => find.textContaining('input device lost').evaluate().isNotEmpty,
      );
      expect(find.textContaining('Recording failed: '), findsOneWidget);
      await stop(tester);
      await finish(tester);
    });

    testWidgets('a near-full-scale input lights the clipping warning', (
      tester,
    ) async {
      recorder.level = -0.2;
      await start(tester);
      await record(tester);
      await pumpUntil(
        tester,
        () => find.text('Clipping').evaluate().isNotEmpty,
      );
      final fab = tester.widget<FloatingActionButton>(
        find.byType(FloatingActionButton),
      );
      final scheme = Theme.of(
        tester.element(find.byType(FloatingActionButton)),
      ).colorScheme;
      expect(fab.backgroundColor, scheme.error);
      await stop(tester);
      await finish(tester);
    });

    testWidgets('a normal input level shows no warning', (tester) async {
      recorder.level = -12;
      await start(tester);
      await record(tester);
      await pumpUntil(
        tester,
        () => find.text('-12 dBFS').evaluate().isNotEmpty,
      );
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        closeTo(0.8, 1e-9),
      );
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Clipping'), findsNothing);
      final fab = tester.widget<FloatingActionButton>(
        find.byType(FloatingActionButton),
      );
      final scheme = Theme.of(
        tester.element(find.byType(FloatingActionButton)),
      ).colorScheme;
      expect(fab.backgroundColor, scheme.errorContainer);
      await stop(tester);
      await finish(tester);
    });
  });
}
