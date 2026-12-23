import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import 'package:flutter/scheduler.dart';

import '../../analysis/analysis_controller.dart';
import '../../analysis/spectrogram_image.dart';
import '../../analysis/viewport_math.dart';
import '../numbers.dart';

const double kFreqAxisWidth = 44.0;
const double kTimeAxisHeight = 20.0;

/// Spectrogram image, placed by its own time range, with both axes.
class SpectrogramView extends StatelessWidget {
  const SpectrogramView({
    super.key,
    required this.controller,
    this.showImage = true,
  });

  final AnalysisController controller;

  /// When false, only the background and the axes are drawn.
  final bool showImage;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: AppLocalizations.of(context)!.spectrogramSemantics,
      child: _buildPlot(context),
    );
  }

  Widget _buildPlot(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textStyle = Theme.of(
      context,
    ).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant);
    return LayoutBuilder(
      builder: (context, constraints) {
        final plotWidth = constraints.maxWidth - kFreqAxisWidth;
        controller.plotWidthPx = plotWidth;
        SchedulerBinding.instance.addPostFrameCallback((_) {
          controller.requestSpectrogram(plotWidth.floor());
        });
        return AnimatedBuilder(
          animation: controller,
          builder: (context, _) => CustomPaint(
            size: Size.infinite,
            painter: _SpectrogramPainter(
              image: showImage ? controller.spectrogramImage : null,
              viewport: controller.viewport,
              displayMaxFreqHz: controller.sgMaxFreqHz,
              axisTextStyle: textStyle,
              l10n: AppLocalizations.of(context)!,
              axisColor: scheme.outlineVariant,
              background: Colors.white,
            ),
          ),
        );
      },
    );
  }
}

class _SpectrogramPainter extends CustomPainter {
  _SpectrogramPainter({
    required this.image,
    required this.viewport,
    required this.displayMaxFreqHz,
    required this.axisTextStyle,
    required this.l10n,
    required this.axisColor,
    required this.background,
  });

  final SpectrogramImage? image;
  final TimeViewport viewport;
  final double displayMaxFreqHz;
  final TextStyle? axisTextStyle;
  final AppLocalizations l10n;
  final Color axisColor;
  final Color background;

  @override
  void paint(Canvas canvas, Size size) {
    final plot = Rect.fromLTWH(
      kFreqAxisWidth,
      0,
      size.width - kFreqAxisWidth,
      size.height - kTimeAxisHeight,
    );
    // White is quiet, in both themes.
    canvas.drawRect(plot, Paint()..color = background);

    final img = image;
    if (img != null && img.t1 > img.t0) {
      canvas.save();
      canvas.clipRect(plot);
      final x0 = plot.left + timeToX(img.t0, viewport, plot.width);
      final x1 = plot.left + timeToX(img.t1, viewport, plot.width);
      // The top of the image is its own highest frequency.
      final topFrac = 1 - img.maxFreqHz / displayMaxFreqHz;
      final destTop = plot.top + topFrac * plot.height;
      canvas.drawImageRect(
        img.image,
        Rect.fromLTWH(
          0,
          0,
          img.image.width.toDouble(),
          img.image.height.toDouble(),
        ),
        Rect.fromLTRB(x0, destTop, x1, plot.bottom),
        Paint()..filterQuality = FilterQuality.low,
      );
      canvas.restore();
    }

    _paintFreqAxis(canvas, plot);
    _paintTimeAxis(canvas, plot, size);
  }

  void _paintFreqAxis(Canvas canvas, Rect plot) {
    final tickPaint = Paint()
      ..color = axisColor
      ..strokeWidth = 1;
    final stepHz = displayMaxFreqHz > 8000 ? 2000 : 1000;
    var free = double.infinity;
    for (var f = 0; f <= displayMaxFreqHz; f += stepHz) {
      final y = plot.bottom - f / displayMaxFreqHz * plot.height;
      canvas.drawLine(
        Offset(plot.left - 4, y),
        Offset(plot.left, y),
        tickPaint,
      );
      final tp = TextPainter(
        text: TextSpan(text: '${f ~/ 1000}k', style: axisTextStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      // On a low plot some ticks have no label.
      if (y + tp.height / 2 > free) continue;
      free = y - tp.height / 2;
      tp.paint(canvas, Offset(plot.left - 8 - tp.width, free));
    }
  }

  void _paintTimeAxis(Canvas canvas, Rect plot, Size size) {
    final tickPaint = Paint()
      ..color = axisColor
      ..strokeWidth = 1;
    final step = _timeStep(plot.width);
    // By index: adding steps drifts.
    final first = (viewport.t0 / step - 1e-9).ceil();
    final last = (viewport.t1 / step + 1e-9).floor();
    var free = double.negativeInfinity;
    for (var k = first; k <= last; k++) {
      final t = k * step;
      final x = plot.left + timeToX(t, viewport, plot.width);
      canvas.drawLine(
        Offset(x, plot.bottom),
        Offset(x, plot.bottom + 4),
        tickPaint,
      );
      final tp = _timeLabel(t, step);
      final double tx = (x - tp.width / 2).clamp(
        plot.left,
        math.max(plot.left, size.width - tp.width),
      );
      if (tx < free) continue;
      tp.paint(canvas, Offset(tx, plot.bottom + 5));
      free = tx + tp.width + 4;
    }
  }

  TextPainter _timeLabel(double t, double step) => TextPainter(
    text: TextSpan(text: _fmtTime(t, step), style: axisTextStyle),
    textDirection: TextDirection.ltr,
  )..layout();

  static const _timeSteps = [
    0.001,
    0.002,
    0.005,
    0.01,
    0.02,
    0.05,
    0.1,
    0.2,
    0.5,
    1.0,
    2.0,
    5.0,
    10.0,
    30.0,
    60.0,
    120.0,
    300.0,
    600.0,
    1200.0,
    3600.0,
  ];

  /// First round step with at most six intervals and room for the labels.
  double _timeStep(double width) => _timeSteps.firstWhere(
    (step) =>
        step >= viewport.span / 6 &&
        step / viewport.span * width >= _timeLabel(viewport.t1, step).width + 8,
    orElse: () => _timeSteps.last,
  );

  String _fmtTime(double t, double step) => step >= 60
      ? '${t ~/ 60}:${(t.round() % 60).toString().padLeft(2, '0')}'
      : step >= 1
      ? '${t.round()} s'
      : l10n.number(t, step >= 0.01 ? 2 : 3);

  @override
  bool shouldRepaint(_SpectrogramPainter old) =>
      old.image != image ||
      old.viewport != viewport ||
      old.l10n.localeName != l10n.localeName ||
      old.displayMaxFreqHz != displayMaxFreqHz;
}
