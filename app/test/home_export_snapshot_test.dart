import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/l10n/app_localizations.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/analysis/pitch_edits.dart' as pe;
import 'package:openphon/src/audio/playback_service.dart';
import 'package:openphon/src/data/app_prefs.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/rust/api/core.dart' as rust;
import 'package:openphon/src/rust/frb_generated.dart';
import 'package:openphon/src/ui/home_page.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:record_platform_interface/record_platform_interface.dart';

import 'analysis_harness.dart' hide FakeSound;
import 'support/fake_platforms.dart';
import 'support/fake_rust.dart';

// Exports while the open editor has pending saves. Real controller, files and
// database; the native bridge and the plugins are replaced.

class _Session extends AnalysisController {
  _Session(super.recording, {super.onSaveSettings, super.writePitchEdits})
    : super(
        trackLoader: FakeTrackLoader(
          f0: candidates(
            times: frameTimes(9, start: 0.1, step: 0.1),
            f0: List.filled(9, 200),
          ),
        ),
      );

  final _playback = FakePlayback();
  @override
  PlaybackService get playback => _playback;
  @override
  void requestEnvelope(int buckets) {}
  @override
  void requestSpectrogram(int px) {}
}

/// These tests need only bounds and labels.
String _encodeGrid(rust.TextGridData g) => jsonEncode([
  for (final t in g.tiers)
    {'name': t.name, 'xmins': t.xmins, 'xmaxs': t.xmaxs, 'texts': t.texts},
]);

rust.TextGridData _decodeGrid(String text) => rust.TextGridData(
  xmin: 0,
  xmax: 1,
  tiers: [
    for (final t in (jsonDecode(text) as List).cast<Map<String, dynamic>>())
      rust.TextGridTierData(
        isPoint: false,
        name: t['name'] as String,
        xmin: 0,
        xmax: 1,
        xmins: Float64List.fromList((t['xmins'] as List).cast<double>()),
        xmaxs: Float64List.fromList((t['xmaxs'] as List).cast<double>()),
        texts: (t['texts'] as List).cast<String>(),
      ),
  ],
);

String _encodeEdits(rust.PitchEditsData d) => jsonEncode({
  'step': d.timeStepS,
  'floor': d.f0MinHz,
  'ceiling': d.f0MaxHz,
  'times': d.timesS,
  'f0': d.f0Hz,
});

rust.PitchEditsData _decodeEdits(String text) {
  final d = jsonDecode(text) as Map<String, dynamic>;
  return rust.PitchEditsData(
    timeStepS: d['step'] as double,
    f0MinHz: d['floor'] as double,
    f0MaxHz: d['ceiling'] as double,
    timesS: Float64List.fromList((d['times'] as List).cast<double>()),
    f0Hz: Float64List.fromList((d['f0'] as List).cast<double>()),
  );
}

