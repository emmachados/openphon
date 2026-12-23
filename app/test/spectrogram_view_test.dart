import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/analysis/spectrogram_image.dart';
import 'package:openphon/src/ui/analysis/spectrogram_view.dart';

import 'analysis_harness.dart';

// Plot of 400 x 200 px at (44, 0). Default viewport 0..1 s and 0..5000 Hz:
// x = 44 + 400 t, y = 200 - f / 25.
const _size = Size(444, 220);
const _plot = Rect.fromLTWH(44, 0, 400, 200);

ui.Image _image(int width, int height) {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = Colors.black,
  );
  return recorder.endRecording().toImageSync(width, height);
}

TestController _controller({double durationS = 1}) => TestController()
  ..durationS = durationS
  ..viewport = TimeViewport(0, durationS);

Future<List<Invocation>> _paint(
  WidgetTester tester,
  AnalysisController c, {
  bool showImage = true,
  Size size = _size,
}) async {
  await tester.pumpWidget(
    localizedApp(
      Align(
        alignment: Alignment.topLeft,
        child: SizedBox.fromSize(
          size: size,
          child: SpectrogramView(controller: c, showImage: showImage),
        ),
      ),
    ),
  );
  return recordPaint(painterUnder(tester, find.byType(SpectrogramView)), size);
}

