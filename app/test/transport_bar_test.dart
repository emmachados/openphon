import 'dart:async';

import 'package:flutter/material.dart' hide Interval;
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/annotation/annotation_model.dart';
import 'package:openphon/src/ui/analysis/transport_bar.dart';

import 'analysis_harness.dart';

class _Callbacks {
  final calls = <String>[];
  VoidCallback named(String name) =>
      () => calls.add(name);
}

Future<_Callbacks> _pump(
  WidgetTester tester,
  TestController c, {
  MemoryPrefs? prefs,
  double width = 1200,
}) async {
  setWindowSize(tester, Size(width, 600));
  final cb = _Callbacks();
  await tester.pumpWidget(
    localizedApp(
      Align(
        alignment: Alignment.topCenter,
        child: TransportBar(
          controller: c,
          prefs: prefs ?? MemoryPrefs(),
          onOpenSettings: cb.named('settings'),
          onImportTextGrid: cb.named('import'),
          onSaveTextGrid: cb.named('save'),
          onExportTextGrid: cb.named('export'),
          onNewTextGrid: cb.named('new'),
          onExportMeasurements: cb.named('measure'),
          onVoiceReport: cb.named('voice'),
          onExportSelection: cb.named('wav'),
        ),
      ),
    ),
  );
  return cb;
}

Future<TestController> _opened({double durationS = 1}) async {
  final c = TestController(
    openDurationS: durationS,
    trackLoader: FakeTrackLoader(
      f0: candidates(times: frameTimes(3), f0: [200, 200, 200]),
    ),
  );
  await c.open();
  return c;
}

Finder _menu(String tooltip) => find.ancestor(
  of: find.byTooltip(RegExp('^$tooltip')),
  matching: find.byType(PopupMenuButton<String>),
);

PopupMenuItem<String> _item(WidgetTester tester, String text) =>
    tester.widget<PopupMenuItem<String>>(
      find.widgetWithText(PopupMenuItem<String>, text),
    );

Future<void> _tap(WidgetTester tester, String tooltip) async {
  await tester.tap(find.byTooltip(tooltip));
  await tester.pump();
}

bool _f0TabEnabled(WidgetTester tester) => tester
    .widget<SegmentedButton<ToolTab>>(find.byType(SegmentedButton<ToolTab>))
    .segments
    .singleWhere((s) => s.value == ToolTab.f0)
    .enabled;

List<int> _boundaries(TestController c) => [
  for (final iv
      in (c.annotation!.doc.tiers.first as IntervalTierModel).intervals.skip(1))
    (iv.xmin * 1000).round(),
];

