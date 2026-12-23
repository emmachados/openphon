import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart' hide Interval;
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/annotation/annotation_editor.dart';
import 'package:openphon/src/annotation/annotation_model.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/ui/analysis/analysis_view.dart';
import 'package:openphon/src/ui/analysis/overlay_painter.dart';
import 'package:openphon/src/ui/analysis/pitch_edit_bar.dart';
import 'package:openphon/src/ui/analysis/readout_panel.dart';
import 'package:openphon/src/ui/analysis/spectrogram_view.dart';
import 'package:openphon/src/ui/analysis/tier_view.dart';
import 'package:openphon/src/ui/analysis/transport_bar.dart';
import 'package:openphon/src/ui/analysis/voice_report_dialog.dart';

import 'analysis_harness.dart';

FakeTrackLoader _loader() => FakeTrackLoader(
  f0: candidates(times: frameTimes(5, step: 0.1), f0: List.filled(5, 200)),
  intensityTrack: intensityData(frameTimes(5, step: 0.1), List.filled(5, 60)),
  formantTrack: formantData(
    frameTimes(5, step: 0.1),
    List.generate(5, (_) => [500.0, 1500, 2500]),
  ),
);

Future<void> _exportMeasurements(WidgetTester tester) async {
  await openTab(tester, 'Measure');
  await tester.tap(find.byTooltip('Export measurements…'));
  await tester.pumpAndSettle();
}

Future<void> _menu(WidgetTester tester, String item) async {
  await openTab(tester, 'Annotate');
  await tester.tap(find.byTooltip(RegExp('^TextGrid')));
  await tester.pumpAndSettle();
  await tester.tap(find.text(item));
  await tester.pumpAndSettle();
}

/// The buttons of the settings form fit 480 px only with real fonts.
const _realisticText = 0.6;

