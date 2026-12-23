import 'package:flutter/widgets.dart';

/// Material 3 boundary between compact (phone) and expanded layouts.
const double kExpandedMinWidth = 840;

/// Below this height a wide window is a phone held sideways.
const double kExpandedMinHeight = 480;

/// A phone held sideways, with the controls beside the plots.
bool isShort(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return size.height < kExpandedMinHeight && size.width >= 560;
}

bool isExpanded(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return size.width >= kExpandedMinWidth && size.height >= kExpandedMinHeight;
}
