import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/rust/api/core.dart' as rust;
import 'package:openphon/src/ui/analysis/pitch_edit_bar.dart';

import 'analysis_harness.dart';

const _octaveDown = 'Octave down (selection)';
const _octaveUp = 'Octave up (selection)';
const _unvoice = 'Set unvoiced (selection)';
const _voice = 'Set voiced (selection)';
const _revert = 'Revert to automatic (selection)';
const _undo = 'Undo';
const _redo = 'Redo';
const _hint = 'Tap a candidate to choose it, or select a stretch.';

// Five frames of 100 ms. Frames 1 and 2 (0.1, 0.2 s): 200 Hz, candidates 98 and
// 390 Hz, each within a semitone of an octave. Frame 3: unvoiced, candidates
// 150 and 300 Hz.
FakeTrackLoader _loader() => FakeTrackLoader(
  f0: candidates(
    times: frameTimes(5, step: 0.1),
    f0: [200, 200, 200, 0, 200],
    perFrame: [
      [200, 98, 390],
      [200, 98, 390],
      [200, 98, 390],
      [150, 300],
      [200, 98, 390],
    ],
  ),
);

Future<TestController> _editing(
  WidgetTester tester, {
  FakeTrackLoader? loader,
  rust.PitchEditsData? stored,
  Object? unreadable,
}) async {
  final l = loader ?? _loader();
  final c = TestController(trackLoader: l)
    ..durationS = 1
    ..viewport = const TimeViewport(0, 1)
    ..storedPitchEdits = stored
    ..pitchEditsUnreadable = unreadable
    ..pitchEditMode = true;
  await c.loadTracks();
  await tester.pumpWidget(localizedApp(PitchEditBar(controller: c)));
  return c;
}

Future<void> _tap(WidgetTester tester, String tooltip) async {
  await tester.tap(find.byTooltip(tooltip));
  await tester.pump();
}

List<double> _f0(TestController c) => c.f0Track!.f0Hz.toList();

