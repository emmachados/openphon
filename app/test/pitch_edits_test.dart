import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/analysis/measurements.dart';
import 'package:openphon/src/analysis/pitch_edits.dart';
import 'package:openphon/src/annotation/annotation_model.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/rust/api/core.dart' as rust;

/// Ten frames of 10 ms from 5 ms: 200 Hz with two more candidates; frames 7..9
/// unvoiced, frame 8 without candidates.
rust.F0CandidatesData _auto() {
  const n = 10;
  final times = Float64List.fromList([
    for (var i = 0; i < n; i++) 0.005 + 0.01 * i,
  ]);
  final f0 = Float64List.fromList([
    for (var i = 0; i < n; i++) i < 7 ? 200.0 : 0.0,
  ]);
  final cands = Float64List(n * 4);
  for (var i = 0; i < n; i++) {
    if (i == 8) continue;
    cands[i * 4] = 200;
    cands[i * 4 + 1] = 101; // within a semitone of 100
    cands[i * 4 + 2] = 300;
  }
  return rust.F0CandidatesData(
    timesS: times,
    f0Hz: f0,
    candidatesHz: cands,
    maxCandidates: 4,
  );
}

PitchEditor _editor() =>
    PitchEditor(_auto(), timeStepS: 0.01, floorHz: 75, ceilingHz: 600);

