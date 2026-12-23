import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide Interval;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/analysis/analysis_settings.dart';
import 'package:openphon/src/annotation/annotation_editor.dart';
import 'package:openphon/src/annotation/annotation_model.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/rust/api/core.dart' as rust;
import 'package:openphon/src/rust/frb_generated.dart';
import 'package:openphon/src/version.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'analysis_harness.dart';
import 'support/fake_platforms.dart' show chooseShare;

class _Picker extends FileSelectorPlatform {
  XFile? open;
  Object? openError;
  String? savePath;
  final saveRequests = <({String? name, List<XTypeGroup>? types})>[];

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    if (openError != null) throw openError!;
    return open;
  }

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    saveRequests.add((name: options.suggestedName, types: acceptedTypeGroups));
    return savePath == null ? null : FileSaveLocation(savePath!);
  }
}

class _Core extends RustLibApi {
  final writes = <String>[];
  rust.TextGridData? grid;

  @override
  Future<void> crateApiCoreWriteTextGrid({
    required String path,
    required rust.TextGridData data,
  }) async {
    if (path.contains('read-only')) throw const FileSystemException('denied');
    writes.add(path);
  }

  @override
  Future<rust.TextGridData> crateApiCoreReadTextGrid({
    required String path,
  }) async {
    final g = grid;
    if (g == null) throw const FormatException('not a TextGrid');
    return g;
  }

  @override
  String crateApiCoreCoreVersion() => 'core-test';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Directories extends PathProviderPlatform {
  _Directories(this.path);
  final String path;
  @override
  Future<String> getTemporaryPath() async => path;
}

rust.TextGridData _grid(
  String tier,
  List<(double, double, String)> ivs, {
  double xmax = 1,
}) => rust.TextGridData(
  xmin: 0,
  xmax: xmax,
  tiers: [
    rust.TextGridTierData(
      isPoint: false,
      name: tier,
      xmin: 0,
      xmax: xmax,
      xmins: Float64List.fromList([for (final iv in ivs) iv.$1]),
      xmaxs: Float64List.fromList([for (final iv in ivs) iv.$2]),
      texts: [for (final iv in ivs) iv.$3],
    ),
  ],
);

/// Lets real file I/O finish, until [done] holds.
Future<void> _settle(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
  expect(done(), isTrue);
}

/// One frame where the filter drops F2 and moves F3 down.
class _FilteringLoader extends FakeTrackLoader {
  _FilteringLoader()
    : super(
        f0: candidates(times: [0.5], f0: [100]),
        intensityTrack: intensityData([0.5], [60]),
      );

