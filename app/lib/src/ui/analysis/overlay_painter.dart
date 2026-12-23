import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../analysis/analysis_controller.dart';
import '../../analysis/view_prefs.dart';
import '../../analysis/viewport_math.dart';
import '../../rust/api/core.dart' as rust;
import '../tile_meta.dart' show silentPeakDbfs;
import 'spectrogram_view.dart';

/// Same limit as in the library.
bool almostSilent(AnalysisController c) => (c.peakDbfs ?? 0) < silentPeakDbfs;

/// Tracks over the spectrogram, as in Praat: F0 from the pitch floor to the
/// ceiling, intensity from 0 to 100 dB, formants as dots.
class TrackOverlay extends StatelessWidget {
  const TrackOverlay({
    super.key,
    required this.controller,
    required this.viewPrefs,
  });

  final AnalysisController controller;
  final ViewPrefs viewPrefs;

  @override
  Widget build(BuildContext context) {
    // Screen readers get the values from the readout panel.
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: controller,
          builder: (context, _) => CustomPaint(
            size: Size.infinite,
            painter: _TrackPainter(controller, viewPrefs),
          ),
        ),
      ),
    );
  }
}

class _TrackPainter extends CustomPainter {
  _TrackPainter(this.c, this.view)
    : viewport = c.viewport,
      f0 = c.f0Track,
      edited = c.f0EditedMask,
      candidates = c.pitchEditMode ? c.f0Candidates : null,
      intensity = c.intensityTrack,
      formants = almostSilent(c) ? null : c.formantTrack,
      maxFreqHz = c.sgMaxFreqHz,
      pitchFloorHz = c.pitchFloorHz,
      pitchCeilingHz = c.pitchCeilingHz;

  final AnalysisController c;
  final ViewPrefs view;
  final TimeViewport viewport;
  final rust.F0TrackData? f0;
  final List<bool>? edited;
  final rust.F0CandidatesData? candidates;
  final rust.IntensityTrackData? intensity;
  final rust.FormantTrackData? formants;
  final double maxFreqHz;
  final double pitchFloorHz;
  final double pitchCeilingHz;

  Color get _f0Color => view.pitch;
  Color get _intensityColor => view.intensity;

  @override
  void paint(Canvas canvas, Size size) {
    final plot = Rect.fromLTWH(
      kFreqAxisWidth,
      0,
      size.width - kFreqAxisWidth,
      size.height - kTimeAxisHeight,
    );
    if (plot.width <= 0) return;
    canvas.save();
    canvas.clipRect(plot);
    if (view.showFormants) _paintFormants(canvas, plot);
    if (view.showIntensity) _paintIntensity(canvas, plot);
    if (view.showPitch || candidates != null) {
      _paintCandidates(canvas, plot);
      _paintF0(canvas, plot);
      _paintEdited(canvas, plot);
    }
    canvas.restore();
    if (view.showPitch) _paintF0Axis(canvas, plot);
  }

  /// Whether frames are less than a pixel apart. A column then shows its mean
  /// intensity, its median F0 and the formants of its middle frame.
  bool _crowded(Float64List times, Rect plot) =>
      times.length > 1 &&
      (times[1] - times[0]) / viewport.span * plot.width < 1 - 1e-6;

  /// Pixel columns of [plot] with their frames, counted from time 0: they keep
  /// their frames while the view moves.
  Iterable<({double midS, int from, int to})> _columns(
    Float64List times,
    Rect plot,
  ) sync* {
    final width = viewport.span / plot.width;
    final last = (viewport.t1 / width).ceil();
    var k = (viewport.t0 / width).floor() - 1;
    var from = firstFrame(times, k * width);
    for (; k <= last; k++) {
      final to = firstFrame(times, (k + 1) * width);
      if (to > from) yield (midS: (k + 0.5) * width, from: from, to: to);
      from = to;
    }
  }

