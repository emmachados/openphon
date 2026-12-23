import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/analysis/measurements.dart';
import 'package:openphon/src/analysis/view_prefs.dart';
import 'package:openphon/src/annotation/annotation_model.dart' as grid;
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/ui/analysis/overlay_painter.dart';
import 'package:openphon/src/ui/analysis/readout_panel.dart';

import 'analysis_harness.dart';

// The plot is 400 x 200 px at (44, 0); see overlay_painter_test.dart.
const _size = Size(444, 220);
const _plot = Rect.fromLTWH(44, 0, 400, 200);
const _minutes20 = 120000;

const _f0Color = Color(ViewPrefs.defaultPitchColor);
double _pitchY(double hz) => 200 - (hz - 75) / 525 * 200;

/// Frames of 10 ms with values from the frame number.
TestController _long({
  int frames = _minutes20,
  double Function(int i)? f0,
  double Function(int i)? db,
  List<double> Function(int i)? formants,
}) {
  final times = frameTimes(frames);
  final c = TestController()
    ..durationS = frames / 100
    ..viewport = TimeViewport(0, frames / 100);
  if (f0 != null) c.f0Track = f0Data(times, List.generate(frames, f0));
  if (db != null) {
    c.intensityTrack = intensityData(times, List.generate(frames, db));
  }
  if (formants != null) {
    c.formantTrack = formantData(times, List.generate(frames, formants));
  }
  return c;
}

/// Syllables of 15 frames with 5 unvoiced ones between them.
TestController _speech({int frames = _minutes20}) => _long(
  frames: frames,
  f0: (i) => i % 20 < 15 ? 120.0 + i % 97 : 0,
  db: (i) => i % 20 < 15 ? 70.0 + i % 7 : 45,
  formants: (i) => [500.0 + i % 300, 1500.0 + i % 500, 2500, 3500, 4500],
);

Future<CustomPainter> _painter(
  WidgetTester tester,
  AnalysisController c, {
  ViewPrefs prefs = const ViewPrefs(),
}) async {
  await tester.pumpWidget(
    localizedApp(
      Align(
        alignment: Alignment.topLeft,
        child: SizedBox.fromSize(
          size: _size,
          child: TrackOverlay(controller: c, viewPrefs: prefs),
        ),
      ),
    ),
  );
  return painterUnder(tester, find.byType(TrackOverlay));
}

Future<List<Invocation>> _paint(WidgetTester tester, AnalysisController c) =>
    _painter(tester, c).then((p) => recordPaint(p, _size));