List<(Offset, Offset)> _lines(List<Invocation> calls) => [
  for (final c in callsNamed(calls, #drawLine))
    (c.positionalArguments[0] as Offset, c.positionalArguments[1] as Offset),
];

List<(ui.Paragraph, Offset)> _labels(List<Invocation> calls) => [
  for (final c in callsNamed(calls, #drawParagraph))
    (
      c.positionalArguments[0] as ui.Paragraph,
      c.positionalArguments[1] as Offset,
    ),
];

/// The ticks of the frequency axis end at the left edge of the plot.
List<double> _freqTickYs(List<Invocation> calls) => [
  for (final (a, b) in _lines(calls))
    if (b.dx == _plot.left && a.dx == _plot.left - 4) b.dy,
];

List<double> _timeTickXs(List<Invocation> calls, {double bottom = 200}) => [
  for (final (a, b) in _lines(calls))
    if (a.dy == bottom && b.dy == bottom + 4) a.dx,
];

void main() {
  testWidgets('without an image only the axes show', (tester) async {
    final calls = await _paint(tester, _controller());
    final background = calls.first;
    expect(background.memberName, #drawRect);
    expect(background.positionalArguments[0], _plot);
    expect(
      (background.positionalArguments[1] as Paint).color,
      sameColor(Colors.white),
    );
    expect(callsNamed(calls, #drawImageRect), isEmpty);
    expect(_freqTickYs(calls), isNotEmpty);
    expect(_timeTickXs(calls), isNotEmpty);
  });

  testWidgets('the image is placed by its own range', (tester) async {
    final c = _controller()
      ..spectrogramImage = SpectrogramImage(
        image: _image(8, 4),
        t0: 0.25,
        t1: 0.75,
        maxFreqHz: 4000,
      );
    final calls = await _paint(tester, c);
    final names = calls.map((c) => c.memberName).toList();
    final draw = callsNamed(calls, #drawImageRect).single;
    expect(draw.positionalArguments[1], const Rect.fromLTWH(0, 0, 8, 4));
    // 4000 of 5000 Hz: a fifth of the way down.
    expect(
      draw.positionalArguments[2],
      rectCloseTo(const Rect.fromLTRB(144, 40, 344, 200)),
    );
    final clipAt = names.indexOf(#clipRect);
    expect(calls[clipAt].positionalArguments.first, _plot);
    expect(names[clipAt - 1], #save);
    expect(names.indexOf(#drawImageRect), greaterThan(clipAt));
    expect(names.indexOf(#restore), greaterThan(names.indexOf(#drawImageRect)));
  });

  testWidgets('a stale image keeps its position', (tester) async {
    final c = _controller(durationS: 2)
      ..viewport = const TimeViewport(0.5, 1.5)
      ..spectrogramImage = SpectrogramImage(
        image: _image(8, 4),
        t0: 0.25,
        t1: 0.75,
        maxFreqHz: 5000,
      );
    final draw = callsNamed(await _paint(tester, c), #drawImageRect).single;
    // x = 44 + 400 (t - 0.5).
    expect(
      draw.positionalArguments[2],
      rectCloseTo(const Rect.fromLTRB(-56, 0, 144, 200)),
    );
  });

  testWidgets('the layer toggle hides only the image', (tester) async {
    final c = _controller()
      ..spectrogramImage = SpectrogramImage(
        image: _image(8, 4),
        t0: 0,
        t1: 1,
        maxFreqHz: 5000,
      );
    final shown = await _paint(tester, c);
    final hidden = await _paint(tester, c, showImage: false);
    expect(callsNamed(hidden, #drawImageRect), isEmpty);
    expect(hidden.first.positionalArguments[0], _plot);
    expect(_freqTickYs(hidden), _freqTickYs(shown));
    expect(_timeTickXs(hidden), _timeTickXs(shown));
  });

  testWidgets('an image with an empty time range is not drawn', (tester) async {
    final c = _controller()
      ..spectrogramImage = SpectrogramImage(
        image: _image(1, 1),
        t0: 0.5,
        t1: 0.5,
        maxFreqHz: 5000,
      );
    expect(callsNamed(await _paint(tester, c), #drawImageRect), isEmpty);
  });

  testWidgets('frequency ticks every kHz or 2 kHz', (tester) async {
    final c = _controller();
    final at5k = await _paint(tester, c);
    expect(_freqTickYs(at5k), [200, 160, 120, 80, 40, 0]);
    final labels = _labels(at5k);
    // Centered on the tick, right-aligned 8 px left of the plot.
    final freqLabels = [
      for (final (p, o) in labels)
        if (o.dx + p.maxIntrinsicWidth <= _plot.left - 7) (p, o),
    ];
    expect(freqLabels, hasLength(6));
    for (var i = 0; i < 6; i++) {
      final (p, o) = freqLabels[i];
      expect(o.dy + p.height / 2, closeTo(200 - 40.0 * i, 1e-6));
      expect(o.dx + p.maxIntrinsicWidth, closeTo(_plot.left - 8, 1));
    }

    c.settings = c.settings.copyWith(spectrogramMaxFreqHz: 8000);
    expect(_freqTickYs(await _paint(tester, c)), [
      for (var k = 0; k <= 8; k++) 200 - k * 25.0,
    ]);
    c.settings = c.settings.copyWith(spectrogramMaxFreqHz: 10000);
    expect(_freqTickYs(await _paint(tester, c)), [200, 160, 120, 80, 40, 0]);
  });

  testWidgets('frequency labels do not pile up on a low plot', (tester) async {
    final calls = await _paint(
      tester,
      _controller(),
      size: const Size(444, 60),
    );
    final labels = [
      for (final (p, o) in _labels(calls))
        if (o.dx + p.maxIntrinsicWidth <= _plot.left - 7)
          (o.dy, o.dy + p.height),
    ];
    expect(labels.length, greaterThan(1));
    for (var i = 1; i < labels.length; i++) {
      expect(labels[i].$2, lessThanOrEqualTo(labels[i - 1].$1));
    }
  });

  testWidgets('time ticks fall on round steps', (tester) async {
    // 1 s: the first step from 1/6 s is 0.2 s.
    final c = _controller();
    expect(
      _timeTickXs(await _paint(tester, c)),
      [44, 124, 204, 284, 364, 444].map((x) => closeTo(x, 1e-6)).toList(),
    );
    // 2 s: 0.5 s.
    final d = _controller(durationS: 2);
    expect(
      _timeTickXs(await _paint(tester, d)),
      [44, 144, 244, 344, 444].map((x) => closeTo(x, 1e-6)).toList(),
    );
    // 0.5..1.5 s: multiples of 0.2.
    d.viewport = const TimeViewport(0.5, 1.5);
    expect(
      _timeTickXs(await _paint(tester, d)),
      [84, 164, 244, 324, 404].map((x) => closeTo(x, 1e-6)).toList(),
    );
  });

  testWidgets('long views tick in minutes, with room for every label', (
    tester,
  ) async {
    // 600 s: the first step from 100 s is 2 min.
    final calls = await _paint(tester, _controller(durationS: 600));
    expect(_timeTickXs(calls), [
      for (var k = 0; k <= 5; k++) closeTo(44 + 80.0 * k, 1e-6),
    ]);
  });

  for (final (name, viewport, width) in [
    ('20 minutes on a phone', const TimeViewport(0, 1200), 360.0),
    ('20 minutes beside the controls', const TimeViewport(0, 1205), 260.0),
    (
      '20 ms late in a recording',
      const TimeViewport(1187.004, 1187.024),
      360.0,
    ),
    ('half a second', const TimeViewport(0, 0.5), 200.0),
  ]) {
    testWidgets('time labels never touch: $name', (tester) async {
      final c = _controller(durationS: 1205)..viewport = viewport;
      final calls = await _paint(tester, c, size: Size(width, 220));
      final labels = [
        for (final (p, o) in _labels(calls))
          if (o.dy == 205) (o.dx, o.dx + p.longestLine),
      ];
      expect(labels.length, greaterThan(1));
      for (var i = 1; i < labels.length; i++) {
        expect(labels[i].$1, greaterThan(labels[i - 1].$2));
      }
    });
  }

  testWidgets('time labels stay inside the view at both ends', (tester) async {
    final calls = await _paint(tester, _controller());
    final timeLabels = [
      for (final (p, o) in _labels(calls))
        if (o.dy == 205) (p, o),
    ];
    expect(timeLabels, hasLength(6));
    final (first, firstAt) = timeLabels.first;
    final (last, lastAt) = timeLabels.last;
    expect(firstAt.dx, _plot.left);
    expect(lastAt.dx + last.maxIntrinsicWidth, closeTo(_size.width, 1));
    expect(first.height, greaterThan(0));
  });

  group('time axis end tick', () {
    testWidgets('is drawn when the viewport ends on a step', (tester) async {
      // 0.12 s: ticks at 0, 0.02, ..., 0.12.
      final c = _controller(durationS: 0.12);
      expect(_timeTickXs(await _paint(tester, c)), hasLength(7));
    });
  });

  testWidgets('requests an image one column per plot pixel', (tester) async {
    final c = _controller();
    await _paint(tester, c, size: const Size(444.7, 220));
    expect(c.spectrogramRequests.last, 400);
    await _paint(tester, c, size: const Size(544, 220));
    expect(c.spectrogramRequests.last, 500);
  });

  testWidgets('exposes its purpose to assistive technology', (tester) async {
    final handle = tester.ensureSemantics();
    await _paint(tester, _controller());
    expect(
      find.bySemanticsLabel('Spectrogram. Tap to read values at a point.'),
      findsOneWidget,
    );
    handle.dispose();
  });
}