  /// A line through the values of a track, broken where it has none.
  void _paintLine(
    Canvas canvas,
    Rect plot,
    Paint paint,
    Float64List times, {
    required double? Function(int frame) valueOf,
    required double Function(List<double> values) summary,
    required double Function(double value) toY,
  }) {
    double toX(double t) => plot.left + timeToX(t, viewport, plot.width);
    if (_crowded(times, plot)) {
      var line = <Offset>[];
      void end() {
        if (line.length == 1) {
          canvas.drawPoints(ui.PointMode.points, line, paint);
        } else if (line.length > 1) {
          canvas.drawPath(Path()..addPolygon(line, false), paint);
        }
        line = [];
      }

      for (final c in _columns(times, plot)) {
        final values = [for (var i = c.from; i < c.to; i++) ?valueOf(i)];
        final goesOn =
            c.from > 0 &&
            valueOf(c.from - 1) != null &&
            valueOf(c.from) != null;
        if (!goesOn) end();
        if (values.isNotEmpty) {
          line.add(Offset(toX(c.midS), toY(summary(values))));
        }
      }
      end();
      return;
    }
    final to = firstFrame(times, viewport.t1 + 0.05, after: true);
    Path? path;
    for (var i = firstFrame(times, viewport.t0 - 0.05); i < to; i++) {
      final value = valueOf(i);
      if (value == null) {
        if (path != null) canvas.drawPath(path, paint);
        path = null;
        continue;
      }
      final x = toX(times[i]);
      final y = toY(value);
      if (path == null) {
        path = Path()..moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    if (path != null) canvas.drawPath(path, paint);
  }

  void _paintF0(Canvas canvas, Rect plot) {
    final track = f0;
    if (track == null) return;
    _paintLine(
      canvas,
      plot,
      Paint()
        ..color = _f0Color
        ..strokeWidth = 2.5 * view.markScale
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round,
      track.timesS,
      valueOf: (i) => track.f0Hz[i] > 0 ? track.f0Hz[i] : null,
      summary: _median,
      toY: (hz) => _pitchY(hz, plot),
    );
  }

  /// The lower of the middle two when even: the mean of a value and its octave
  /// would be the F0 of neither.
  static double _median(List<double> values) =>
      (values..sort())[(values.length - 1) ~/ 2];

  static double _mean(List<double> values) =>
      values.reduce((a, b) => a + b) / values.length;

  double _pitchY(double hz, Rect plot) =>
      plot.bottom -
      ((hz - pitchFloorHz) / (pitchCeilingHz - pitchFloorHz)).clamp(0.0, 1.0) *
          plot.height;

  /// Voiced candidates as rings, when there is room for them.
  void _paintCandidates(Canvas canvas, Rect plot) {
    final cands = candidates;
    if (cands == null || !c.candidatesFit(plot.width)) return;
    final paint = Paint()
      ..color = _f0Color.withValues(alpha: 0.55)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final k = cands.maxCandidates;
    final to = firstFrame(cands.timesS, viewport.t1, after: true);
    for (var i = firstFrame(cands.timesS, viewport.t0); i < to; i++) {
      final x = plot.left + timeToX(cands.timesS[i], viewport, plot.width);
      for (var j = 0; j < k; j++) {
        final hz = cands.candidatesHz[i * k + j];
        if (hz <= 0) continue;
        canvas.drawCircle(
          Offset(x, _pitchY(hz, plot)),
          3 * view.markScale,
          paint,
        );
      }
    }
  }

  /// Corrected frames: a square if voiced, a cross at the floor if unvoiced, at
  /// most one of each per pixel column.
  void _paintEdited(Canvas canvas, Rect plot) {
    final track = f0;
    final mask = edited;
    if (track == null || mask == null) return;
    final fill = Paint()..color = _f0Color;
    final cross = Paint()
      ..color = _f0Color
      ..strokeWidth = 1.5;
    final r = 2.5 * view.markScale;
    Offset place(double t, double hz) => Offset(
      plot.left + timeToX(t, viewport, plot.width),
      hz > 0 ? _pitchY(hz, plot) : plot.bottom - r - 1,
    );
    void mark(double hz, Offset at) {
      if (hz > 0) {
        canvas.drawRect(
          Rect.fromCenter(center: at, width: 2 * r, height: 2 * r),
          fill,
        );
      } else {
        canvas.drawLine(at + Offset(-r, -r), at + Offset(r, r), cross);
        canvas.drawLine(at + Offset(-r, r), at + Offset(r, -r), cross);
      }
    }

    final times = track.timesS;
    if (_crowded(times, plot)) {
      final marks = <(double, Offset)>[];
      for (final column in _columns(times, plot)) {
        final set = [
          for (var i = column.from; i < column.to; i++)
            if (mask[i]) track.f0Hz[i],
        ];
        final voiced = [
          for (final hz in set)
            if (hz > 0) hz,
        ];
        for (final hz in [
          if (voiced.isNotEmpty) _median(voiced),
          if (voiced.length < set.length) 0.0,
        ]) {
          marks.add((hz, place(column.midS, hz)));
        }
      }
      final edge = Paint()..color = Colors.white;
      for (final (_, at) in marks) {
        canvas.drawRect(Rect.fromCircle(center: at, radius: r + 1.5), edge);
      }
      for (final (hz, at) in marks) {
        mark(hz, at);
      }
      return;
    }
    final to = firstFrame(times, viewport.t1, after: true);
    for (var i = firstFrame(times, viewport.t0); i < to; i++) {
      if (mask[i]) mark(track.f0Hz[i], place(times[i], track.f0Hz[i]));
    }
  }

  void _paintIntensity(Canvas canvas, Rect plot) {
    final track = intensity;
    if (track == null) return;
    _paintLine(
      canvas,
      plot,
      Paint()
        ..color = _intensityColor
        ..strokeWidth = 1.5 * view.markScale
        ..style = PaintingStyle.stroke,
      track.timesS,
      valueOf: (i) {
        final db = track.db[i];
        return db.isFinite && db >= -250 ? db : null;
      },
      summary: _mean,
      toY: (db) => plot.bottom - (db / 100).clamp(0.0, 1.0) * plot.height,
    );
  }

  void _paintFormants(Canvas canvas, Rect plot) {
    final track = formants;
    if (track == null) return;
    final paints = [for (final color in view.formants) Paint()..color = color];
    final n = track.maxFormants;
    final maxFreq = c.sgMaxFreqHz;
    final times = track.timesS;
    void dots(int i) {
      final x = plot.left + timeToX(times[i], viewport, plot.width);
      for (var k = 0; k < n; k++) {
        final hz = track.formantsHz[i * n + k];
        if (hz <= 0 || hz > maxFreq) continue;
        final y = plot.bottom - hz / maxFreq * plot.height;
        canvas.drawCircle(
          Offset(x, y),
          1.6 * view.markScale,
          paints[k % paints.length],
        );
      }
    }

    if (_crowded(times, plot)) {
      for (final column in _columns(times, plot)) {
        int? nearest;
        for (var i = column.from; i < column.to; i++) {
          if (c.tooQuietForFormants(times[i])) continue;
          if (nearest == null ||
              (times[i] - column.midS).abs() <
                  (times[nearest] - column.midS).abs()) {
            nearest = i;
          }
        }
        if (nearest != null) dots(nearest);
      }
      return;
    }
    final to = firstFrame(times, viewport.t1, after: true);
    for (var i = firstFrame(times, viewport.t0); i < to; i++) {
      if (!c.tooQuietForFormants(times[i])) dots(i);
    }
  }

  void _paintF0Axis(Canvas canvas, Rect plot) {
    final style = TextStyle(color: _f0Color, fontSize: 10);
    for (final hz in [c.pitchFloorHz, c.pitchCeilingHz]) {
      final frac =
          ((hz - c.pitchFloorHz) / (c.pitchCeilingHz - c.pitchFloorHz));
      final y = plot.bottom - frac * plot.height;
      final tp = TextPainter(
        text: TextSpan(text: '${hz.round()}', style: style),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(
        canvas,
        Offset(
          plot.right - tp.width - 2,
          (y - tp.height / 2).clamp(
            plot.top,
            math.max(plot.top, plot.bottom - tp.height),
          ),
        ),
      );
    }
  }

  @override
  bool shouldRepaint(_TrackPainter old) =>
      old.viewport != viewport ||
      old.f0 != f0 ||
      old.edited != edited ||
      old.candidates != candidates ||
      old.intensity != intensity ||
      old.formants != formants ||
      old.maxFreqHz != maxFreqHz ||
      old.pitchFloorHz != pitchFloorHz ||
      old.pitchCeilingHz != pitchCeilingHz ||
      old.view != view;
}