  @override
  Future<rust.FormantTrackData> formants(AnalysisSettings settings) async =>
      formantData(
        [0.5],
        [
          settings.formantMaxBandwidthHz == null
              ? [500, 1500, 2500]
              : [500, 2500, 0],
        ],
      );
}

void main() {
  late AppDatabase db;
  late _Picker picker;
  late FileSelectorPlatform originalPicker;
  late _Core core;
  late Directory tmp;
  late PathProviderPlatform originalDirectories;
  const shareChannel = MethodChannel('dev.fluttercommunity.plus/share');

  // The pubspec is cached here, outside the fake zone of any test.
  setUpAll(() async {
    RustLib.initMock(api: core = _Core());
    await rootBundle.loadString('pubspec.yaml');
  });
  tearDownAll(RustLib.dispose);

  setUp(() async {
    // A string cached by an earlier test never arrives in the next one.
    rootBundle.clear();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    originalPicker = FileSelectorPlatform.instance;
    FileSelectorPlatform.instance = picker = _Picker();
    tmp = await Directory.systemTemp.createTemp('openphon_analysis_export_');
    originalDirectories = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Directories(tmp.path);
    core.writes.clear();
    core.grid = null;
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    FileSelectorPlatform.instance = originalPicker;
    PathProviderPlatform.instance = originalDirectories;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(shareChannel, null);
    await db.close();
    await tmp.delete(recursive: true);
  });

  Future<void> menu(WidgetTester tester, String item) async {
    await openTab(tester, 'Annotate');
    await tester.tap(find.byTooltip(RegExp('^TextGrid')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(item));
    await tester.pumpAndSettle();
  }

  group('desktop', () {
    testWidgets('a saved selection is named by recording and range', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final sound = FakeSound();
      final c = TestController(fakeSound: sound);
      await pumpAnalysisView(tester, c, db: db);
      c.setSelection(const TimeSelection(0.2, 0.4));
      await tester.pump();
      picker.savePath = '/out/clip.wav';
      await openTab(tester, 'Measure');
      await tester.tap(find.byTooltip('Save selection as WAV'));
      await tester.pumpAndSettle();
      // File systems reject the colon of "Session: 1".
      expect(picker.saveRequests.single.name, 'Session- 1_0.200-0.400s.wav');
      expect(picker.saveRequests.single.types!.single.extensions, ['wav']);
      expect(sound.rangeExports.single, (
        t0S: 0.2,
        t1S: 0.4,
        path: '/out/clip.wav',
      ));
      expect(find.text('Selection saved'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('a cancelled save dialog writes nothing', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final sound = FakeSound();
      final c = TestController(fakeSound: sound);
      await pumpAnalysisView(tester, c, db: db);
      c.setSelection(const TimeSelection(0.2, 0.4));
      await tester.pump();
      await openTab(tester, 'Measure');
      await tester.tap(find.byTooltip('Save selection as WAV'));
      await tester.pumpAndSettle();
      expect(sound.rangeExports, isEmpty);
      expect(find.byType(SnackBar), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('a failed selection export is reported', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final sound = FakeSound()..exportError = StateError('disk full');
      final c = TestController(fakeSound: sound);
      await pumpAnalysisView(tester, c, db: db);
      c.setSelection(const TimeSelection(0.2, 0.4));
      await tester.pump();
      picker.savePath = '/out/clip.wav';
      await openTab(tester, 'Measure');
      await tester.tap(find.byTooltip('Save selection as WAV'));
      await tester.pumpAndSettle();
      expect(find.text('Export failed: disk full'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('an exported TextGrid leaves the unsaved mark', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final c = TestController();
      await pumpAnalysisView(tester, c, db: db);
      c.newAnnotation();
      await tester.pump();
      picker.savePath = '/out/grid.TextGrid';
      await menu(tester, 'Export TextGrid…');
      expect(picker.saveRequests.single.name, 'Session- 1.TextGrid');
      expect(core.writes, ['/out/grid.TextGrid']);
      expect(find.text('TextGrid exported'), findsOneWidget);
      expect(c.annotation!.dirty, isTrue);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('a failed TextGrid export is reported', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final c = TestController();
      await pumpAnalysisView(tester, c, db: db);
      c.newAnnotation();
      await tester.pump();
      picker.savePath = '/read-only/grid.TextGrid';
      await menu(tester, 'Export TextGrid…');
      expect(find.textContaining('Export failed:'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });
  });

  testWidgets('Android shares the selection as a WAV', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final shared = Completer<Map<Object?, Object?>>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(shareChannel, (call) async {
          shared.complete(call.arguments as Map<Object?, Object?>);
          return 'dev.fluttercommunity.plus/share/unavailable';
        });
    final sound = FakeSound();
    final c = TestController(fakeSound: sound);
    await pumpAnalysisView(tester, c, db: db);
    c.setSelection(const TimeSelection(0.2, 0.4));
    await tester.pump();
    await openTab(tester, 'Measure');
    await tester.tap(find.byTooltip('Save selection as WAV'));
    await chooseShare(tester);
    await _settle(tester, () => shared.isCompleted);
    final args = await shared.future;
    final path = sound.rangeExports.single.path;
    expect(path, startsWith('${tmp.path}/openphon_export_'));
    expect(path, endsWith('/Session- 1_0.200-0.400s.wav'));
    expect((args['paths'] as List).single, path);
    expect((args['mimeTypes'] as List).single, 'audio/x-wav');
    expect(picker.saveRequests, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = null;
  });

  group('import', () {
    testWidgets('a cancelled picker changes nothing', (tester) async {
      final c = TestController();
      await pumpAnalysisView(tester, c, db: db);
      await menu(tester, 'Import TextGrid…');
      expect(c.annotation, isNull);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a picker failure is reported', (tester) async {
      picker.openError = PlatformException(code: 'provider_unavailable');
      final c = TestController();
      await pumpAnalysisView(tester, c, db: db);
      await menu(tester, 'Import TextGrid…');
      expect(find.textContaining('Import failed:'), findsOneWidget);
    });

    testWidgets('replacing a loaded grid asks first', (tester) async {
      picker.open = XFile.fromData(Uint8List(0), name: 'other.TextGrid');
      core.grid = _grid('words', [(0, 1, 'hello')]);
      final c = TestController();
      await pumpAnalysisView(tester, c, db: db);
      c.newAnnotation();
      final before = c.annotation;
      await tester.pump();
      await menu(tester, 'Import TextGrid…');
      expect(find.text('Replace current TextGrid?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(c.annotation, same(before));
    });

    testWidgets('an imported grid is saved beside the recording and loaded', (
      tester,
    ) async {
      picker.open = XFile.fromData(
        Uint8List.fromList('grid'.codeUnits),
        name: 'other.TextGrid',
      );
      core.grid = _grid('words', [(0, 0.4, 'hel'), (0.4, 1, 'lo')]);
      final written = <String>[];
      var saved = 0;
      final c = TestController(
        writeAnnotation: ({required path, required data}) async =>
            written.add(path),
      );
      await pumpAnalysisView(
        tester,
        c,
        db: db,
        onAnnotationSaved: () => saved++,
      );
      await menu(tester, 'Import TextGrid…');
      await _settle(
        tester,
        () => find.text('TextGrid imported').evaluate().isNotEmpty,
      );
      final tier = c.annotation!.doc.tiers.single as IntervalTierModel;
      expect(tier.name, 'words');
      expect([for (final iv in tier.intervals) iv.text], ['hel', 'lo']);
      expect(written, ['session.TextGrid']);
      expect(saved, 1);
      expect(find.text('TextGrid imported'), findsOneWidget);
    });

    testWidgets('a TextGrid longer than the recording needs confirmation', (
      tester,
    ) async {
      picker.open = XFile.fromData(
        Uint8List.fromList('grid'.codeUnits),
        name: 'longer.TextGrid',
      );
      core.grid = _grid('words', [
        (0, 1, 'in'),
        (1, 5.861, 'out'),
      ], xmax: 5.861);
      final written = <String>[];
      final c = TestController(
        openDurationS: 2.861,
        writeAnnotation: ({required path, required data}) async =>
            written.add(path),
      );
      await pumpAnalysisView(tester, c, db: db);
      Future<void> answer(String button) async {
        await menu(tester, 'Import TextGrid…');
        await _settle(
          tester,
          () => find
              .text('TextGrid longer than the recording')
              .evaluate()
              .isNotEmpty,
        );
        expect(
          find.textContaining('ends at 5.86 s and the recording at 2.86 s'),
          findsOneWidget,
        );
        await tester.tap(find.text(button));
        await tester.pumpAndSettle();
      }

      await answer('Cancel');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      expect(c.annotation, isNull);
      expect(written, isEmpty);
      expect(find.byType(SnackBar), findsNothing);

      await answer('Import');
      await _settle(
        tester,
        () => find.text('TextGrid imported').evaluate().isNotEmpty,
      );
      expect(c.annotation!.doc.xmax, 5.861);
      expect(written, ['session.TextGrid']);
    });

    testWidgets('rounding in another program raises no question', (
      tester,
    ) async {
      picker.open = XFile.fromData(
        Uint8List.fromList('grid'.codeUnits),
        name: 'rounded.TextGrid',
      );
      core.grid = _grid('words', [(0, 1.005, 'a')], xmax: 1.005);
      final c = TestController();
      await pumpAnalysisView(tester, c, db: db);
      await menu(tester, 'Import TextGrid…');
      await _settle(
        tester,
        () => find.text('TextGrid imported').evaluate().isNotEmpty,
      );
      expect(c.annotation, isNotNull);
    });

    testWidgets('an unreadable grid is reported and nothing is replaced', (
      tester,
    ) async {
      picker.open = XFile.fromData(Uint8List(0), name: 'broken.TextGrid');
      final c = TestController();
      await pumpAnalysisView(tester, c, db: db);
      await menu(tester, 'Import TextGrid…');
      await _settle(
        tester,
        () => find.textContaining('not a valid').evaluate().isNotEmpty,
      );
      expect(find.text('The file is not a valid TextGrid.'), findsOneWidget);
      expect(c.annotation, isNull);
    });
  });

  testWidgets(
    'the bandwidth filter reaches readout, measurements and metadata',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final wav = File('${tmp.path}/session.wav')..writeAsStringSync('audio');
      final c = TestController(
        wavPath: wav.path,
        trackLoader: _FilteringLoader(),
      );
      await pumpAnalysisView(tester, c, db: db);
      c.newAnnotation();
      c.annotationSetLabel(0, 0, false, 'a');
      await openTab(tester, 'Measure');
      for (final on in [false, true]) {
        await c.applySettings(c.settings.copyWith(formantBandwidthFilter: on));
        c.setCursor(0.5);
        await tester.pump();
        final f2 = on ? 2500.0 : 1500.0;
        expect(c.formantsAt(0.5)[1], f2);
        expect(find.text('F2 ${f2.round()} Hz'), findsOneWidget);
        final out = File('${tmp.path}/$on.csv');
        final meta = File('${out.path}.metadata.json');
        picker.savePath = out.path;
        await tester.tap(find.byTooltip('Export measurements…'));
        await _settle(tester, () => meta.existsSync() && meta.lengthSync() > 0);
        await tester.pumpAndSettle();
        expect(out.readAsLinesSync()[1], contains(',$f2'));
        final rec = jsonDecode(meta.readAsStringSync())['recordings'][0] as Map;
        final parameters = rec['formant_analysis']['parameters'] as Map;
        expect(parameters['bandwidth_filter'], on);
        expect(parameters['max_bandwidth_hz'], on ? 400 : null);
        expect(rec['analysis_settings']['formantBandwidthFilter'], on);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets('measurements export the displayed track and edited annotation', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final wav = File('${tmp.path}/session.wav')..writeAsStringSync('audio');
    final times = frameTimes(10, start: 0.05, step: 0.1);
    final c = TestController(
      wavPath: wav.path,
      trackLoader: FakeTrackLoader(
        f0: candidates(
          times: times,
          f0: [100, 110, 120, 130, 140, 200, 210, 220, 230, 240],
        ),
        intensityTrack: intensityData(times, [
          for (var i = 0; i < 10; i++) i < 5 ? 60 : 70,
        ]),
        formantTrack: formantData(times, [
          for (var i = 0; i < 10; i++)
            [500.0 + 10 * i, 1500.0 + 10 * i, 2500.0 + 10 * i],
        ]),
      ),
    );
    await pumpAnalysisView(tester, c, db: db);
    c.newAnnotation();
    c.setCursor(0.5);
    c.annotationInsertAtCursor();
    c.annotationSetLabel(0, 0, false, 'a');
    c.annotationSetLabel(0, 1, false, 'b');
    // Unvoice the last frame (0.95 s).
    c.setSelection(const TimeSelection(0.9, 1.0));
    expect(c.pitchUnvoice(), isTrue);
    await tester.pump();
    picker.savePath = '${tmp.path}/out.csv';
    await openTab(tester, 'Measure');
    await tester.tap(find.byTooltip('Export measurements…'));
    await tester.pumpAndSettle();
    await _settle(
      tester,
      () => find
          .text('Exported measurements for 2 intervals')
          .evaluate()
          .isNotEmpty,
    );

    expect(picker.saveRequests.single.name, 'Session- 1_measures.csv');

    // a: frames 0.05..0.45 s; b: 0.55..0.95 s with 0.95 unvoiced. Formants from
    // the frames nearest 0.25 and 0.75 s.
    final csv = File('${tmp.path}/out.csv').readAsLinesSync();
    expect(csv, hasLength(3));
    expect(csv.first, endsWith(',f0_edited_frames'));
    expect(
      csv[1],
      'phones,a,0.000000,0.500000,0.500000,120.000,120.000,'
      '520.000,1520.000,2520.000,60.000,5,5,5,0',
    );
    expect(
      csv[2],
      'phones,b,0.500000,1.000000,0.500000,215.000,215.000,'
      '570.000,1570.000,2570.000,70.000,5,4,5,1',
    );

    final meta =
        jsonDecode(File('${tmp.path}/out.csv.metadata.json').readAsStringSync())
            as Map<String, dynamic>;
    expect(meta['tier'], 'phones');
    final build = RegExp(
      r'^version:.*\+(\d+)',
      multiLine: true,
    ).firstMatch(File('pubspec.yaml').readAsStringSync())![1];
    expect(meta['software']['version'], '$releaseVersion+$build');
    final rec = (meta['recordings'] as List).single as Map<String, dynamic>;
    expect(rec['status'], 'measured');
    expect(rec['rows'], 2);
    expect(rec['settings_origin'], 'active_recording');
    expect(rec['core_version'], 'core-test');
    expect(
      rec['sources']['wav']['sha256'],
      sha256.convert(utf8.encode('audio')).toString(),
    );
    expect(rec['annotation_snapshot'], {
      'tier': 'phones',
      'intervals': [
        {'tmin_s': 0.0, 'tmax_s': 0.5, 'label': 'a'},
        {'tmin_s': 0.5, 'tmax_s': 1.0, 'label': 'b'},
      ],
    });
    final corrections = rec['pitch_corrections'] as Map<String, dynamic>;
    expect(corrections['floor_hz'], 75.0);
    expect(corrections['ceiling_hz'], 600.0);
    expect(corrections['f0_hz'], [0.0]);
    expect((corrections['time_s'] as List).single, closeTo(0.95, 1e-9));
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('nothing is measured past the end of the audio', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final wav = File('${tmp.path}/session.wav')..writeAsStringSync('audio');
    final times = frameTimes(10, start: 0.05, step: 0.1);
    final c = TestController(
      wavPath: wav.path,
      trackLoader: FakeTrackLoader(
        f0: candidates(times: times, f0: List.filled(10, 100)),
        intensityTrack: intensityData(times, List.filled(10, 60)),
        formantTrack: formantData(times, List.filled(10, [500, 1500, 2500])),
      ),
    );
    await pumpAnalysisView(tester, c, db: db);
    c.annotation = AnnotationEditor(
      const AnnotationDoc(
        xmin: 0,
        xmax: 3,
        tiers: [
          IntervalTierModel(
            name: 'phones',
            intervals: [
              Interval(0, 0.5, 'a'),
              Interval(0.5, 1.8, 'half in'),
              Interval(1.8, 3, 'out'),
            ],
          ),
        ],
      ),
    );
    c.notifyListeners();
    await tester.pump();
    picker.savePath = '${tmp.path}/out.csv';
    await openTab(tester, 'Measure');
    await tester.tap(find.byTooltip('Export measurements…'));
    await tester.pumpAndSettle();
    await _settle(
      tester,
      () => find
          .text(
            'Exported measurements for 1 interval. 2 intervals that go past '
            'the end of the recording were not measured.',
          )
          .evaluate()
          .isNotEmpty,
    );
    final csv = File('${tmp.path}/out.csv').readAsLinesSync();
    expect(csv, hasLength(2));
    expect(csv[1], startsWith('phones,a,0.000000,0.500000,'));
    expect(csv[0], endsWith(',f0_edited_frames'));
    expect(csv[1], endsWith(',0'));
    final meta =
        jsonDecode(File('${tmp.path}/out.csv.metadata.json').readAsStringSync())
            as Map<String, dynamic>;
    expect(meta['recordings'][0]['intervals_outside_recording'], 2);
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = null;
  });
}