const insertBoundary = 'Insert boundary at cursor (Enter)';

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

  /// Holds the writes of pitch corrections until completed.
  Completer<void>? pitchGate;

  /// Holds the writes of analysis settings; an error makes the save fail.
  Completer<void>? settingsGate;
  final sessions = <_Session>[];

  String lib(String rel) => p.join(root.path, rel);
  _Session session() => sessions.last;

  setUpAll(() async {
    bridge = installFakeRust();
    await rootBundle.loadString('pubspec.yaml');
  });
  tearDownAll(RustLib.dispose);

  setUp(() async {
    bridge.reset();
    bridge.wavInfo = wavInfoFromHeader;
    bridge.loadSound = (_) => FakeSound();
    bridge.readTextGrid = (path) => _decodeGrid(File(path).readAsStringSync());
    bridge.writeTextGrid = (path, data) =>
        File(path).writeAsStringSync(_encodeGrid(data));
    bridge.parsePitchEdits = _decodeEdits;
    bridge.formatPitchEdits = _encodeEdits;
    bridge.f0Track = (_) =>
        f0Data(frameTimes(9, start: 0.1, step: 0.1), List.filled(9, 200));
    bridge.intensityTrack = (_) => intensityData([0.25, 0.75], [60, 62]);
    bridge.formantTrack = (_) => formantData(
      [0.25, 0.75],
      [
        [500, 1500, 2500],
        [510, 1510, 2510],
      ],
    );
    root = await Directory.systemTemp.createTemp('openphon_snapshot_');
    await Directory(lib('recordings')).create();
    out = await Directory(p.join(root.path, 'out')).create();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    pitchGate = null;
    settingsGate = null;
    sessions.clear();
    previousDirectories = PathProviderPlatform.instance;
    previousRecorder = RecordPlatform.instance;
    previousPicker = FileSelectorPlatform.instance;
    PathProviderPlatform.instance = FakeDirectories(root.path);
    RecordPlatform.instance = recorder = FakeRecorder();
    FileSelectorPlatform.instance = picker = FakePicker();
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    await recorder.states.close();
    PathProviderPlatform.instance = previousDirectories;
    RecordPlatform.instance = previousRecorder;
    FileSelectorPlatform.instance = previousPicker;
    await db.close();
    await root.delete(recursive: true);
  });

  Future<void> add(WidgetTester tester, String name) =>
      tester.runAsync(() async {
        await File(
          lib('recordings/$name.wav'),
        ).writeAsBytes(silentWav(frames: 16000));
        await File(
          lib('recordings/$name.TextGrid'),
        ).writeAsString(_encodeGrid(textGrid(['phones'])));
        await db.addRecording(
          RecordingsCompanion.insert(
            name: name,
            relativePath: p.join('recordings', '$name.wav'),
            createdAt: DateTime(2026),
            durationMs: const Value(1000),
            sampleRate: 16000,
          ),
        );
      });

  /// Opens the tablet layout with [name] in the editor.
  Future<void> open(WidgetTester tester, String name) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    setWindowSize(tester, const Size(1400, 900));
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomePage(
          db: db,
          prefs: AppPrefs(fileOverride: File(lib('prefs.json'))),
          controllerFactory: (r) {
            final c = _Session(
              r,
              onSaveSettings: (id, json) async {
                await settingsGate?.future;
                await db.updateAnalysisSettings(id, json);
              },
              writePitchEdits: (path, data) async {
                await pitchGate?.future;
                await pe.writePitchEdits(path, data);
              },
            );
            sessions.add(c);
            return c;
          },
        ),
      ),
    );
    await pumpUntil(tester, () => find.text(name).evaluate().isNotEmpty);
    await tester.tap(find.text(name));
    await pumpUntil(
      tester,
      () =>
          sessions.isNotEmpty &&
          session().isOpen &&
          session().pitchReady &&
          !session().tracksLoading,
    );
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

  Future<void> settleIo(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 40));
    }
  }

  Future<void> snack(WidgetTester tester, String text) =>
      pumpUntil(tester, () => find.textContaining(text).evaluate().isNotEmpty);

  /// Unvoices 0.2-0.4 s; the write waits for [pitchGate].
  void unvoiceSelection() {
    session().setSelection(const TimeSelection(0.15, 0.45));
    expect(session().pitchUnvoice(), isTrue);
  }

  String editorGrid() => _encodeGrid(session().annotation!.doc.toTextGrid());

  /// A boundary by key and by button, an undo and another recording.
  Future<void> tryToEdit(WidgetTester tester) async {
    session().setCursor(0.5);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    session().setCursor(0.7);
    await tester.pump();
    for (final tool in [insertBoundary, 'Undo (Ctrl+Z)']) {
      if (find.byTooltip(tool).evaluate().isEmpty) continue;
      await tester.tap(find.byTooltip(tool), warnIfMissed: false);
    }
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    if (find.text('other').evaluate().isNotEmpty) {
      await tester.tap(find.text('other'), warnIfMissed: false);
      await tester.pump();
    }
  }

  /// Inserts a boundary once the message over the toolbar has gone.
  Future<void> expectEditable(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await openTab(tester, 'Annotate');
    session().setCursor(0.5);
    await tester.pump();
    final before = editorGrid();
    await tester.tap(find.byTooltip(insertBoundary));
    await tester.pump();
    expect(editorGrid(), isNot(before));
    expect(session().annotation!.dirty, isTrue);
  }

  Map<String, String> archived(String path) => {
    for (final f
        in ZipDecoder().decodeBytes(File(path).readAsBytesSync()).files)
      if (!f.name.endsWith('.wav')) f.name: utf8.decode(f.content),
  };

  String only(Map<String, String> files, String suffix) =>
      files.entries.singleWhere((e) => e.key.endsWith(suffix)).value;

  testWidgets('a backup includes a pending pitch correction', (tester) async {
    await add(tester, 'take');
    await open(tester, 'take');
    pitchGate = Completer();
    session().pitchEditMode = true;
    unvoiceSelection();
    picker.saveTo = p.join(out.path, 'backup.zip');
    await menu(tester, 'Back up library…');
    await settleIo(tester);
    await tryToEdit(tester);
    pitchGate!.complete();
    await snack(tester, 'Backed up 1 recording');

    final files = archived(picker.saveTo!);
    expect(session().annotation!.dirty, isFalse);
    expect(only(files, '.TextGrid'), editorGrid());
    expect(
      only(files, '.pitchedits.csv'),
      _encodeEdits(session().pitchEditor!.toData()),
    );
    expect(session().pitchEditor!.isEmpty, isFalse);

    await expectEditable(tester);
    await finish(tester);
  });

  testWidgets('a backup includes a pending settings save', (tester) async {
    await add(tester, 'take');
    await add(tester, 'other');
    await open(tester, 'take');
    settingsGate = Completer();
    unawaited(
      session().applySettings(session().settings.copyWith(dynamicRangeDb: 50)),
    );
    picker.saveTo = p.join(out.path, 'backup.zip');
    await menu(tester, 'Back up library…');
    await settleIo(tester);
    await tryToEdit(tester);
    settingsGate!.complete();
    await snack(tester, 'Backed up 2 recordings');

    expect(sessions, hasLength(1));
    expect(session().annotation!.dirty, isFalse);
    final manifest = archived(picker.saveTo!)['manifest.json']!;
    expect(manifest, contains('50'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('other'));
    await pumpUntil(tester, () => sessions.length == 2);
    await finish(tester);
  });

  testWidgets('measurements and their metadata describe the state of the '
      'editor', (tester) async {
    await add(tester, 'take');
    await open(tester, 'take');
    pitchGate = Completer();
    session().pitchEditMode = true;
    unvoiceSelection();
    picker.saveTo = p.join(out.path, 'measures.csv');
    await menu(tester, 'Export measurements (library)');
    await settleIo(tester);
    await tryToEdit(tester);
    pitchGate!.complete();
    await pumpUntil(
      tester,
      () => find.text('Choose an interval tier').evaluate().isNotEmpty,
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Measure library'));
    await pumpUntil(
      tester,
      () => find.text('Library measurement report').evaluate().isNotEmpty,
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Export results'));
    await snack(tester, 'Exported 1 row from 1 recording');

    expect(session().annotation!.dirty, isFalse);
    final intervals = session().annotation!.doc.toTextGrid().tiers.single;
    expect(intervals.texts, hasLength(1));
    final csv = File(picker.saveTo!).readAsLinesSync();
    expect(csv, hasLength(2));
    // Three of the nine frames are unvoiced by hand.
    expect(csv.first.split(',').last, 'f0_edited_frames');
    expect(csv[1].split(',').last, '3');
    expect(
      File(lib('recordings/take.pitchedits.csv')).readAsStringSync(),
      _encodeEdits(session().pitchEditor!.toData()),
    );

    await expectEditable(tester);
    await finish(tester);
  });

  testWidgets('a failed save stops the backup', (tester) async {
    await add(tester, 'take');
    await open(tester, 'take');
    settingsGate = Completer();
    unawaited(
      session().applySettings(session().settings.copyWith(dynamicRangeDb: 50)),
    );
    picker.saveTo = p.join(out.path, 'backup.zip');
    await menu(tester, 'Back up library…');
    await settleIo(tester);
    settingsGate!.completeError(StateError('read-only'));
    await snack(tester, 'Save failed: read-only');
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(out.listSync(), isEmpty);

    await expectEditable(tester);
    await finish(tester);
  });

  testWidgets('no backup while the open recording changes', (tester) async {
    await add(tester, 'take');
    await add(tester, 'other');
    await open(tester, 'take');
    pitchGate = Completer();
    unvoiceSelection();
    session().annotationSetLabel(0, 0, false, 'changed');
    await tester.pump();
    await tester.tap(find.text('other'));
    await tester.pump();
    picker.saveTo = p.join(out.path, 'backup.zip');
    await menu(tester, 'Back up library…');
    await settleIo(tester);
    pitchGate!.complete();
    await pumpUntil(
      tester,
      () => find.text('Save annotation changes?').evaluate().isNotEmpty,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await pumpUntil(tester, () => sessions.length == 2);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(out.listSync(), isEmpty);
    expect(
      File(lib('recordings/take.TextGrid')).readAsStringSync(),
      contains('changed'),
    );

    await menu(tester, 'Back up library…');
    await snack(tester, 'Backed up 2 recordings');
    final files = archived(picker.saveTo!);
    expect(
      files.entries.where(
        (e) => e.key.endsWith('.TextGrid') && e.value.contains('changed'),
      ),
      hasLength(1),
    );
    await finish(tester);
  });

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

  String grid(String name) =>
      File(lib('recordings/$name.TextGrid')).readAsStringSync();
  File draft(String name) => File(lib('recordings/$name.draft.TextGrid'));

  void lifecycle(WidgetTester tester, List<AppLifecycleState> states) =>
      states.forEach(tester.binding.handleAppLifecycleStateChanged);

  group('annotation edits that were not saved', () {
    Future<void> editAndLeaveTheApp(WidgetTester tester) async {
      await open(tester, 'take');
      session().annotationSetLabel(0, 0, false, 'an hour of work');
      await tester.pump();
      lifecycle(tester, const [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);
      await settleIo(tester);
      expect(draft('take').readAsStringSync(), contains('an hour of work'));
      expect(grid('take'), isNot(contains('an hour of work')));
      lifecycle(tester, const [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);
      // Closed by the system.
      await finish(tester);
    }

    testWidgets('are offered again after the app was closed', (tester) async {
      await add(tester, 'take');
      await editAndLeaveTheApp(tester);
      await open(tester, 'take');
      await pumpUntil(
        tester,
        () => find.text('Recover unsaved changes?').evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Recover'));
      await settleIo(tester);
      expect(editorGrid(), contains('an hour of work'));
      expect(session().annotation!.dirty, isTrue);
      await tester.runAsync(session().saveAnnotation);
      await settleIo(tester);
      expect(grid('take'), contains('an hour of work'));
      expect(draft('take').existsSync(), isFalse);
      await finish(tester);
    });

    testWidgets('are forgotten when the user discards them', (tester) async {
      await add(tester, 'take');
      await editAndLeaveTheApp(tester);
      await open(tester, 'take');
      await pumpUntil(
        tester,
        () => find.text('Recover unsaved changes?').evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await settleIo(tester);
      expect(editorGrid(), isNot(contains('an hour of work')));
      expect(draft('take').existsSync(), isFalse);
      await finish(tester);
    });

    testWidgets('are written without waiting for the app to be left', (
      tester,
    ) async {
      await add(tester, 'take');
      await open(tester, 'take');
      session().annotationSetLabel(0, 0, false, 'quick');
      await tester.pump(AnalysisController.draftDelay);
      await settleIo(tester);
      expect(draft('take').readAsStringSync(), contains('quick'));
      await finish(tester);
    });

    testWidgets('leave no draft once undone', (tester) async {
      await add(tester, 'take');
      await open(tester, 'take');
      session().annotationSetLabel(0, 0, false, 'by mistake');
      await tester.pump(AnalysisController.draftDelay);
      await settleIo(tester);
      expect(draft('take').existsSync(), isTrue);
      session().annotationUndo();
      await settleIo(tester);
      expect(draft('take').existsSync(), isFalse);
      session().annotationRedo();
      await tester.pump(AnalysisController.draftDelay);
      await settleIo(tester);
      expect(draft('take').readAsStringSync(), contains('by mistake'));
      await finish(tester);
    });

    testWidgets('are saved before the pair is exported', (tester) async {
      await add(tester, 'take');
      picker.directory = out.path;
      await open(tester, 'take');
      session().annotationSetLabel(0, 0, false, 'corrected');
      await tester.pump();
      await tileAction(tester, 'take', 'Export WAV + TextGrid…');
      await snack(tester, 'Exported take.wav + take.TextGrid');
      expect(
        File(p.join(out.path, 'take.TextGrid')).readAsStringSync(),
        contains('corrected'),
      );
      await finish(tester);
    });
  });

  testWidgets('a deleted recording leaves no files', (tester) async {
    await add(tester, 'take');
    await add(tester, 'other');
    await open(tester, 'take');
    pitchGate = Completer();
    unvoiceSelection();
    session().annotationSetLabel(0, 0, false, 'unsaved');
    await tester.pump(AnalysisController.draftDelay);
    await settleIo(tester);
    await tileAction(tester, 'take', 'Delete');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await settleIo(tester);
    pitchGate!.complete();
    await pumpUntil(tester, () => find.text('take').evaluate().isEmpty);
    await settleIo(tester);
    expect(
      Directory(lib('recordings')).listSync().map((f) => p.basename(f.path)),
      unorderedEquals(['other.wav', 'other.TextGrid']),
    );
    await finish(tester);
  });

  testWidgets('an unreadable TextGrid is replaced only after asking', (
    tester,
  ) async {
    await add(tester, 'take');
    final before = grid('take');
    bridge.readTextGrid = (_) => throw StateError('unterminated string');
    await open(tester, 'take');
    await settleIo(tester);
    expect(find.textContaining('could not be read'), findsOneWidget);
    await openTab(tester, 'Annotate');
    await tester.tap(find.byTooltip('TextGrid'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New TextGrid'));
    await tester.pumpAndSettle();
    expect(find.textContaining('openphon could not read'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(session().annotation, isNull);
    expect(grid('take'), before);
    await finish(tester);
  });
}