List<Offset> _dots(List<Invocation> calls) => [
  for (final c in callsNamed(calls, #drawCircle))
    c.positionalArguments[0] as Offset,
];

Iterable<ui.Path> _paths(List<Invocation> calls) =>
    callsNamed(calls, #drawPath).map((c) => c.positionalArguments[0] as Path);

List<Rect> _squares(List<Invocation> calls) => [
  for (final c in callsNamed(calls, #drawRect))
    if ((c.positionalArguments[1] as Paint).color.toARGB32() ==
        _f0Color.toARGB32())
      c.positionalArguments[0] as Rect,
];

/// Draws every frame of every track.
void _drawEveryFrame(Canvas canvas, AnalysisController c) {
  canvas.save();
  canvas.clipRect(_plot);
  double x(double t) => 44 + (t - c.viewport.t0) / c.viewport.span * 400;
  final colors = const ViewPrefs().formants;
  final formants = c.formantTrack!;
  for (var i = 0; i < formants.timesS.length; i++) {
    final t = formants.timesS[i];
    if (t < c.viewport.t0 || t > c.viewport.t1) continue;
    if (c.tooQuietForFormants(t)) continue;
    for (var k = 0; k < formants.maxFormants; k++) {
      final hz = formants.formantsHz[i * formants.maxFormants + k];
      if (hz <= 0 || hz > 5000) continue;
      canvas.drawCircle(
        Offset(x(t), 200 - hz / 5000 * 200),
        1.6,
        Paint()..color = colors[k],
      );
    }
  }
  void line(Float64List times, double? Function(int i) y, Paint paint) {
    Path? path;
    for (var i = 0; i <= times.length; i++) {
      final near =
          i < times.length &&
          times[i] >= c.viewport.t0 - 0.05 &&
          times[i] <= c.viewport.t1 + 0.05;
      final at = near ? y(i) : null;
      if (at == null) {
        if (path != null) canvas.drawPath(path, paint);
        path = null;
      } else if (path == null) {
        path = Path()..moveTo(x(times[i]), at);
      } else {
        path.lineTo(x(times[i]), at);
      }
    }
  }

  final intensity = c.intensityTrack!;
  line(
    intensity.timesS,
    (i) => 200 - intensity.db[i] / 100 * 200,
    Paint()
      ..color = const Color(ViewPrefs.defaultIntensityColor)
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke,
  );
  final f0 = c.f0Track!;
  line(
    f0.timesS,
    (i) => f0.f0Hz[i] > 0 ? _pitchY(f0.f0Hz[i]) : null,
    Paint()
      ..color = _f0Color
      ..strokeWidth = 2.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round,
  );
  for (var i = 0; i < f0.timesS.length; i++) {
    if (!c.f0EditedMask![i] || !c.viewport.contains(f0.timesS[i])) continue;
    final at = Offset(x(f0.timesS[i]), 196.5);
    if (f0.f0Hz[i] > 0) {
      canvas.drawRect(
        Rect.fromCenter(
          center: Offset(at.dx, _pitchY(f0.f0Hz[i])),
          width: 5,
          height: 5,
        ),
        Paint()..color = _f0Color,
      );
    } else {
      final cross = Paint()
        ..color = _f0Color
        ..strokeWidth = 1.5;
      const d = Offset(2.5, 2.5);
      const e = Offset(2.5, -2.5);
      canvas.drawLine(at - d, at + d, cross);
      canvas.drawLine(at - e, at + e, cross);
    }
  }
  canvas.restore();
}

Future<Uint8List> _pixels(WidgetTester tester, void Function(Canvas) draw) =>
    tester
        .runAsync(() async {
          final recorder = ui.PictureRecorder();
          draw(Canvas(recorder)..scale(2.625));
          final image = await recorder.endRecording().toImage(1166, 578);
          final data = await image.toByteData();
          image.dispose();
          return data!.buffer.asUint8List();
        })
        .then((bytes) => bytes!);

/// Share of the plot that the tracks cover.
double _covered(Uint8List rgba) {
  var covered = 0;
  var all = 0;
  for (var y = 0; y < 525; y++) {
    for (var x = 116; x < 1165; x++) {
      all++;
      if (rgba[4 * (y * 1166 + x) + 3] > 127) covered++;
    }
  }
  return covered / all;
}

void main() {
  group('frames less than a pixel apart', () {
    testWidgets('the drawing is limited by the plot width', (tester) async {
      final c = _speech()..f0EditedMask = List.filled(_minutes20, true);
      final calls = await _paint(tester, c);
      const columns = 403;
      expect(_dots(calls).length, inInclusiveRange(1000, 5 * columns));
      expect(calls.length, lessThan(13 * columns));
      // Every frame would make 6000 strokes.
      for (final path in _paths(calls)) {
        for (final m in path.computeMetrics()) {
          expect(m.length, lessThan(200 * columns));
        }
      }
    });

    testWidgets('most of the spectrogram shows through', (tester) async {
      final painter = await _painter(tester, _speech());
      final pixels = await _pixels(tester, (c) => painter.paint(c, _size));
      expect(_covered(pixels), inInclusiveRange(0.02, 0.3));
    });

    testWidgets('intensity is the mean of the column', (tester) async {
      final c = _long(db: (i) => i.isEven ? 40 : 80);
      final line = _paths(await _paint(tester, c)).single.getBounds();
      expect(line.top, closeTo(80, 0.5));
      expect(line.bottom, closeTo(80, 0.5));
      expect(line.left, lessThanOrEqualTo(45));
      expect(line.right, greaterThanOrEqualTo(443));
    });

    testWidgets('F0 is a value that the column has', (tester) async {
      // As many frames at 150 Hz as at 300.
      final c = _long(f0: (i) => i.isEven ? 150 : 300);
      final line = _paths(await _paint(tester, c)).single.getBounds();
      expect(line.top, closeTo(_pitchY(150), 1e-3));
      expect(line.bottom, closeTo(_pitchY(150), 1e-3));
    });

    testWidgets('F0 breaks at unvoiced columns', (tester) async {
      // 3 s a column: voiced in the 11th and from the 21st to the 30th.
      bool voiced(int i) =>
          i >= 3000 && i < 3300 || i >= 6000 && i < 9000 && i % 300 != 299;
      final c = _long(f0: (i) => voiced(i) ? 200 : 0);
      final calls = await _paint(tester, c);
      expect(_paths(calls), isEmpty);
      final marks = [
        for (final p in callsNamed(calls, #drawPoints))
          ...p.positionalArguments[1] as List<Offset>,
      ];
      expect(marks, hasLength(11));
      expect(marks.first, offsetCloseTo(Offset(54.5, _pitchY(200)), 1e-3));
      expect(marks[1].dx, closeTo(64.5, 1e-3));
    });

    testWidgets('formants are those of a single frame', (tester) async {
      final c = _long(formants: (i) => i.isEven ? [300, 2300] : [700, 1100]);
      final dots = _dots(await _paint(tester, c));
      expect(dots.length, inInclusiveRange(796, 806));
      double y(double hz) => 200 - hz / 25;
      for (var i = 0; i < dots.length; i += 2) {
        expect(dots[i].dx, dots[i + 1].dx);
        expect((
          dots[i].dy,
          dots[i + 1].dy,
        ), anyOf((y(300), y(2300)), (y(700), y(1100))));
      }
    });

    testWidgets('formants skip the frames that are too quiet', (tester) async {
      // Only the first frame of each column is loud.
      final c = _long(
        db: (i) => i % 300 == 0 ? 70 : 30,
        formants: (i) => i % 300 == 0 ? [500] : [1000],
      );
      final dots = _dots(await _paint(tester, c));
      expect(dots.length, greaterThan(395));
      expect(dots.map((d) => d.dy), everyElement(180));
    });

    testWidgets('moving the view does not change what a column shows', (
      tester,
    ) async {
      final c = _speech()..viewport = const TimeViewport(100, 200);
      Future<Set<String>> dots() async => {
        for (final d in _dots(await _paint(tester, c)))
          if (d.dx > 60 && d.dx < 420)
            '${(c.viewport.t0 + (d.dx - 44) / 4).toStringAsFixed(3)} '
                '${d.dy.toStringAsFixed(3)}',
      };
      final before = await dots();
      c.viewport = const TimeViewport(100.6, 200.6);
      final after = await dots();
      expect(before.length, greaterThan(1000));
      expect(
        before.intersection(after).length,
        greaterThan(0.98 * before.length),
      );
    });
  });

  testWidgets('from one pixel a frame, the drawing has every frame', (
    tester,
  ) async {
    final c = _speech(frames: 3000);
    c.f0EditedMask = List.generate(3000, (i) => i % 200 > 185);
    for (final viewport in const [
      TimeViewport(10, 14),
      TimeViewport(12.345, 14.3),
      TimeViewport(0, 0.5),
      TimeViewport(29, 30),
    ]) {
      c.viewport = viewport;
      final painter = await _painter(tester, c);
      final drawn = await _pixels(tester, (canvas) {
        painter.paint(canvas, _size);
        _hideAxis(canvas);
      });
      final all = await _pixels(tester, (canvas) {
        _drawEveryFrame(canvas, c);
        _hideAxis(canvas);
      });
      expect(listEquals(drawn, all), isTrue, reason: '${viewport.span} s');
    }
  });

  group('corrected frames in the whole view', () {
    TestController corrected() {
      final c = _speech();
      final f0 = c.f0Track!.f0Hz;
      final mask = List.filled(_minutes20, false);
      for (var i = 30000; i < 30200; i++) {
        mask[i] = true;
        f0[i] = 400;
      }
      for (var i = 60000; i < 60200; i++) {
        mask[i] = true;
        f0[i] = 0;
      }
      mask[90000] = true;
      f0[90000] = 350;
      return c..f0EditedMask = mask;
    }

    testWidgets('each stretch has its marks', (tester) async {
      final calls = await _paint(tester, corrected());
      final squares = _squares(calls);
      expect(squares, hasLength(2));
      expect(squares[0].center, offsetCloseTo(Offset(144.5, _pitchY(400)), .1));
      expect(squares[1].center, offsetCloseTo(Offset(344.5, _pitchY(350)), .1));
      expect(squares[0].size, const Size(5, 5));
      final crosses = callsNamed(calls, #drawLine).toList();
      expect(crosses, hasLength(2));
      expect(
        (crosses[0].positionalArguments[0] as Offset).dx,
        closeTo(242, 0.1),
      );
    });

    testWidgets('the marks change the picture around them', (tester) async {
      final c = corrected();
      final marked = await _painter(tester, c);
      final with_ = await _pixels(tester, (k) => marked.paint(k, _size));
      c.f0EditedMask = null;
      final plain = await _painter(tester, c);
      final without = await _pixels(tester, (k) => plain.paint(k, _size));
      var changed = 0;
      for (var i = 0; i < with_.length; i += 4) {
        if (with_[i] != without[i]) changed++;
      }
      // Three marks of at least 5 px a side, at 2.625 dots a pixel.
      expect(changed, greaterThan(3 * 5 * 5 * 2.6 * 2.6 * 0.8));
    });
  });

  testWidgets('the readout and the measurements use every frame', (
    tester,
  ) async {
    final c = _speech();
    final f0 = Float64List.fromList(c.f0Track!.f0Hz);
    final db = Float64List.fromList(c.intensityTrack!.db);
    final formants = Float64List.fromList(c.formantTrack!.formantsHz);
    const tier = grid.IntervalTierModel(
      name: 'v',
      intervals: [grid.Interval(0, 600, 'a'), grid.Interval(600, 600.1, 'b')],
    );
    String csv() => measurementsCsv(
      'v',
      measureIntervals(
        tier,
        f0: c.f0Track,
        intensity: c.intensityTrack,
        formants: c.formantTrack,
      ),
    );
    final before = csv();
    await _paint(tester, c);
    expect(csv(), before);
    expect(c.f0Track!.f0Hz, f0);
    expect(c.intensityTrack!.db, db);
    expect(c.formantTrack!.formantsHz, formants);
    // Four frames under the same pixel.
    await tester.pumpWidget(localizedApp(ReadoutPanel(controller: c)));
    for (var i = 60000; i < 60004; i++) {
      c.setCursor(i / 100);
      await tester.pump();
      expect(find.text('F0 ${120 + i % 97}.0 Hz'), findsOneWidget);
      expect(find.text('Intensity ${70 + i % 7}.0 dB'), findsOneWidget);
      expect(find.text('F1 ${500 + i % 300} Hz'), findsOneWidget);
    }
  });

  group('an almost silent recording', () {
    const notice =
        'Almost silent recording: the spectrogram exaggerates the noise and '
        'formants are not shown.';

    testWidgets('has no formants in the plot, whatever the zoom', (
      tester,
    ) async {
      for (final frames in [100, _minutes20]) {
        final c = _speech(frames: frames)..peakDbfs = -60.1;
        expect(_dots(await _paint(tester, c)), isEmpty);
        // Quiet speech, and an unknown peak.
        for (final peak in [-59.9, null]) {
          c.peakDbfs = peak;
          expect(_dots(await _paint(tester, c)), isNotEmpty);
        }
      }
    });

    testWidgets('has no formants at the cursor either', (tester) async {
      final c = _speech(frames: 100)..setCursor(0.5);
      await tester.pumpWidget(localizedApp(ReadoutPanel(controller: c)));
      expect(find.textContaining(RegExp(r'^F1 \d')), findsOneWidget);
      c
        ..peakDbfs = -80
        ..notifyListeners();
      await tester.pump();
      expect(find.textContaining(RegExp(r'^F1 \d')), findsNothing);
      expect(find.text('F1 —'), findsOneWidget);
    });

    testWidgets('is announced in the editor', (tester) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final c = TestController();
      await pumpAnalysisView(tester, c, db: db);
      expect(find.text(notice), findsNothing);
      c
        ..peakDbfs = -80
        ..notifyListeners();
      await tester.pump();
      expect(find.text(notice), findsOneWidget);
    });
  });
}

/// The labels of the pitch axis are not compared.
void _hideAxis(Canvas canvas) => canvas.drawRect(
  const Rect.fromLTWH(410, 0, 34, 220),
  Paint()..blendMode = BlendMode.clear,
);
