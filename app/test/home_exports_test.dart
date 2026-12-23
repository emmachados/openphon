import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/l10n/app_localizations.dart';
import 'package:openphon/src/analysis/analysis_settings.dart';
import 'package:openphon/src/data/app_prefs.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/rust/api/core.dart' as rust;
import 'package:openphon/src/rust/frb_generated.dart';
import 'package:openphon/src/ui/home_page.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:record_platform_interface/record_platform_interface.dart';

import 'support/fake_platforms.dart';
import 'support/fake_rust.dart';

void main() {
  late FakeRustApi bridge;
  late Directory root;
  late Directory out;
  late AppDatabase db;
  late FakeRecorder recorder;
  late FakePicker picker;
  late PathProviderPlatform previousDirectories;
  late RecordPlatform previousRecorder;
  late FileSelectorPlatform previousPicker;

  String lib(String rel) => p.join(root.path, rel);

  // The pubspec is cached here, outside the fake zone of any test.
  setUpAll(() async {
    bridge = installFakeRust();
    await rootBundle.loadString('pubspec.yaml');
  });
  tearDownAll(RustLib.dispose);

  setUp(() async {
    bridge.reset();
    bridge.wavInfo = wavInfoFromHeader;
    bridge.readTextGrid = (_) => textGrid(['phones']);
    bridge.parsePitchEdits = (_) => rust.PitchEditsData(
      timeStepS: 0.01,
      f0MinHz: 75,
      f0MaxHz: 600,
      timesS: Float64List.fromList([0.25]),
      f0Hz: Float64List.fromList([0]),
    );
    root = await Directory.systemTemp.createTemp('openphon_home_exports_');
    await Directory(lib('recordings')).create();
    out = await Directory(p.join(root.path, 'out')).create();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    previousDirectories = PathProviderPlatform.instance;
    previousRecorder = RecordPlatform.instance;
    previousPicker = FileSelectorPlatform.instance;
    PathProviderPlatform.instance = FakeDirectories(root.path);
    RecordPlatform.instance = recorder = FakeRecorder();
    FileSelectorPlatform.instance = picker = FakePicker();
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(shareChannel, null);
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
    String? stem,
    bool grid = false,
    bool edits = false,
    DateTime? created,
    String? settings,
  }) async {
    final file = stem ?? name;
    return (await tester.runAsync(() async {
      await File(lib('recordings/$file.wav')).writeAsBytes(silentWav());
      if (grid) {
        await File(lib('recordings/$file.TextGrid')).writeAsString('grid');
      }
      if (edits) {
        await File(
          lib('recordings/$file.pitchedits.csv'),
        ).writeAsString('edits');
      }
      return db.addRecording(
        RecordingsCompanion.insert(
          name: name,
          relativePath: p.join('recordings', '$file.wav'),
          createdAt: created ?? DateTime(2026),
          durationMs: const Value(1000),
          sampleRate: 16000,
          analysisSettingsJson: Value.absentIfNull(settings),
        ),
      );
    }))!;
  }

  Future<List<Recording>> rows(WidgetTester tester) async =>
      (await tester.runAsync(() => db.watchLibrary().first))!;

  Future<void> start(WidgetTester tester, {TargetPlatform? platform}) async {
    debugDefaultTargetPlatformOverride = platform;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(600, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomePage(
          db: db,
          prefs: AppPrefs(fileOverride: File(lib('prefs.json'))),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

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
    debugDefaultTargetPlatformOverride = null;
    if (Directory(lib('tmp')).existsSync()) {
      expect(leftExports(root.path), isEmpty);
    }
  }

  Future<void> menu(WidgetTester tester, String item) async {
    await tester.tap(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(PopupMenuButton<String>),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(item));
    await tester.pump();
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
    await tester.pump();
  }

  Future<void> snack(WidgetTester tester, String text) =>
      pumpUntil(tester, () => find.textContaining(text).evaluate().isNotEmpty);

  Future<void> dismissSnack(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await pumpUntil(
      tester,
      () =>
          find.byType(SnackBar).evaluate().isEmpty &&
          find.byType(AlertDialog).evaluate().isEmpty,
    );
  }

  group('backup', () {
    testWidgets('an empty library is not backed up', (tester) async {
      await start(tester);
      await menu(tester, 'Back up library…');
      await snack(tester, 'Library is empty');
      expect(out.listSync(), isEmpty);
      await finish(tester);
    });

    testWidgets('an invalid WAV fails the backup with its reason', (
      tester,
    ) async {
      final shares = <Object?>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(shareChannel, (call) async {
            shares.add(call.arguments);
            return null;
          });
      await add(tester, 'take');
      await tester.runAsync(
        () => File(lib('recordings/take.wav')).writeAsString('damaged'),
      );
      await start(tester, platform: TargetPlatform.android);
      await menu(tester, 'Back up library…');
      await snack(tester, 'Export failed: ');
      expect(
        find.textContaining('None of the recordings could be read.'),
        findsOneWidget,
      );
      expect(shares, isEmpty);
      await finish(tester);
    });

    testWidgets('omissions are listed before the backup is saved', (
      tester,
    ) async {
      bridge.readTextGrid = (_) => throw const FormatException('torn');
      await add(tester, 'take');
      await add(tester, 'gone', stem: 'gone');
      await add(tester, 'torn', stem: 'torn', grid: true);
      await add(tester, 'old', stem: 'old', settings: '{"pitchFloorHz": -1}');
      await tester.runAsync(() => File(lib('recordings/gone.wav')).delete());
      picker.saveTo = p.join(out.path, 'backup.zip');
      for (final answer in ['Cancel', 'Continue']) {
        await start(tester, platform: TargetPlatform.linux);
        await menu(tester, 'Back up library…');
        await snack(tester, 'Some recordings are not in the backup');
        final names = tester
            .widget<Text>(find.textContaining('These could not be read:'))
            .data!
            .split('\n')
            .skip(2);
        expect(
          names,
          unorderedEquals([
            'gone (audio)',
            'torn (TextGrid)',
            'old (analysis settings)',
          ]),
        );
        await tester.tap(find.text(answer));
        await tester.pumpAndSettle();
        if (answer == 'Cancel') {
          expect(File(picker.saveTo!).existsSync(), isFalse);
        } else {
          await snack(tester, 'Backed up 3 recordings');
          expect(File(picker.saveTo!).existsSync(), isTrue);
        }
        await finish(tester);
      }
    });

    testWidgets('a recording too long to analyze is backed up', (tester) async {
      bridge.wavInfo = bridge.wavQuality = (path) =>
          throw '$path: recording is about 40 min; openphon can open up to '
              '~37 min at this sample rate. Trim the file and retry';
      await add(tester, 'interview');
      picker.saveTo = p.join(out.path, 'backup.zip');
      await start(tester, platform: TargetPlatform.linux);
      await menu(tester, 'Back up library…');
      await snack(tester, 'Backed up 1 recording');
      expect(find.text('Some recordings are not in the backup'), findsNothing);
      await finish(tester);
    });

    testWidgets('on a phone the archive goes to the share sheet', (
      tester,
    ) async {
      final shared = Completer<Map<Object?, Object?>>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(shareChannel, (call) async {
            shared.complete(call.arguments as Map<Object?, Object?>);
            return 'dev.fluttercommunity.plus/share/unavailable';
          });
      await add(tester, 'take', grid: true);
      await start(tester, platform: TargetPlatform.android);
      await menu(tester, 'Back up library…');
      await chooseShare(tester);
      await pumpUntil(tester, () => shared.isCompleted);
      final args = await shared.future;
      final paths = (args['paths'] as List).cast<String>();
      expect(paths.single, endsWith('openphon_library.zip'));
      expect((args['mimeTypes'] as List).single, 'application/zip');
      await tester.pumpAndSettle();
      await finish(tester);
    });

    testWidgets('on desktop the archive is saved where the user chose', (
      tester,
    ) async {
      await add(tester, 'take', grid: true, edits: true);
      picker.saveTo = p.join(out.path, 'my backup.zip');
      await start(tester, platform: TargetPlatform.linux);
      await menu(tester, 'Back up library…');
      await snack(tester, 'Backed up 1 recording in a restorable ZIP archive');
      expect(picker.saveNames, ['openphon_library.zip']);
      final archive = ZipDecoder().decodeBytes(
        File(picker.saveTo!).readAsBytesSync(),
      );
      final names = archive.files.map((f) => f.name).toList();
      expect(names, contains('manifest.json'));
      expect(names.where((n) => n.endsWith('.wav')), hasLength(1));
      expect(names.where((n) => n.endsWith('.TextGrid')), hasLength(1));
      expect(names.where((n) => n.endsWith('.pitchedits.csv')), hasLength(1));
      await finish(tester);
    });

    testWidgets('a cancelled save dialog writes nothing', (tester) async {
      await add(tester, 'take');
      await start(tester, platform: TargetPlatform.linux);
      await menu(tester, 'Back up library…');
      await pumpUntil(tester, () => picker.saveNames.isNotEmpty);
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      expect(out.listSync(), isEmpty);
      await finish(tester);
    });
  });

  group('restore', () {
    testWidgets('more than one selected file is refused', (tester) async {
      File(p.join(out.path, 'a.zip')).writeAsStringSync('a');
      File(p.join(out.path, 'b.zip')).writeAsStringSync('b');
      picker.pick = () => [
        XFile(p.join(out.path, 'a.zip')),
        XFile(p.join(out.path, 'b.zip')),
      ];
      await start(tester);
      await menu(tester, 'Restore library backup…');
      await snack(tester, 'Restore failed: ');
      expect(
        find.textContaining('Select one openphon ZIP backup at a time.'),
        findsOneWidget,
      );
      await finish(tester);
    });

    testWidgets('a file that is not a backup adds nothing', (tester) async {
      File(p.join(out.path, 'notes.zip')).writeAsStringSync('not a zip');
      picker.pick = () => [XFile(p.join(out.path, 'notes.zip'))];
      await start(tester);
      await menu(tester, 'Restore library backup…');
      await snack(
        tester,
        'Restore failed: The file is not an openphon backup, or it is '
        'incomplete.',
      );
      expect(await rows(tester), isEmpty);
      expect(Directory(lib('tmp')).listSync(), isEmpty);
      await finish(tester);
    });

    testWidgets('a cancelled picker restores nothing', (tester) async {
      await start(tester);
      await menu(tester, 'Restore library backup…');
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      await finish(tester);
    });

    testWidgets('a backup restores as new entries beside existing recordings', (
      tester,
    ) async {
      await add(tester, 'take', grid: true, edits: true);
      picker.saveTo = p.join(out.path, 'backup.zip');
      await start(tester, platform: TargetPlatform.linux);
      await menu(tester, 'Back up library…');
      await snack(tester, 'Backed up 1 recording');
      await dismissSnack(tester);
      picker.pick = () => [XFile(picker.saveTo!)];
      for (var round = 1; round <= 2; round++) {
        await menu(tester, 'Restore library backup…');
        await snack(tester, 'Some recordings are already in the library');
        expect(find.text('Only the missing ones'), findsNothing);
        await tester.tap(find.text('Restore all'));
        await snack(
          tester,
          'Restored 1 recording. Existing recordings were retained.',
        );
        await dismissSnack(tester);
      }
      final restored = await rows(tester);
      expect(restored.map((r) => r.name), ['take', 'take', 'take']);
      expect(restored.map((r) => r.relativePath).toSet(), hasLength(3));
      for (final r in restored) {
        expect(File(lib(r.relativePath)).readAsBytesSync(), silentWav());
      }
      await finish(tester);
    });

    testWidgets('a backup named .zip (1) can be restored', (tester) async {
      await add(tester, 'take');
      picker.saveTo = p.join(out.path, 'backup.zip (1)');
      await start(tester, platform: TargetPlatform.linux);
      await menu(tester, 'Back up library…');
      await snack(tester, 'Backed up 1 recording');
      await dismissSnack(tester);
      picker.pick = () => [XFile(picker.saveTo!)];
      await menu(tester, 'Restore library backup…');
      await snack(tester, 'Some recordings are already in the library');
      expect(
        picker.accepted!.single.mimeTypes,
        contains('application/octet-stream'),
      );
      await tester.tap(find.text('Restore all'));
      await snack(tester, 'Restored 1 recording');
      expect(await rows(tester), hasLength(2));
      await finish(tester);
    });

    testWidgets('recordings already in the library can be left out', (
      tester,
    ) async {
      await add(tester, 'take');
      await add(tester, 'other', stem: 'other');
      await tester.runAsync(
        () => File(
          lib('recordings/other.wav'),
        ).writeAsBytes(silentWav(frames: 3200)),
      );
      picker.saveTo = p.join(out.path, 'backup.zip');
      await start(tester, platform: TargetPlatform.linux);
      await menu(tester, 'Back up library…');
      await snack(tester, 'Backed up 2 recordings');
      await dismissSnack(tester);
      await tileAction(tester, 'other', 'Delete');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await pumpUntil(tester, () => find.text('other').evaluate().isEmpty);

      picker.pick = () => [XFile(picker.saveTo!)];
      for (final answer in ['Cancel', 'Only the missing ones']) {
        await menu(tester, 'Restore library backup…');
        await snack(tester, 'Some recordings are already in the library');
        expect(
          find.text(
            'Recordings in the backup: 2. Already in the library, with the '
            'same audio: 1. If you restore all of them, these will appear '
            'twice.',
          ),
          findsOneWidget,
        );
        await tester.tap(find.text(answer));
        if (answer == 'Cancel') {
          await pumpUntil(
            tester,
            () => find.byType(AlertDialog).evaluate().isEmpty,
          );
          expect(await rows(tester), hasLength(1));
        } else {
          await snack(tester, 'Restored 1 recording');
        }
      }
      final all = await rows(tester);
      expect(all.map((r) => r.name).toSet(), {'take', 'other'});
      expect(all, hasLength(2));
      expect(all.map((r) => p.basename(r.relativePath)).toSet(), {
        'take.wav',
        'other.wav',
      });
      await finish(tester);
    });
  });

  group('export WAV and TextGrid on desktop', () {
    testWidgets('the pair is copied under the sanitized display name', (
      tester,
    ) async {
      await add(tester, 'Take 10:30', stem: 'source', grid: true);
      picker.directory = out.path;
      await start(tester, platform: TargetPlatform.linux);
      await tileAction(tester, 'Take 10:30', 'Export WAV + TextGrid…');
      await snack(tester, 'Exported Take 10-30.wav + Take 10-30.TextGrid');
      expect(
        File(p.join(out.path, 'Take 10-30.wav')).readAsBytesSync(),
        silentWav(),
      );
      expect(
        File(p.join(out.path, 'Take 10-30.TextGrid')).readAsStringSync(),
        'grid',
      );
      await finish(tester);
    });

    testWidgets('without a TextGrid only the WAV is written', (tester) async {
      await add(tester, 'take');
      picker.directory = out.path;
      await start(tester, platform: TargetPlatform.linux);
      await tileAction(tester, 'take', 'Export WAV + TextGrid…');
      await snack(tester, 'Exported take.wav (no TextGrid)');
      expect(out.listSync().map((e) => p.basename(e.path)), ['take.wav']);
      await finish(tester);
    });

    testWidgets('existing files are overwritten only after confirmation', (
      tester,
    ) async {
      await add(tester, 'take', grid: true);
      File(p.join(out.path, 'take.wav')).writeAsStringSync('older');
      picker.directory = out.path;
      await start(tester, platform: TargetPlatform.linux);
      await tileAction(tester, 'take', 'Export WAV + TextGrid…');
      await pumpUntil(
        tester,
        () => find.text('Overwrite existing files?').evaluate().isNotEmpty,
      );
      expect(
        find.text('"take" already exists in that folder.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(File(p.join(out.path, 'take.wav')).readAsStringSync(), 'older');
      expect(File(p.join(out.path, 'take.TextGrid')).existsSync(), isFalse);

      await tileAction(tester, 'take', 'Export WAV + TextGrid…');
      await pumpUntil(
        tester,
        () => find.text('Overwrite existing files?').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Overwrite'));
      await snack(tester, 'Exported take.wav + take.TextGrid');
      expect(File(p.join(out.path, 'take.wav')).readAsBytesSync(), silentWav());
      await finish(tester);
    });

    testWidgets('a cancelled folder choice writes nothing', (tester) async {
      await add(tester, 'take');
      await start(tester, platform: TargetPlatform.linux);
      await tileAction(tester, 'take', 'Export WAV + TextGrid…');
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      expect(out.listSync(), isEmpty);
      await finish(tester);
    });

    testWidgets('a missing WAV is reported before sharing', (tester) async {
      final shares = <Object?>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(shareChannel, (call) async {
            shares.add(call.arguments);
            return null;
          });
      await add(tester, 'take');
      await tester.runAsync(() => File(lib('recordings/take.wav')).delete());
      await start(tester, platform: TargetPlatform.android);
      await tileAction(tester, 'take', 'Export WAV + TextGrid…');
      await snack(tester, 'Export failed: ');
      expect(shares, isEmpty);
      await finish(tester);
    });

    testWidgets('a missing source WAV is reported', (tester) async {
      await add(tester, 'take');
      await tester.runAsync(() => File(lib('recordings/take.wav')).delete());
      picker.directory = out.path;
      await start(tester, platform: TargetPlatform.linux);
      await tileAction(tester, 'take', 'Export WAV + TextGrid…');
      await snack(tester, 'Export failed: ');
      expect(out.listSync(), isEmpty);
      await finish(tester);
    });
  });

  group('library measurements', () {
    setUp(() {
      bridge.f0Track = (_) => rust.F0TrackData(
        timesS: Float64List.fromList([0.25, 0.5, 0.75]),
        f0Hz: Float64List.fromList([200, 220, 0]),
      );
      bridge.intensityTrack = (_) => rust.IntensityTrackData(
        timesS: Float64List.fromList([0.25, 0.5, 0.75]),
        db: Float64List.fromList([60, 62, 64]),
      );
      bridge.formantTrack = (_) => rust.FormantTrackData(
        timesS: Float64List.fromList([0.25, 0.5, 0.75]),
        maxFormants: 3,
        formantsHz: Float64List.fromList([
          500, 1500, 2500, 510, 1510, 2510, 520, 1520, 2520, //
        ]),
        bandwidthsHz: Float64List(9),
      );
      bridge.readTextGrid = (path) => p.basename(path).startsWith('a')
          ? textGrid(['phones', 'words'])
          : textGrid(['words']);
    });

    Future<void> measure(WidgetTester tester) async {
      await menu(tester, 'Export measurements (library)');
      await pumpUntil(
        tester,
        () => find.text('Choose an interval tier').evaluate().isNotEmpty,
      );
    }

    Future<void> report(WidgetTester tester) => pumpUntil(
      tester,
      () => find.text('Library measurement report').evaluate().isNotEmpty,
    );

    testWidgets('the tier dialog offers each name once, sorted; cancel stops', (
      tester,
    ) async {
      await add(tester, 'A', stem: 'a', grid: true);
      await add(tester, 'B', stem: 'b', grid: true);
      await start(tester);
      await measure(tester);
      final field = tester.widget<DropdownButtonFormField<String>>(
        find.byType(DropdownButtonFormField<String>),
      );
      expect(field.initialValue, 'phones');
      await tester.tap(find.text('phones'));
      await tester.pumpAndSettle();
      expect(find.text('words'), findsWidgets);
      await tester.tap(find.text('phones').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Library measurement report'), findsNothing);
      await finish(tester);
    });

    testWidgets('a recording without the tier is excluded', (tester) async {
      await add(tester, 'A', stem: 'a', grid: true, created: DateTime(2026, 2));
      await add(tester, 'B', stem: 'b', grid: true, created: DateTime(2026, 1));
      await add(tester, 'C', stem: 'c', created: DateTime(2025));
      picker.saveTo = p.join(out.path, 'measures.csv');
      await start(tester, platform: TargetPlatform.linux);
      await measure(tester);
      await tester.tap(find.text('Measure library'));
      await report(tester);
      expect(
        find.textContaining('1 row from 1 recording; 2 recordings excluded'),
        findsOneWidget,
      );
      expect(
        find.textContaining('B: No interval tier named “phones”'),
        findsOneWidget,
      );
      expect(find.textContaining('C: No saved TextGrid'), findsOneWidget);
      await tester.tap(find.text('Export results'));
      await snack(tester, 'Exported 1 row from 1 recording');
      expect(picker.saveNames, ['library_measures.csv']);
      final csv = File(picker.saveTo!).readAsLinesSync();
      expect(csv, hasLength(2));
      expect(csv[1], contains(p.join('recordings', 'a.wav')));
      final metadata =
          jsonDecode(
                File(
                  p.join(out.path, 'measures.metadata.json'),
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      final records = {
        for (final r in (metadata['recordings'] as List).cast<Map>())
          r['display_name']: r['status'],
      };
      expect(records, {
        'A': 'exported',
        'B': 'missing_tier',
        'C': 'no_textgrid',
      });
      await finish(tester);
    });

    testWidgets('each recording is measured with its own filter', (
      tester,
    ) async {
      bridge.filteredFormantTrack = (_) => rust.FormantTrackData(
        timesS: Float64List.fromList([0.5]),
        maxFormants: 3,
        formantsHz: Float64List.fromList([510, 2510, 3510]),
        bandwidthsHz: Float64List(3),
      );
      final old = const AnalysisSettings().toMap()
        ..remove('formantBandwidthFilter');
      await add(tester, 'old', grid: true, settings: jsonEncode(old));
      await add(
        tester,
        'filtered',
        grid: true,
        settings: const AnalysisSettings(formantBandwidthFilter: true).toJson(),
      );
      picker.saveTo = p.join(out.path, 'measures.csv');
      await start(tester, platform: TargetPlatform.linux);
      await measure(tester);
      await tester.tap(find.text('Measure library'));
      await report(tester);
      await tester.tap(find.text('Export results'));
      await snack(tester, 'Exported 2 rows from 2 recordings');
      final csv = File(picker.saveTo!).readAsLinesSync();
      String row(String stem) =>
          csv.singleWhere((l) => l.startsWith(p.join('recordings', stem)));
      expect(row('old'), contains(',510.000,1510.000,2510.000,'));
      expect(row('filtered'), contains(',510.000,2510.000,3510.000,'));
      final metadata =
          jsonDecode(
                File(
                  p.join(out.path, 'measures.metadata.json'),
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      for (final r in (metadata['recordings'] as List).cast<Map>()) {
        final on = r['display_name'] == 'filtered';
        final parameters = r['formant_analysis']['parameters'] as Map;
        expect(parameters['bandwidth_filter'], on);
        expect(parameters['max_bandwidth_hz'], on ? 400 : null);
        expect(r['analysis_settings']['formantBandwidthFilter'], on);
      }
      await finish(tester);
    });

    testWidgets('intervals past the end of a recording are not measured', (
      tester,
    ) async {
      bridge.readTextGrid = (_) => textGrid(['phones'], xmax: 5.86);
      await add(tester, 'A', stem: 'a', grid: true);
      picker.saveTo = p.join(out.path, 'measures.csv');
      await start(tester, platform: TargetPlatform.linux);
      await measure(tester);
      await tester.tap(find.text('Measure library'));
      await report(tester);
      await tester.tap(find.text('Export results'));
      await snack(tester, 'Exported 0 rows');
      expect(File(picker.saveTo!).readAsLinesSync(), hasLength(1));
      final metadata = File(p.join(out.path, 'measures.metadata.json'));
      expect(
        jsonDecode(metadata.readAsStringSync())['recordings'][0],
        containsPair('intervals_outside_recording', 1),
      );
      await finish(tester);
    });

    testWidgets('choosing another tier measures every recording that has it', (
      tester,
    ) async {
      await add(tester, 'A', stem: 'a', grid: true);
      await add(tester, 'B', stem: 'b', grid: true);
      await start(tester);
      await measure(tester);
      await tester.tap(find.text('phones'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('words').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Measure library'));
      await report(tester);
      expect(
        find.textContaining('2 rows from 2 recordings; 0 recordings excluded'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Library measurement report'), findsNothing);
      await finish(tester);
    });

    testWidgets('exclusions are reported and pitch corrections applied', (
      tester,
    ) async {
      bridge.readTextGrid = (path) {
        final name = p.basename(path);
        if (name.startsWith('twice')) return textGrid(['phones', 'phones']);
        if (name.startsWith('blank')) return textGrid(['phones'], label: '');
        if (name.startsWith('broken')) throw const FormatException('torn');
        return textGrid(['phones']);
      };
      await add(tester, 'Twice', stem: 'twice', grid: true);
      await add(tester, 'Blank', stem: 'blank', grid: true);
      await add(tester, 'Broken', stem: 'broken', grid: true);
      await add(tester, 'Edited', stem: 'edited', grid: true, edits: true);
      picker.saveTo = p.join(out.path, 'measures.csv');
      await start(tester, platform: TargetPlatform.linux);
      await measure(tester);
      await tester.tap(find.text('Measure library'));
      await report(tester);
      expect(
        find.textContaining('1 row from 1 recording; 3 recordings excluded'),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'Twice: More than one interval tier named “phones”',
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining('Blank: No labelled intervals on the tier'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Broken: Could not be measured: torn'),
        findsOneWidget,
      );
      await tester.tap(find.text('Export results'));
      await snack(tester, 'Exported 1 row from 1 recording');
      final csv = File(picker.saveTo!).readAsLinesSync();
      expect(csv.first.split(',').last, 'f0_edited_frames');
      expect(csv[1], contains(p.join('recordings', 'edited.wav')));
      final metadata =
          jsonDecode(
                File(
                  p.join(out.path, 'measures.metadata.json'),
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      final records = {
        for (final r in (metadata['recordings'] as List).cast<Map>())
          r['display_name']: r['status'],
      };
      expect(records, {
        'Twice': 'ambiguous_tier',
        'Blank': 'no_labelled_intervals',
        'Broken': 'error',
        'Edited': 'exported',
      });
      await finish(tester);
    });

    testWidgets('a library without interval tiers says so', (tester) async {
      bridge.readTextGrid = (_) => textGrid([]);
      await add(tester, 'Points', grid: true);
      await start(tester);
      await menu(tester, 'Export measurements (library)');
      await report(tester);
      expect(
        find.textContaining('Points: No interval tier to measure'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await finish(tester);
    });

    testWidgets('a failed write of the results is reported', (tester) async {
      await add(tester, 'A', stem: 'a', grid: true);
      picker.saveTo = p.join(out.path, 'missing', 'measures.csv');
      await start(tester, platform: TargetPlatform.linux);
      await measure(tester);
      await tester.tap(find.text('Measure library'));
      await report(tester);
      await tester.tap(find.text('Export results'));
      await snack(tester, 'Export failed: ');
      await finish(tester);
    });

    testWidgets('pitch corrections made at other settings exclude the '
        'recording', (tester) async {
      bridge.parsePitchEdits = (_) => rust.PitchEditsData(
        timeStepS: 0.01,
        f0MinHz: 100,
        f0MaxHz: 600,
        timesS: Float64List.fromList([0.25]),
        f0Hz: Float64List.fromList([0]),
      );
      await add(tester, 'A', stem: 'a', grid: true, edits: true);
      await start(tester);
      await measure(tester);
      await tester.tap(find.text('Measure library'));
      await report(tester);
      expect(
        find.textContaining('0 rows from 0 recordings; 1 recording excluded'),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'Resolve the saved pitch corrections before exporting measurements.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await finish(tester);
    });
  });
}
