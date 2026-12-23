import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';

import '../../analysis/analysis_controller.dart';
import '../../analysis/view_prefs.dart';
import '../breakpoints.dart';
import '../numbers.dart';
import 'overlay_painter.dart';

/// Time, frequency, F0, intensity and formants at the cursor, in s, Hz and dB.
class ReadoutPanel extends StatelessWidget {
  const ReadoutPanel({
    super.key,
    required this.controller,
    this.viewPrefs = const ViewPrefs(),
  });

  final AnalysisController controller;

  /// Colors of the formant dots.
  final ViewPrefs viewPrefs;

  @override
  Widget build(BuildContext context) {
    return MergeSemantics(
      child: AnimatedBuilder(
        animation: controller,
        builder: (context, _) {
          final t = controller.cursorTimeS;
          // Larger text on phones, unless height is scarce.
          final short = isShort(context);
          final padding = EdgeInsets.symmetric(
            horizontal: 12,
            vertical: short ? 2 : 6,
          );
          final base = short || isExpanded(context)
              ? Theme.of(context).textTheme.labelMedium
              : Theme.of(context).textTheme.titleSmall;
          final style = base?.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
          );
          if (t == null) {
            return Padding(
              padding: padding,
              child: Text(
                AppLocalizations.of(context)!.tapSpectrogramHint,
                style: style,
              ),
            );
          }
          final l10n = AppLocalizations.of(context)!;
          final items = <String>[
            if (controller.cursorFreqHz case final hz?)
              l10n.readoutCursor(l10n.number(t, 3), l10n.number(hz, 0))
            else
              l10n.readoutTime(l10n.number(t, 3)),
            'F0 ${_fmt(l10n, controller.f0At(t), 'Hz', missing: controller.hasF0At(t) ? l10n.unvoiced : '—')}',
            l10n.readoutIntensity(_fmt(l10n, controller.intensityAt(t), 'dB')),
          ];
          final quiet =
              almostSilent(controller) || controller.tooQuietForFormants(t);
          final formants = controller.formantsAt(t);
          final shown = formants.length < 3 ? formants.length : 3;
          final colors = viewPrefs.formants;
          return Container(
            width: double.infinity,
            padding: padding,
            child: Wrap(
              spacing: 12,
              runSpacing: short ? 0 : 4,
              children: [
                for (final s in items) Text(s, style: style),
                for (var k = 0; k < shown; k++)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (colors.length > 1)
                        Container(
                          width: 10,
                          height: 10,
                          margin: const EdgeInsets.only(right: 4),
                          decoration: BoxDecoration(
                            color: colors[k],
                            shape: BoxShape.circle,
                            // Visible on light and dark backgrounds.
                            border: Border.all(
                              color: Theme.of(context).colorScheme.onSurface,
                              width: 0.8,
                            ),
                          ),
                        ),
                      // Whole hertz: LPC is no more precise.
                      Text(
                        'F${k + 1} ${_fmt(l10n, quiet ? null : formants[k], 'Hz', digits: 0)}',
                        style: style,
                      ),
                    ],
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  static String _fmt(
    AppLocalizations l10n,
    double? v,
    String unit, {
    String missing = '—',
    int digits = 1,
  }) {
    if (v == null) return missing;
    return '${l10n.number(v, digits)} $unit';
  }
}
