import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/rust/api/core.dart' as rust;
import 'package:openphon/src/ui/analysis/waveform_view.dart';

import 'analysis_harness.dart';

// Midline y = 55, full scale 55 * 0.95 = 52.25 px. Four buckets over 0..1 s,
// centered at 0.125, 0.375, 0.625 and 0.875 s.
const _size = Size(400, 110);

EnvelopeSlice _slice() => EnvelopeSlice(
  0,
  1,
  rust.WaveformEnvelope(
    min: Float32List.fromList([-0.5, -1, 0, -2]),
    max: Float32List.fromList([0.5, 1, 0, 2]),
  ),
);

Future<List<(Offset, Offset)>> _paint(
  WidgetTester tester,
  AnalysisController c, {
  Size size = _size,
}) async {
  await tester.pumpWidget(
    localizedApp(
      Align(
        alignment: Alignment.topLeft,
        child: SizedBox.fromSize(
          size: size,
          child: WaveformView(controller: c),
        ),
      ),
    ),
  );
  final calls = recordPaint(
    painterUnder(tester, find.byType(WaveformView)),
    size,
  );
  expect(calls.every((c) => c.memberName == #drawLine), isTrue);
  return [
    for (final c in calls)
      (c.positionalArguments[0] as Offset, c.positionalArguments[1] as Offset),
  ];
}

TestController _controller() => TestController()
  ..durationS = 2
  ..viewport = const TimeViewport(0, 1);

void main() {
  testWidgets('without an envelope only the midline is drawn', (tester) async {
    final lines = await _paint(tester, _controller());
    expect(lines, [(const Offset(0, 55), const Offset(400, 55))]);
  });

  testWidgets('an empty envelope draws only the midline', (tester) async {
    final c = _controller()
      ..envelope = EnvelopeSlice(
        0,
        1,
        rust.WaveformEnvelope(min: Float32List(0), max: Float32List(0)),
      );
    expect(await _paint(tester, c), hasLength(1));
  });

  testWidgets('each bucket is a line from max to min', (tester) async {
    final c = _controller()..envelope = _slice();
    final lines = await _paint(tester, c);
    expect(lines.skip(1).toList(), [
      (const Offset(50, 28.375), const Offset(50, 81.625)),
      (const Offset(150, 2.25), const Offset(150, 107.75)),
      // Silence: 1 px.
      (const Offset(250, 54.5), const Offset(250, 55.5)),
      // Beyond full scale: ±52.25 px.
      (const Offset(350, 2.25), const Offset(350, 107.75)),
    ]);
  });

  testWidgets('the last envelope is shifted while panning', (tester) async {
    final c = _controller()
      ..envelope = _slice()
      ..viewport = const TimeViewport(0.5, 1.5);
    // x = (t - 0.5) * 400: only the buckets at 0.625 and 0.875 s.
    final xs = [for (final (a, _) in (await _paint(tester, c)).skip(1)) a.dx];
    expect(xs, [50, 150]);
  });

  testWidgets('while zooming the last envelope is stretched', (tester) async {
    final c = _controller()
      ..envelope = _slice()
      ..viewport = const TimeViewport(0, 0.5);
    // x = t * 800: buckets at 0.125 and 0.375 s.
    final xs = [for (final (a, _) in (await _paint(tester, c)).skip(1)) a.dx];
    expect(xs, [100, 300]);
  });

  testWidgets('line colors follow the theme', (tester) async {
    final c = _controller()..envelope = _slice();
    await _paint(tester, c);
    final scheme = Theme.of(
      tester.element(find.byType(WaveformView)),
    ).colorScheme;
    final canvas = TestRecordingCanvas();
    painterUnder(tester, find.byType(WaveformView)).paint(canvas, _size);
    final paints = [
      for (final r in canvas.invocations)
        (r.invocation.positionalArguments[2] as Paint).color,
    ];
    expect(paints.first, sameColor(scheme.outlineVariant));
    expect(paints.skip(1), everyElement(sameColor(scheme.primary)));
  });

  testWidgets('requests one envelope bucket per pixel of strip width', (
    tester,
  ) async {
    final c = _controller();
    await _paint(tester, c, size: const Size(400.9, 110));
    expect(c.envelopeRequests.last, 400);
    await _paint(tester, c, size: const Size(320, 110));
    expect(c.envelopeRequests.last, 320);
  });

  testWidgets('is labelled for assistive technology', (tester) async {
    final handle = tester.ensureSemantics();
    await _paint(tester, _controller());
    expect(find.bySemanticsLabel('Waveform'), findsOneWidget);
    handle.dispose();
  });
}
