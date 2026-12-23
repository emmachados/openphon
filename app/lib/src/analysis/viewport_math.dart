import 'dart:typed_data';

import 'analysis_controller.dart';

/// Pixel-x of time [t] within a viewport painted at [width] px.
double timeToX(double t, TimeViewport vp, double width) =>
    (t - vp.t0) / vp.span * width;

/// Time at pixel-x [x] within a viewport painted at [width] px.
double xToTime(double x, TimeViewport vp, double width) =>
    vp.t0 + (x / width) * vp.span;

/// Index of the first of the ascending [times] at or after [t] (only after,
/// with [after]); their number when there is none.
int firstFrame(Float64List times, double t, {bool after = false}) {
  var lo = 0;
  var hi = times.length;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (times[mid] < t || after && times[mid] == t) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo;
}