void main() {
  test('candidate choice overrides one frame and undoes', () {
    final ed = _editor();
    expect(ed.chooseCandidate(2, 300), isTrue);
    expect(ed.corrected()[2], 300);
    expect(ed.editedMask()[2], isTrue);
    expect(ed.editedCount, 1);
    // The automatic value clears the override.
    expect(ed.chooseCandidate(2, 200), isTrue);
    expect(ed.isEmpty, isTrue);
    expect(ed.undo(), isTrue);
    expect(ed.corrected()[2], 300);
    expect(ed.redo(), isTrue);
    expect(ed.isEmpty, isTrue);
  });

  test('octave down snaps to a candidate within a semitone', () {
    final ed = _editor();
    expect(ed.octave(0.0, 0.03, 0.5), isTrue);
    expect(ed.corrected().sublist(0, 4), [101, 101, 101, 200]);
    // 202 is within a semitone of candidate 200, the automatic value.
    expect(ed.octave(0.0, 0.03, 2), isTrue);
    expect(ed.isEmpty, isTrue);
  });

  test('octave leaves frames whose target leaves the pitch range', () {
    final ed = PitchEditor(
      _auto(),
      timeStepS: 0.01,
      floorHz: 150,
      ceilingHz: 600,
    );
    expect(ed.octave(0.0, 0.1, 0.5), isFalse);
  });

  test('octave allows a cent outside the range', () {
    final auto = _auto();
    for (var i = 0; i < auto.candidatesHz.length; i++) {
      if (auto.candidatesHz[i] != 200) auto.candidatesHz[i] = 0;
    }
    PitchEditor range(double floorHz, double ceilingHz) => PitchEditor(
      auto,
      timeStepS: 0.01,
      floorHz: floorHz,
      ceilingHz: ceilingHz,
    );
    // 100 Hz is half a cent below 100.03 Hz, 400 Hz 0.4 cents above 399.9.
    final down = range(100.03, 600);
    expect(down.octave(0.0, 0.03, 0.5), isTrue);
    expect(down.corrected().sublist(0, 4), [100.03, 100.03, 100.03, 200]);
    final up = range(75, 399.9);
    expect(up.octave(0.0, 0.03, 2), isTrue);
    expect(up.corrected().sublist(0, 4), [399.9, 399.9, 399.9, 200]);
    // 3.5 cents outside.
    expect(range(100.2, 600).octave(0.0, 0.03, 0.5), isFalse);
  });

  test('unvoice, voice and revert act on the selected frames only', () {
    final ed = _editor();
    expect(ed.unvoice(0.02, 0.04), isTrue);
    expect(ed.corrected().sublist(1, 5), [200, 0, 0, 200]);
    expect(ed.voice(0.06, 0.1), isTrue);
    // Frame 8 has no candidate.
    expect(ed.corrected().sublist(7), [200, 0, 200]);
    expect(ed.revert(0.0, 0.05), isTrue);
    expect(ed.corrected().sublist(0, 5), [200, 200, 200, 200, 200]);
    expect(ed.editedCount, 2);
  });

  test('stored edits round-trip through frame times', () {
    final ed = _editor()
      ..chooseCandidate(3, 300)
      ..unvoice(0.05, 0.06);
    final data = ed.toData();
    expect(data.timesS[0], closeTo(0.035, 1e-12));
    expect(data.timesS[1], closeTo(0.055, 1e-12));
    expect(data.f0Hz, [300, 0]);
    final back = PitchEditor.fromData(_auto(), data);
    expect(back.corrected(), ed.corrected());
    expect(
      pitchEditsMatch(data, timeStepS: 0.01, floorHz: 75, ceilingHz: 600),
      isTrue,
    );
    expect(
      pitchEditsMatch(data, timeStepS: 0.01, floorHz: 75, ceilingHz: 500),
      isFalse,
    );
  });

  test('edits half a step early land on their own frames', () {
    // First frame and step at 16, 8 and 16 kHz, as in core/src/pitch_edits.rs.
    for (final (first, step) in [
      (0.014375, 0.002),
      (0.015375, 0.004),
      (1.214375, 0.002),
    ]) {
      const n = 200;
      final r = applyPitchEdits(
        rust.F0TrackData(
          timesS: Float64List.fromList([
            for (var k = 0; k < n; k++) first + step * k,
          ]),
          f0Hz: Float64List(n)..fillRange(0, n, 100),
        ),
        rust.PitchEditsData(
          timeStepS: step,
          f0MinHz: 75,
          f0MaxHz: 600,
          // The file has six decimals.
          timesS: Float64List.fromList([
            for (var k = 0; k < n; k++)
              double.parse((first + step * (k - 0.5)).toStringAsFixed(6)),
          ]),
          f0Hz: Float64List.fromList([for (var k = 0; k < n; k++) 200.0 + k]),
        ),
      );
      expect(r.edited, everyElement(isTrue), reason: '$first $step');
      expect(r.track.f0Hz, [for (var k = 0; k < n; k++) 200.0 + k]);
    }
  });

  test('an edit half a step past the end', () {
    List<bool> at(double t) => applyPitchEdits(
      rust.F0TrackData(
        timesS: Float64List.fromList([0.014375, 0.016375, 0.018375]),
        f0Hz: Float64List.fromList([100, 100, 100]),
      ),
      rust.PitchEditsData(
        timeStepS: 0.002,
        f0MinHz: 75,
        f0MaxHz: 600,
        timesS: Float64List.fromList([t]),
        f0Hz: Float64List.fromList([200]),
      ),
    ).edited;
    expect(at(0.019375), [false, false, true]);
    expect(at(0.01938), [false, false, false]);
  });

  test('applyPitchEdits follows the core rule: nearest frame, half a step', () {
    // As in core/src/pitch_edits.rs.
    final track = rust.F0TrackData(
      timesS: Float64List.fromList([0.1034, 0.1134, 0.1234, 0.1334, 0.1434]),
      f0Hz: Float64List.fromList([100, 100, 100, 100, 100]),
    );
    final edits = rust.PitchEditsData(
      timeStepS: 0.01,
      f0MinHz: 75,
      f0MaxHz: 600,
      timesS: Float64List.fromList([0.1234, 0.1334, 0.5]),
      f0Hz: Float64List.fromList([200, 0, 300]),
    );
    final r = applyPitchEdits(track, edits);
    expect(r.track.f0Hz, [100, 100, 200, 0, 100]);
    expect(r.edited, [false, false, true, true, false]);
  });

  test('measurement export counts edited frames in a final column', () {
    final ed = _editor()..unvoice(0.0, 0.02);
    final track = rust.F0TrackData(
      timesS: _auto().timesS,
      f0Hz: ed.corrected(),
    );
    const tier = IntervalTierModel(
      name: 'v',
      intervals: [Interval(0, 0.05, 'a'), Interval(0.05, 0.1, 'b')],
    );
    final rows = measureIntervals(tier, f0: track, f0Edited: ed.editedMask());
    expect(rows.map((r) => r.f0EditedFrames), [2, 0]);
    expect(rows[0].meanF0Hz, 200);
    final plain = measurementsCsv('v', rows).split('\n').first;
    expect(plain, endsWith(',intensity_frames'));
    final csv = measurementsCsv('v', rows, editedColumn: true).split('\n');
    expect(csv[0], endsWith(',intensity_frames,f0_edited_frames'));
    expect(csv[1], endsWith(',2'));
    final batch = batchMeasurementsCsv([
      FileMeasures(file: 'x', tierName: 'v', rows: rows, pitchEdited: true),
      FileMeasures(file: 'y', tierName: 'v', rows: rows.sublist(1)),
    ]).split('\n');
    expect(batch[0], endsWith(',f0_edited_frames'));
    expect(batch[3], startsWith('y,'));
    expect(batch[3], endsWith(',0'));
  });

  group('controller', () {
    AnalysisController controller() {
      final c = AnalysisController(
        Recording(
          id: 1,
          name: 'r',
          relativePath: 'r.wav',
          createdAt: DateTime(2026),
          sampleRate: 44100,
          channels: 1,
        ),
      );
      c.durationS = 0.1;
      c.f0Candidates = _auto();
      c.pitchEditor = _editor();
      return c;
    }

    test('only a tap near a candidate chooses it', () {
      final c = controller();
      // 300 Hz is at (300 - 75) / 525 = 0.4286 of the pitch axis.
      expect(c.pitchEditTap(0.026, 0.43, tolFrac: 0.02), isTrue);
      expect(c.pitchEditor!.valueAt(2), 300);
      expect(c.f0Track!.f0Hz[2], 300);
      expect(c.f0EditedMask![2], isTrue);
      expect(c.pitchEditTap(0.026, 0.9, tolFrac: 0.02), isFalse);
    });

    test('selection operations need a selection and undo', () {
      final c = controller();
      expect(c.pitchUnvoice(), isFalse);
      c.setSelection(const TimeSelection(0.0, 0.02));
      expect(c.pitchUnvoice(), isTrue);
      expect(c.f0Track!.f0Hz.sublist(0, 3), [0, 0, 200]);
      expect(c.pitchUndo(), isTrue);
      expect(c.f0EditedMask, isNull);
    });

    test('stored edits at other settings block editing', () {
      final c = controller();
      c.pitchEditor = null;
      c.storedPitchEdits = rust.PitchEditsData(
        timeStepS: 0.01,
        f0MinHz: 100,
        f0MaxHz: 500,
        timesS: Float64List.fromList([0.015]),
        f0Hz: Float64List.fromList([0]),
      );
      expect(c.pitchEditsMismatch, isTrue);
      expect(c.pitchEditTap(0.026, 0.43), isFalse);
    });
  });
}