void main() {
  testWidgets('actions are disabled before the recording opens', (
    tester,
  ) async {
    await _pump(tester, TestController());
    for (final (tab, tools) in [
      ('View', ['Play', 'Play selection', 'Loop selection']),
      (
        'View',
        ['Zoom to selection', 'Show the whole recording', 'Analysis settings'],
      ),
      ('Annotate', ['Insert boundary at cursor', 'Undo', 'Redo']),
      ('Measure', ['Voice report', 'Export measurements…']),
      ('Measure', ['Save selection as WAV']),
    ]) {
      await openTab(tester, tab);
      for (final t in tools) {
        expect(isEnabled(tester, t), isFalse, reason: t);
      }
    }
    expect(_f0TabEnabled(tester), isFalse);
    await openTab(tester, 'Annotate');
    expect(
      tester.widget<PopupMenuButton<String>>(_menu('TextGrid')).enabled,
      isFalse,
    );
    expect(find.byTooltip('Clear selection'), findsNothing);
  });

  testWidgets('voice report and pitch editing wait for pitch', (tester) async {
    final loader = FakeTrackLoader(
      f0: candidates(times: frameTimes(3), f0: [200, 200, 200]),
    )..pitchGate = Completer<void>();
    final c = TestController(trackLoader: loader);
    unawaited(c.open());
    await _pump(tester, c);
    expect(isEnabled(tester, 'Play'), isTrue);
    expect(isEnabled(tester, 'Show the whole recording'), isTrue);
    expect(isEnabled(tester, 'Analysis settings'), isTrue);
    await openTab(tester, 'Annotate');
    expect(
      tester.widget<PopupMenuButton<String>>(_menu('TextGrid')).enabled,
      isTrue,
    );
    await openTab(tester, 'Measure');
    expect(isEnabled(tester, 'Voice report'), isFalse);
    expect(_f0TabEnabled(tester), isFalse);
    loader.pitchGate!.complete();
    await tester.pump();
    expect(isEnabled(tester, 'Voice report'), isTrue);
    expect(_f0TabEnabled(tester), isTrue);
  });

  testWidgets('play toggles to pause and back, starting at the cursor', (
    tester,
  ) async {
    final c = await _opened();
    await _pump(tester, c);
    final playback = c.fakePlayback;
    await _tap(tester, 'Play');
    expect(playback.plays.single.from, isNull);
    expect(find.byIcon(Icons.pause), findsOneWidget);
    await _tap(tester, 'Pause');
    expect(playback.pauses, 1);
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);

    c.setCursor(0.25);
    await _tap(tester, 'Play');
    expect(playback.plays.last.from, const Duration(milliseconds: 250));
    expect(playback.plays.last.until, isNull);
  });

  testWidgets('play selection, once or looped', (tester) async {
    final c = await _opened();
    await _pump(tester, c);
    expect(isEnabled(tester, 'Play selection'), isFalse);
    expect(isEnabled(tester, 'Loop selection'), isFalse);
    c.setSelection(const TimeSelection(0.5, 0.2));
    await tester.pump();
    await _tap(tester, 'Play selection');
    expect(c.fakePlayback.plays.last, (
      from: const Duration(milliseconds: 200),
      until: const Duration(milliseconds: 500),
      loop: false,
    ));
    await _tap(tester, 'Loop selection');
    expect(iconButtonWithTooltip(tester, 'Loop selection').isSelected, isTrue);
    await _tap(tester, 'Play selection');
    expect(c.fakePlayback.plays.last.loop, isTrue);
  });

  testWidgets('an active loop can be switched off', (tester) async {
    final c = await _opened();
    await _pump(tester, c);
    c.setSelection(const TimeSelection(0.2, 0.5));
    await tester.pump();
    await _tap(tester, 'Loop selection');
    await _tap(tester, 'Clear selection');
    expect(c.selection, isNull);
    expect(isEnabled(tester, 'Loop selection'), isTrue);
    await _tap(tester, 'Loop selection');
    expect(c.loopSelection, isFalse);
    expect(isEnabled(tester, 'Loop selection'), isFalse);
  });

  testWidgets('the speed menu offers half, three-quarter and normal speed', (
    tester,
  ) async {
    final c = await _opened();
    await _pump(tester, c);
    final labelStyle = tester.widget<Text>(find.text('1×')).style!;
    final scheme = Theme.of(
      tester.element(find.byType(TransportBar)),
    ).colorScheme;
    expect(labelStyle.color, isNot(scheme.primary));
    await tester.tap(find.byTooltip('Playback speed'));
    await tester.pumpAndSettle();
    expect(find.text('0.5×'), findsOneWidget);
    expect(find.text('0.75×'), findsOneWidget);
    await tester.tap(find.text('0.5×'));
    await tester.pumpAndSettle();
    expect(c.fakePlayback.rate.value, 0.5);
    expect(tester.widget<Text>(find.text('0.5×')).style!.color, scheme.primary);
  });

  testWidgets('position and duration read as minutes and seconds', (
    tester,
  ) async {
    final c = await _opened(durationS: 125.5);
    await _pump(tester, c);
    expect(find.text('0:00.00 / 2:05.50'), findsOneWidget);
    c.fakePlayback.position.value = const Duration(milliseconds: 65432);
    await tester.pump();
    expect(find.text('1:05.43 / 2:05.50'), findsOneWidget);
  });

  group('position just below a whole minute', () {
    testWidgets('never shows 60 seconds', (tester) async {
      final c = await _opened(durationS: 125.5);
      await _pump(tester, c);
      c.fakePlayback.position.value = const Duration(milliseconds: 59996);
      await tester.pump();
      expect(find.text('1:00.00 / 2:05.50'), findsOneWidget);
    });
  });

  testWidgets('the selection length shows next to the clock', (tester) async {
    final c = await _opened();
    await _pump(tester, c);
    expect(find.textContaining('Selection '), findsNothing);
    c.setSelection(const TimeSelection(0.1, 0.4));
    await tester.pump();
    expect(find.text('Selection 0.300 s'), findsOneWidget);
  });

  testWidgets('the layers menu toggles each layer in the view preferences', (
    tester,
  ) async {
    final c = await _opened();
    final prefs = MemoryPrefs();
    await _pump(tester, c, prefs: prefs);
    Future<void> toggle(String layer) async {
      await tester.tap(find.byTooltip('Layers'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(layer));
      await tester.pumpAndSettle();
    }

    await toggle('Formants');
    expect(prefs.viewPrefs.showFormants, isFalse);
    expect(prefs.viewPrefs.showPitch, isTrue);
    expect(prefs.viewPrefs.showSpectrogram, isTrue);
    expect(prefs.viewPrefs.showIntensity, isTrue);

    await tester.tap(find.byTooltip('Layers'));
    await tester.pumpAndSettle();
    bool checked(String layer) => tester
        .widget<CheckedPopupMenuItem<String>>(
          find.widgetWithText(CheckedPopupMenuItem<String>, layer),
        )
        .checked;
    expect(checked('Formants'), isFalse);
    expect(checked('Pitch'), isTrue);
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();

    await toggle('Spectrogram');
    await toggle('Pitch');
    await toggle('Intensity');
    await toggle('Formants');
    expect(prefs.viewPrefs.showSpectrogram, isFalse);
    expect(prefs.viewPrefs.showPitch, isFalse);
    expect(prefs.viewPrefs.showIntensity, isFalse);
    expect(prefs.viewPrefs.showFormants, isTrue);
  });

  testWidgets('zoom to selection and zoom to fit', (tester) async {
    final c = await _opened();
    await _pump(tester, c);
    c.setSelection(const TimeSelection(0.2, 0.4));
    await tester.pump();
    await _tap(tester, 'Zoom to selection');
    expect(c.viewport.t0, closeTo(0.19, 1e-9));
    expect(c.viewport.t1, closeTo(0.41, 1e-9));
    await _tap(tester, 'Show the whole recording');
    expect(c.viewport, const TimeViewport(0, 1));
    await tester.pump(const Duration(milliseconds: 150));
  });

  testWidgets('selection export, voice report and settings call back', (
    tester,
  ) async {
    final c = await _opened();
    final cb = await _pump(tester, c);
    c.setSelection(const TimeSelection(0.2, 0.4));
    await tester.pump();
    await _tap(tester, 'Analysis settings');
    await openTab(tester, 'Measure');
    await _tap(tester, 'Save selection as WAV');
    await _tap(tester, 'Voice report');
    expect(cb.calls, ['settings', 'wav', 'voice']);
  });

  testWidgets('boundary buttons follow the annotation', (tester) async {
    final c = await _opened();
    await _pump(tester, c);
    await openTab(tester, 'Annotate');
    c.newAnnotation();
    await tester.pump();
    expect(isEnabled(tester, 'Insert boundary at cursor'), isFalse);
    expect(isEnabled(tester, 'Delete selected boundary'), isFalse);
    expect(isEnabled(tester, 'Undo'), isFalse);
    expect(isEnabled(tester, 'Redo'), isFalse);

    c.setCursor(0.3);
    await tester.pump();
    await _tap(tester, 'Insert boundary at cursor');
    expect(_boundaries(c), [300]);
    await _tap(tester, 'Undo');
    expect(_boundaries(c), isEmpty);
    await _tap(tester, 'Redo');
    expect(_boundaries(c), [300]);

    c.annotationTap(0, 0.302, tolS: 0.01);
    await tester.pump();
    await _tap(tester, 'Delete selected boundary');
    expect(_boundaries(c), isEmpty);
    expect(isEnabled(tester, 'Delete selected boundary'), isFalse);
  });

  testWidgets('the TextGrid menu follows the loaded grid', (tester) async {
    final c = await _opened();
    final cb = await _pump(tester, c);
    await openTab(tester, 'Annotate');
    Badge badge() => tester.widget<Badge>(
      find.descendant(of: _menu('TextGrid'), matching: find.byType(Badge)),
    );
    expect(badge().isLabelVisible, isFalse);
    await tester.tap(find.byTooltip(RegExp('^TextGrid')));
    await tester.pumpAndSettle();
    expect(_item(tester, 'Save TextGrid').enabled, isFalse);
    expect(_item(tester, 'Export TextGrid…').enabled, isFalse);
    expect(_item(tester, 'New TextGrid').enabled, isTrue);
    expect(_item(tester, 'Import TextGrid…').enabled, isTrue);
    await tester.tap(find.text('New TextGrid'));
    await tester.pumpAndSettle();
    expect(cb.calls, ['new']);

    c.newAnnotation();
    await tester.pump();
    expect(badge().isLabelVisible, isTrue);
    for (final (item, name) in [
      ('Save TextGrid', 'save'),
      ('Export TextGrid…', 'export'),
      ('Import TextGrid…', 'import'),
    ]) {
      await tester.tap(find.byTooltip(RegExp('^TextGrid')));
      await tester.pumpAndSettle();
      expect(_item(tester, item).enabled, isTrue, reason: item);
      await tester.tap(find.text(item));
      await tester.pumpAndSettle();
      expect(cb.calls.last, name);
    }
  });

  testWidgets('measurement export waits for every analysis', (tester) async {
    final loader = FakeTrackLoader(
      f0: candidates(times: frameTimes(3), f0: [200, 200, 200]),
    )..pitchGate = Completer<void>();
    final c = TestController(trackLoader: loader);
    unawaited(c.open());
    final cb = await _pump(tester, c);
    c.newAnnotation();
    await openTab(tester, 'Measure');
    expect(isEnabled(tester, 'Export measurements…'), isFalse);
    loader.pitchGate!.complete();
    await tester.pump();
    await _tap(tester, 'Export measurements…');
    expect(cb.calls, ['measure']);
  });

  testWidgets('the F0 tab is pitch edit mode, however it starts', (
    tester,
  ) async {
    final c = await _opened();
    await _pump(tester, c);
    await openTab(tester, 'F0');
    expect(c.pitchEditMode, isTrue);
    expect(find.byTooltip('Octave down (selection)'), findsOneWidget);
    await openTab(tester, 'Annotate');
    expect(c.pitchEditMode, isFalse);
    expect(find.byTooltip('Insert boundary at cursor'), findsOneWidget);
    // As the notice about stored corrections does.
    c.togglePitchEditMode();
    await tester.pump();
    expect(find.byTooltip('Octave down (selection)'), findsOneWidget);
    c.togglePitchEditMode();
    await tester.pump();
    expect(find.byTooltip('Insert boundary at cursor'), findsOneWidget);
  });

  for (final (width, wide) in [(1200.0, true), (411.0, false)]) {
    testWidgets('at ${width.round()} px the tabs stand '
        '${wide ? 'beside the playback controls' : 'under the tools'}', (
      tester,
    ) async {
      final c = await _opened();
      await _pump(tester, c, width: width);
      final play = tester.getCenter(find.byTooltip('Play')).dy;
      final tools = tester.getCenter(find.byTooltip('Analysis settings')).dy;
      final tabs = tester.getCenter(find.byType(SegmentedButton<ToolTab>)).dy;
      expect(tools, greaterThan(play));
      expect(tabs, wide ? closeTo(play, 4) : greaterThan(tools));
    });
  }

  testWidgets('screen readers get the full name of each tool', (tester) async {
    final handle = tester.ensureSemantics();
    final c = await _opened();
    await _pump(tester, c);
    await openTab(tester, 'F0');
    for (final name in ['Octave down (selection)', 'Octave up (selection)']) {
      final node = tester.getSemantics(find.byTooltip(name));
      expect(node.tooltip, name);
      expect(node.label, isEmpty);
    }
    handle.dispose();
  });

  testWidgets('every tab fits a phone and a tablet', (tester) async {
    final c = await _opened();
    c
      ..newAnnotation()
      ..setSelection(const TimeSelection(0.1, 0.4));
    // The test font is about twice as wide as a real one.
    for (final width in [360.0, 411.0, 600.0, 760.0, 914.0, 1200.0]) {
      setWindowSize(tester, Size(width, 600));
      await tester.pumpWidget(
        localizedApp(
          textScale: 0.55,
          TransportBar(controller: c, prefs: MemoryPrefs()),
        ),
      );
      for (final tab in ['View', 'Annotate', 'F0', 'Measure']) {
        await openTab(tester, tab);
        expect(tester.takeException(), isNull, reason: '$tab at $width px');
      }
    }
  });
}