AnalysisViewState _state(WidgetTester tester) =>
    tester.state<AnalysisViewState>(find.byType(AnalysisView));

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  testWidgets('shows a spinner until the recording has opened', (tester) async {
    final gate = Completer<void>();
    final c = TestController(openGate: gate, trackLoader: _loader());
    await pumpAnalysisView(tester, c, db: db);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(TransportBar), findsNothing);
    gate.complete();
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(TransportBar), findsOneWidget);
    expect(find.byType(ReadoutPanel), findsOneWidget);
  });

  testWidgets('an open failure replaces the workbench with the reason', (
    tester,
  ) async {
    final c = TestController(openError: StateError('not a WAV file'));
    await pumpAnalysisView(tester, c, db: db);
    expect(
      find.text('Could not open recording:\nnot a WAV file'),
      findsOneWidget,
    );
    expect(find.byType(TransportBar), findsNothing);
  });

  testWidgets('a thin progress bar shows while tracks are computed', (
    tester,
  ) async {
    final loader = _loader()..pitchGate = Completer<void>();
    await pumpAnalysisView(tester, TestController(trackLoader: loader), db: db);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    loader.pitchGate!.complete();
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  group('notices', () {
    testWidgets('a failed analysis can be retried', (tester) async {
      final loader = _loader()..pitchError = StateError('no frames');
      await pumpAnalysisView(
        tester,
        TestController(trackLoader: loader),
        db: db,
      );
      expect(find.text('Analysis failed: Pitch: no frames'), findsOneWidget);
      loader.pitchError = null;
      await tester.tap(find.widgetWithText(TextButton, 'Retry'));
      await tester.pump();
      expect(loader.pitchRequests, hasLength(2));
      expect(find.textContaining('Analysis failed'), findsNothing);
    });

    testWidgets('a failed settings save can be retried', (tester) async {
      var fail = true;
      final c = TestController(
        trackLoader: _loader(),
        onSaveSettings: (id, json) async {
          if (fail) throw StateError('read-only');
        },
      );
      await pumpAnalysisView(tester, c, db: db);
      await c.applySettings(c.settings.copyWith(dynamicRangeDb: 50));
      await tester.pump();
      expect(
        find.text('Analysis settings could not be saved: read-only'),
        findsOneWidget,
      );
      fail = false;
      await tester.tap(find.widgetWithText(TextButton, 'Retry'));
      await tester.pump();
      expect(find.textContaining('could not be saved'), findsNothing);
    });

    testWidgets('unreadable stored settings point to the settings sheet', (
      tester,
    ) async {
      final c = TestController(trackLoader: _loader())
        ..settingsReadError = const FormatException('bad json');
      await pumpAnalysisView(tester, c, db: db, textScale: _realisticText);
      expect(
        find.text('Saved analysis settings could not be read: bad json'),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(TextButton, 'Analysis settings'));
      await tester.pumpAndSettle();
      expect(find.text('Apply'), findsOneWidget);
    });

    testWidgets('a failed pitch-edit save offers Retry', (tester) async {
      final c = TestController(trackLoader: _loader());
      await pumpAnalysisView(tester, c, db: db);
      c.pitchEditsError = StateError('disk full');
      c.notifyListeners();
      await tester.pump();
      expect(
        find.text('Pitch edits could not be saved: disk full'),
        findsOneWidget,
      );
      expect(find.widgetWithText(TextButton, 'Retry'), findsOneWidget);
    });

    testWidgets('pitch edits at other settings show a notice', (tester) async {
      final c = TestController(trackLoader: _loader());
      await pumpAnalysisView(tester, c, db: db);
      c.storedPitchEdits = c.pitchEditor!.toData();
      c.pitchEditor = null;
      c.notifyListeners();
      await tester.pump();
      const blocked =
          'Resolve the saved pitch corrections before exporting measurements.';
      expect(find.text(blocked), findsOneWidget);
      expect(find.byType(PitchEditBar), findsNothing);
      await tester.tap(find.widgetWithText(TextButton, 'Edit F0'));
      await tester.pump();
      expect(c.pitchEditMode, isTrue);
      expect(find.byType(PitchEditBar), findsOneWidget);
      expect(find.text(blocked), findsNothing);
    });
  });

  group('breakpoints', () {
    for (final (name, window, expanded) in [
      ('phone', const Size(500, 900), false),
      ('tablet', const Size(1200, 900), true),
    ]) {
      testWidgets('$name: settings open as a '
          '${expanded ? 'dialog' : 'bottom sheet'}, applied changes reach '
          'the analysis', (tester) async {
        final loader = _loader();
        final c = TestController(trackLoader: loader);
        await pumpAnalysisView(
          tester,
          c,
          db: db,
          window: window,
          textScale: _realisticText,
        );
        expect(tester.takeException(), isNull);
        await tester.tap(find.byTooltip('Analysis settings'));
        await tester.pumpAndSettle();
        expect(find.byType(Dialog), expanded ? findsOneWidget : findsNothing);
        expect(
          find.byType(BottomSheet),
          expanded ? findsNothing : findsOneWidget,
        );
        final floor = find.widgetWithText(TextField, 'Floor');
        await tester.ensureVisible(floor);
        await tester.enterText(floor, '100');
        await tester.tap(find.text('Apply'));
        await tester.pumpAndSettle();
        expect(c.settings.pitchFloorHz, 100);
        expect(loader.pitchRequests.last.pitchFloorHz, 100);
      });
    }

    testWidgets('dismissing the settings changes nothing', (tester) async {
      final loader = _loader();
      final c = TestController(trackLoader: loader);
      await pumpAnalysisView(tester, c, db: db, textScale: _realisticText);
      await tester.tap(find.byTooltip('Analysis settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(c.settings.pitchFloorHz, 75);
      expect(loader.pitchRequests, hasLength(1));
    });
  });

  group('TextGrid', () {
    testWidgets('New creates an unsaved single-tier grid spanning the '
        'recording', (tester) async {
      final c = TestController(openDurationS: 2.5, trackLoader: _loader());
      await pumpAnalysisView(tester, c, db: db);
      expect(find.byType(TierView), findsOneWidget);
      await _menu(tester, 'New TextGrid');
      final doc = c.annotation!.doc;
      expect(doc.tiers.single.name, 'phones');
      expect(doc.xmin, 0);
      expect(doc.xmax, 2.5);
      expect(c.annotation!.dirty, isTrue);
    });

    testWidgets('New over an existing grid asks before replacing it', (
      tester,
    ) async {
      final c = TestController(trackLoader: _loader());
      await pumpAnalysisView(tester, c, db: db);
      c.newAnnotation();
      c.setCursor(0.4);
      c.annotationInsertAtCursor();
      final edited = c.annotation;
      await _menu(tester, 'New TextGrid');
      expect(find.text('Replace current TextGrid?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(c.annotation, same(edited));
      await _menu(tester, 'New TextGrid');
      await tester.tap(find.text('Replace'));
      await tester.pumpAndSettle();
      expect(c.annotation, isNot(same(edited)));
      expect(
        (c.annotation!.doc.tiers.single as IntervalTierModel).intervals,
        hasLength(1),
      );
    });

    testWidgets('Save writes beside the recording and reports the outcome', (
      tester,
    ) async {
      final writes = <String>[];
      var fail = false;
      var saved = 0;
      final c = TestController(
        trackLoader: _loader(),
        writeAnnotation: ({required path, required data}) async {
          if (fail) throw StateError('disk full');
          writes.add(path);
        },
      );
      await pumpAnalysisView(
        tester,
        c,
        db: db,
        onAnnotationSaved: () => saved++,
      );
      c.newAnnotation();
      await tester.pump();
      fail = true;
      await _menu(tester, 'Save TextGrid');
      expect(find.text('Save failed: disk full'), findsOneWidget);
      expect(c.annotation!.dirty, isTrue);
      expect(saved, 0);
      fail = false;
      ScaffoldMessenger.of(
        tester.element(find.byType(AnalysisView)),
      ).hideCurrentSnackBar();
      await tester.pumpAndSettle();
      await _menu(tester, 'Save TextGrid');
      expect(writes, ['session.TextGrid']);
      expect(find.text('TextGrid saved'), findsOneWidget);
      expect(c.annotation!.dirty, isFalse);
      expect(saved, 1);
    });
  });

  group('measurement export', () {
    Future<TestController> ready(WidgetTester tester, AnnotationDoc doc) async {
      final c = TestController(trackLoader: _loader());
      await pumpAnalysisView(tester, c, db: db);
      c.annotation = AnnotationEditor(doc);
      c.notifyListeners();
      await tester.pump();
      expect(c.measurementsReady, isTrue);
      return c;
    }

    testWidgets('needs an interval tier', (tester) async {
      await ready(
        tester,
        const AnnotationDoc(
          xmin: 0,
          xmax: 1,
          tiers: [
            PointTierModel(name: 'tones', points: [AnnotationPoint(0.5, 'H')]),
          ],
        ),
      );
      await _exportMeasurements(tester);
      expect(find.text('No interval tier to measure'), findsOneWidget);
    });

    testWidgets('needs at least one labelled interval', (tester) async {
      await ready(
        tester,
        const AnnotationDoc(
          xmin: 0,
          xmax: 1,
          tiers: [
            IntervalTierModel(
              name: 'phones',
              intervals: [Interval(0, 0.5, ''), Interval(0.5, 1, '')],
            ),
          ],
        ),
      );
      await _exportMeasurements(tester);
      expect(find.text('No labelled intervals on the tier'), findsOneWidget);
    });

    testWidgets('an active point tier falls back to an interval tier', (
      tester,
    ) async {
      final c = await ready(
        tester,
        const AnnotationDoc(
          xmin: 0,
          xmax: 1,
          tiers: [
            IntervalTierModel(name: 'phones', intervals: [Interval(0, 1, '')]),
            PointTierModel(name: 'tones', points: []),
          ],
        ),
      );
      c.activeTier = 1;
      await _exportMeasurements(tester);
      // The interval tier has no labels.
      expect(find.text('No labelled intervals on the tier'), findsOneWidget);
    });
  });

  group('voice report', () {
    testWidgets('covers the whole recording without a selection', (
      tester,
    ) async {
      final sound = FakeSound();
      final c = TestController(
        openDurationS: 2,
        trackLoader: _loader(),
        fakeSound: sound,
      );
      await pumpAnalysisView(tester, c, db: db);
      c.setSelection(const TimeSelection(0.05, 0.25));
      c.togglePitchEditMode();
      c.pitchUnvoice();
      c.togglePitchEditMode();
      c.setSelection(null);
      await tester.pump();
      await openTab(tester, 'Measure');
      await tester.tap(find.byTooltip('Voice report'));
      await tester.pumpAndSettle();
      expect(find.byType(VoiceReportDialog), findsOneWidget);
      final call = sound.voiceReports.single;
      expect((call.t0S, call.t1S), (0.0, 2.0));
      expect((call.f0MinHz, call.f0MaxHz), (75.0, 600.0));
      expect(call.f0, same(c.f0Track));
      expect(call.f0!.f0Hz.toList(), [200, 0, 0, 200, 200]);
    });

    testWidgets('covers the selection when there is one', (tester) async {
      final sound = FakeSound();
      final c = TestController(trackLoader: _loader(), fakeSound: sound);
      await pumpAnalysisView(tester, c, db: db);
      c.setSelection(const TimeSelection(0.2, 0.4));
      await tester.pump();
      await openTab(tester, 'Measure');
      await tester.tap(find.byTooltip('Voice report'));
      await tester.pumpAndSettle();
      final call = sound.voiceReports.single;
      expect((call.t0S, call.t1S), (0.2, 0.4));
      expect(find.text('Selection 0.200–0.400 s'), findsOneWidget);
    });
  });

  group('leaving and library export', () {
    testWidgets('prepareLibraryExport refuses while stored settings are '
        'unreadable', (tester) async {
      final c = TestController(trackLoader: _loader())
        ..settingsReadError = const FormatException('bad json');
      await pumpAnalysisView(tester, c, db: db);
      final ok = await _state(tester).prepareLibraryExport();
      await tester.pump();
      expect(ok, isFalse);
      expect(
        find.text('Saved analysis settings could not be read: bad json'),
        findsWidgets,
      );
    });

    testWidgets('prepareLibraryExport saves pending annotation edits first', (
      tester,
    ) async {
      var saved = 0;
      final writes = <String>[];
      final c = TestController(
        trackLoader: _loader(),
        writeAnnotation: ({required path, required data}) async =>
            writes.add(path),
      );
      await pumpAnalysisView(
        tester,
        c,
        db: db,
        onAnnotationSaved: () => saved++,
      );
      c.newAnnotation();
      await tester.pump();
      final ok = await _state(tester).prepareLibraryExport();
      expect(ok, isTrue);
      expect(writes, ['session.TextGrid']);
      expect(saved, 1);
      expect(c.annotation!.dirty, isFalse);
    });

    testWidgets('prepareLibraryExport stops when the annotation cannot be '
        'saved', (tester) async {
      final c = TestController(
        trackLoader: _loader(),
        writeAnnotation: ({required path, required data}) async =>
            throw StateError('disk full'),
      );
      await pumpAnalysisView(tester, c, db: db);
      c.newAnnotation();
      await tester.pump();
      final ok = await _state(tester).prepareLibraryExport();
      await tester.pump();
      expect(ok, isFalse);
      expect(find.text('Save failed: disk full'), findsOneWidget);
    });

    testWidgets('confirmLeave passes clean recordings and asks about '
        'unsaved annotations', (tester) async {
      final writes = <String>[];
      final c = TestController(
        trackLoader: _loader(),
        writeAnnotation: ({required path, required data}) async =>
            writes.add(path),
      );
      await pumpAnalysisView(tester, c, db: db);
      expect(await _state(tester).confirmLeave(), isTrue);

      c.newAnnotation();
      await tester.pump();
      Future<bool> leave(String choice) async {
        final result = _state(tester).confirmLeave();
        await tester.pumpAndSettle();
        expect(find.text('Save annotation changes?'), findsOneWidget);
        await tester.tap(find.text(choice));
        await tester.pumpAndSettle();
        return result;
      }

      expect(await leave('Cancel'), isFalse);
      expect(await leave('Discard'), isTrue);
      expect(writes, isEmpty);
      expect(await leave('Save'), isTrue);
      expect(writes, ['session.TextGrid']);
    });

    testWidgets('a failed settings save blocks both library export and '
        'leaving', (tester) async {
      final c = TestController(
        trackLoader: _loader(),
        onSaveSettings: (id, json) async => throw StateError('read-only'),
      );
      await pumpAnalysisView(tester, c, db: db);
      await c.applySettings(c.settings.copyWith(dynamicRangeDb: 50));
      expect(await _state(tester).prepareLibraryExport(), isFalse);
      await tester.pump();
      expect(find.text('Save failed: read-only'), findsOneWidget);
      ScaffoldMessenger.of(
        tester.element(find.byType(AnalysisView)),
      ).hideCurrentSnackBar();
      await tester.pumpAndSettle();
      expect(await _state(tester).confirmLeave(), isFalse);
      await tester.pump();
      expect(
        find.text('Analysis settings could not be saved: read-only'),
        findsWidgets,
      );
    });

    testWidgets('confirmLeave holds the view while pitch edits failed to '
        'save', (tester) async {
      final c = TestController(trackLoader: _loader());
      await pumpAnalysisView(tester, c, db: db);
      c.pitchEditsError = StateError('disk full');
      expect(await _state(tester).confirmLeave(), isFalse);
      await tester.pump();
      expect(
        find.text('Pitch edits could not be saved: disk full'),
        findsWidgets,
      );
    });
  });

  testWidgets('another recording gets a new controller', (tester) async {
    final made = <TestController>[];
    setWindowSize(tester, const Size(1200, 900));
    Widget view(Recording r) => localizedApp(
      AnalysisView(
        recording: r,
        db: db,
        prefs: MemoryPrefs(),
        controllerFactory: (_) {
          final c = TestController(trackLoader: _loader());
          made.add(c);
          return c;
        },
      ),
    );
    await tester.pumpWidget(view(testRecording));
    await tester.pump();
    await tester.pumpWidget(view(testRecording.copyWith(name: 'Renamed')));
    await tester.pump();
    expect(made, hasLength(1));
    await tester.pumpWidget(view(testRecording.copyWith(id: 2)));
    await tester.pump();
    expect(made, hasLength(2));
    expect(made.first.disposed, isTrue);
    expect(made.last.opened, isTrue);
    await tester.pumpWidget(const SizedBox());
    expect(made.last.disposed, isTrue);
  });

  testWidgets('layer preferences decide what the overlays draw', (
    tester,
  ) async {
    final prefs = MemoryPrefs();
    final c = TestController(trackLoader: _loader());
    await pumpAnalysisView(tester, c, db: db, prefs: prefs);
    await tester.tap(find.byTooltip('Layers'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Spectrogram'));
    await tester.pumpAndSettle();
    expect(prefs.viewPrefs.showSpectrogram, isFalse);
    expect(
      tester.widget<SpectrogramView>(find.byType(SpectrogramView)).showImage,
      isFalse,
    );
    await tester.tap(find.byTooltip('Layers'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pitch'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TrackOverlay>(find.byType(TrackOverlay)).viewPrefs,
      prefs.viewPrefs,
    );
    expect(prefs.viewPrefs.showPitch, isFalse);
  });
}
