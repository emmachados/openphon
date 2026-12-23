import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../analysis/analysis_controller.dart';
import '../error_text.dart';
import '../numbers.dart';
import 'tool_button.dart';

/// Tools of the F0 tab, which act on the frames in the selection.
class PitchEditBar extends StatelessWidget {
  const PitchEditBar({super.key, required this.controller, this.side = false});

  final bool side;

  final AnalysisController controller;

  static String _num(AppLocalizations l10n, double v) =>
      v == v.roundToDouble() ? '${v.toInt()}' : l10n.localized('$v');

  Future<void> _confirmDiscard(BuildContext context) async {
    final l10n = AppLocalizations.of(context)!;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(l10n.discardPitchEditsTitle),
        content: Text(l10n.discardPitchEditsBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.discard),
          ),
        ],
      ),
    );
    if (ok == true) await controller.discardStoredPitchEdits();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final c = controller;
        final ed = c.pitchEditor;
        final stored = c.storedPitchEdits;
        final String message;
        if (c.pitchEditsUnreadable != null) {
          message = l10n.pitchEditsUnreadable(
            errorText(c.pitchEditsUnreadable!, l10n),
          );
        } else if (c.pitchEditsMismatch && stored != null) {
          message = l10n.pitchEditsOtherSettings(
            _num(l10n, stored.timeStepS),
            _num(l10n, stored.f0MinHz),
            _num(l10n, stored.f0MaxHz),
          );
        } else if (c.pitchEditsError != null) {
          message = l10n.pitchEditsSaveFailed(
            errorText(c.pitchEditsError!, l10n),
          );
        } else if (ed != null && !ed.isEmpty) {
          message = l10n.pitchEditedFrames(ed.editedCount);
        } else {
          message = c.candidatesShown
              ? l10n.pitchEditHint
              : l10n.pitchEditHintZoom;
        }
        final blocked = ed == null && c.f0Candidates != null;
        final canSel = ed != null && c.selection != null;
        if (blocked) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ToolHint(message),
              OverflowBar(
                alignment: MainAxisAlignment.center,
                overflowAlignment: OverflowBarAlignment.center,
                children: [
                  TextButton(
                    onPressed: () => _confirmDiscard(context),
                    child: Text(l10n.discardPitchEdits),
                  ),
                  if (c.pitchEditsMismatch)
                    TextButton(
                      onPressed: c.restorePitchSettings,
                      child: Text(l10n.restorePitchSettings),
                    ),
                ],
              ),
            ],
          );
        }
        return ToolGroup(
          side: side,
          hint: message,
          tools: [
            ToolButton(
              icon: Icons.keyboard_double_arrow_down,
              label: l10n.toolOctaveDown,
              tooltip: l10n.octaveDownTooltip,
              onPressed: canSel ? c.pitchOctaveDown : null,
            ),
            ToolButton(
              icon: Icons.keyboard_double_arrow_up,
              label: l10n.toolOctaveUp,
              tooltip: l10n.octaveUpTooltip,
              onPressed: canSel ? c.pitchOctaveUp : null,
            ),
            ToolButton(
              icon: Icons.remove_circle_outline,
              label: l10n.toolUnvoiced,
              tooltip: l10n.unvoiceTooltip,
              onPressed: canSel ? c.pitchUnvoice : null,
            ),
            ToolButton(
              icon: Icons.add_circle_outline,
              label: l10n.toolVoiced,
              tooltip: l10n.voiceTooltip,
              onPressed: canSel ? c.pitchVoice : null,
            ),
            ToolButton(
              icon: Icons.restore,
              label: l10n.toolRevert,
              tooltip: l10n.revertPitchTooltip,
              onPressed: canSel ? c.pitchRevert : null,
            ),
            ToolButton(
              icon: Icons.undo,
              label: l10n.undoTooltip,
              tooltip: withShortcut(l10n.undoTooltip, 'Ctrl+Z'),
              onPressed: ed?.canUndo ?? false ? c.pitchUndo : null,
            ),
            ToolButton(
              icon: Icons.redo,
              label: l10n.redoTooltip,
              tooltip: withShortcut(l10n.redoTooltip, 'Ctrl+Y'),
              onPressed: ed?.canRedo ?? false ? c.pitchRedo : null,
            ),
          ],
        );
      },
    );
  }
}
