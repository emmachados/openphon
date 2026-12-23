import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/pitch_edits.dart';
import 'package:openphon/src/rust/api/core.dart' as rust;
import 'package:openphon/src/rust/frb_generated.dart';
import 'package:path/path.dart' as p;

import 'support/fake_rust.dart';

rust.PitchEditsData _edits(List<double> times, List<double> hz) =>
    rust.PitchEditsData(
      timeStepS: 0.01,
      f0MinHz: 75,
      f0MaxHz: 600,
      timesS: Float64List.fromList(times),
      f0Hz: Float64List.fromList(hz),
    );

void main() {
  late FakeRustApi bridge;
  late Directory dir;
  late String wav;
  late String sidecar;
  final parsed = <String>[];

  setUpAll(() => bridge = installFakeRust());
  tearDownAll(RustLib.dispose);

  setUp(() async {
    bridge.reset();
    parsed.clear();
    dir = await Directory.systemTemp.createTemp('openphon_pitch_io_');
    wav = p.join(dir.path, 'take.wav');
    sidecar = p.join(dir.path, 'take.pitchedits.csv');
    bridge.formatPitchEdits = (data) => 'rows=${data.timesS.length}';
    bridge.parsePitchEdits = (text) {
      parsed.add(text);
      return _edits([0.05], [0]);
    };
  });

  tearDown(() => dir.delete(recursive: true));

  List<String> entries() =>
      dir.listSync().map((e) => p.basename(e.path)).toList()..sort();

  test('no sidecar reads as no edits without parsing', () async {
    expect(await readPitchEdits(wav), isNull);
    expect(parsed, isEmpty);
  });

  test('the sidecar beside the WAV is parsed', () async {
    await File(sidecar).writeAsString('# settings\n0.05,0\n');
    final data = await readPitchEdits(wav);
    expect(parsed, ['# settings\n0.05,0\n']);
    expect(data!.f0Hz, [0]);
  });

  test('edits are written to <name>.pitchedits.csv through staging', () async {
    await writePitchEdits(wav, _edits([0.05, 0.06], [0, 210]));
    expect(File(sidecar).readAsStringSync(), 'rows=2');
    expect(entries(), ['take.pitchedits.csv']);
    await writePitchEdits(wav, _edits([0.05], [0]));
    expect(File(sidecar).readAsStringSync(), 'rows=1');
    expect(entries(), ['take.pitchedits.csv']);
  });

  test('null or empty edits remove the sidecar', () async {
    await File(sidecar).writeAsString('x');
    await writePitchEdits(wav, null);
    expect(File(sidecar).existsSync(), isFalse);
    await File(sidecar).writeAsString('x');
    await writePitchEdits(wav, _edits([], []));
    expect(File(sidecar).existsSync(), isFalse);
    await writePitchEdits(wav, null);
    expect(entries(), isEmpty);
  });

  test('a failed write keeps the saved sidecar', () async {
    await File(sidecar).writeAsString('saved');
    bridge.formatPitchEdits = (_) => throw StateError('format failed');
    await expectLater(
      writePitchEdits(wav, _edits([0.05], [0])),
      throwsStateError,
    );
    expect(File(sidecar).readAsStringSync(), 'saved');
    expect(entries(), ['take.pitchedits.csv']);
  });

  test('editor undo and redo availability and per-frame edit flags', () {
    final ed = PitchEditor(
      rust.F0CandidatesData(
        timesS: Float64List.fromList([0.005, 0.015]),
        f0Hz: Float64List.fromList([200, 200]),
        candidatesHz: Float64List.fromList([200, 100, 200, 100]),
        maxCandidates: 2,
      ),
      timeStepS: 0.01,
      floorHz: 75,
      ceilingHz: 600,
    );
    expect(ed.canUndo, isFalse);
    expect(ed.canRedo, isFalse);
    expect(ed.chooseCandidate(1, 100), isTrue);
    expect(ed.isEdited(0), isFalse);
    expect(ed.isEdited(1), isTrue);
    expect(ed.canUndo, isTrue);
    expect(ed.undo(), isTrue);
    expect(ed.canUndo, isFalse);
    expect(ed.canRedo, isTrue);
    expect(ed.isEdited(1), isFalse);
    expect(ed.redo(), isTrue);
    expect(ed.canRedo, isFalse);
    expect(ed.chooseCandidate(5, 100), isFalse);
    expect(ed.chooseCandidate(1, 100), isFalse, reason: 'no change, no step');
  });
}