void main() {
  testWidgets('without a selection only the hint is shown', (tester) async {
    await _editing(tester);
    expect(find.text(_hint), findsOneWidget);
    for (final t in [
      _octaveDown,
      _octaveUp,
      _unvoice,
      _voice,
      _revert,
      _undo,
      _redo,
    ]) {
      expect(isEnabled(tester, t), isFalse, reason: t);
    }
    expect(find.text('Discard edits'), findsNothing);
  });

  testWidgets('octave down snaps to a candidate', (tester) async {
    final c = await _editing(tester);
    c.setSelection(const TimeSelection(0.05, 0.25));
    await tester.pump();
    await _tap(tester, _octaveDown);
    expect(_f0(c), [200, 98, 98, 0, 200]);
    expect(c.f0EditedMask, [false, true, true, false, false]);
    expect(find.text('2 edited frames'), findsOneWidget);
    expect(isEnabled(tester, _undo), isTrue);
  });

  testWidgets('octave up snaps to a candidate', (tester) async {
    final c = await _editing(tester);
    c.setSelection(const TimeSelection(0.05, 0.25));
    await tester.pump();
    await _tap(tester, _octaveUp);
    expect(_f0(c), [200, 390, 390, 0, 200]);
  });

  testWidgets('unvoice counts only voiced frames as edited', (tester) async {
    final c = await _editing(tester);
    c.setSelection(const TimeSelection(0.15, 0.35));
    await tester.pump();
    await _tap(tester, _unvoice);
    expect(_f0(c), [200, 200, 0, 0, 200]);
    expect(c.f0EditedMask, [false, false, true, false, false]);
    expect(find.text('1 edited frame'), findsOneWidget);
  });

  testWidgets('voice gives unvoiced frames their cheapest candidate', (
    tester,
  ) async {
    final c = await _editing(tester);
    c.setSelection(const TimeSelection(0.05, 0.35));
    await tester.pump();
    await _tap(tester, _voice);
    expect(_f0(c), [200, 200, 200, 150, 200]);
  });

  testWidgets('revert returns the selection to the automatic track', (
    tester,
  ) async {
    final c = await _editing(tester);
    c.setSelection(const TimeSelection(0.05, 0.25));
    await tester.pump();
    await _tap(tester, _octaveDown);
    c.setSelection(const TimeSelection(0.15, 0.25));
    await tester.pump();
    await _tap(tester, _revert);
    expect(_f0(c), [200, 98, 200, 0, 200]);
  });

  testWidgets('undo and redo step through the edits', (tester) async {
    final c = await _editing(tester);
    c.setSelection(const TimeSelection(0.05, 0.25));
    await tester.pump();
    await _tap(tester, _unvoice);
    await _tap(tester, _undo);
    expect(_f0(c), [200, 200, 200, 0, 200]);
    expect(c.f0EditedMask, isNull);
    expect(find.text(_hint), findsOneWidget);
    expect(isEnabled(tester, _undo), isFalse);
    expect(isEnabled(tester, _redo), isTrue);
    await _tap(tester, _redo);
    expect(_f0(c), [200, 0, 0, 0, 200]);
    expect(isEnabled(tester, _redo), isFalse);
  });

  testWidgets('edits at other settings can be restored', (tester) async {
    final loader = _loader();
    final c = await _editing(
      tester,
      loader: loader,
      stored: rust.PitchEditsData(
        timeStepS: 0.005,
        f0MinHz: 100,
        f0MaxHz: 500,
        timesS: Float64List.fromList([0.2]),
        f0Hz: Float64List.fromList([333]),
      ),
    );
    expect(
      find.text(
        'Pitch edits were made at time step 0.005 s, floor 100 Hz, ceiling '
        '500 Hz. Restore those settings to use them, or discard them.',
      ),
      findsOneWidget,
    );
    expect(find.text('Discard edits'), findsOneWidget);
    expect(find.byTooltip(_octaveDown), findsNothing);
    // The automatic track.
    expect(_f0(c), [200, 200, 200, 0, 200]);

    await tester.tap(find.text('Restore pitch settings'));
    await tester.pump();
    expect(c.settings.trackTimeStepS, 0.005);
    expect(c.settings.pitchFloorHz, 100);
    expect(c.settings.pitchCeilingHz, 500);
    expect(loader.pitchRequests.last.pitchFloorHz, 100);
    expect(_f0(c), [200, 200, 333, 0, 200]);
    expect(find.text('1 edited frame'), findsOneWidget);
    expect(find.text('Restore pitch settings'), findsNothing);
  });

  testWidgets('the settings message keeps fractional values', (tester) async {
    await _editing(
      tester,
      stored: rust.PitchEditsData(
        timeStepS: 0.01,
        f0MinHz: 75.5,
        f0MaxHz: 600,
        timesS: Float64List(0),
        f0Hz: Float64List(0),
      ),
    );
    expect(
      find.textContaining('time step 0.01 s, floor 75.5 Hz, ceiling 600 Hz'),
      findsOneWidget,
    );
  });

  testWidgets('discarding blocked edits asks first', (tester) async {
    final c = await _editing(
      tester,
      stored: rust.PitchEditsData(
        timeStepS: 0.005,
        f0MinHz: 100,
        f0MaxHz: 500,
        timesS: Float64List.fromList([0.2]),
        f0Hz: Float64List.fromList([333]),
      ),
    );
    await tester.tap(find.text('Discard edits'));
    await tester.pumpAndSettle();
    expect(find.text('Discard pitch edits?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(c.discardRequests, 0);
    await tester.tap(find.text('Discard edits'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Discard'));
    await tester.pumpAndSettle();
    expect(c.discardRequests, 1);
  });

  testWidgets('an unreadable edits file blocks editing and offers discard '
      'only', (tester) async {
    await _editing(tester, unreadable: const FormatException('bad header'));
    expect(
      find.text('The pitch edits file could not be read: bad header'),
      findsOneWidget,
    );
    expect(find.text('Discard edits'), findsOneWidget);
    expect(find.text('Restore pitch settings'), findsNothing);
    expect(find.byTooltip(_unvoice), findsNothing);
  });

  testWidgets('a failed save is reported while editing continues', (
    tester,
  ) async {
    final c = await _editing(tester);
    c.pitchEditsError = StateError('disk full');
    c.setSelection(const TimeSelection(0.05, 0.25));
    await tester.pump();
    expect(
      find.text('Pitch edits could not be saved: disk full'),
      findsOneWidget,
    );
    expect(isEnabled(tester, _unvoice), isTrue);
  });
}
