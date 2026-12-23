import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';

import '../../analysis/analysis_controller.dart';
import '../../data/app_prefs.dart';
import '../numbers.dart';
import 'pitch_edit_bar.dart';
import 'tool_button.dart';

/// Groups of tools under the playback row. The F0 tab is pitch edit mode.
enum ToolTab { view, annotate, f0, measure }

class TransportBar extends StatefulWidget {
  const TransportBar({
    super.key,
    required this.controller,
    required this.prefs,
    this.side = false,
    this.playbackOnly = false,
    this.onOpenSettings,
    this.onImportTextGrid,
    this.onSaveTextGrid,
    this.onExportTextGrid,
    this.onNewTextGrid,
    this.onExportMeasurements,
    this.onVoiceReport,
    this.onExportSelection,
  });

  /// Width from which the tabs stand beside the playback controls.
  static const wideFrom = 760.0;

  /// A narrow column beside the plots.
  final bool side;

  /// Hides tools and tabs while a label is typed on a small screen.
  final bool playbackOnly;

  final AnalysisController controller;
  final AppPrefs prefs;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onImportTextGrid;
  final VoidCallback? onSaveTextGrid;
  final VoidCallback? onExportTextGrid;
  final VoidCallback? onNewTextGrid;
  final VoidCallback? onExportMeasurements;
  final VoidCallback? onVoiceReport;
  final VoidCallback? onExportSelection;

  @override
  State<TransportBar> createState() => _TransportBarState();
}

class _TransportBarState extends State<TransportBar> {
  ToolTab _tab = ToolTab.view;

  AnalysisController get c => widget.controller;

  static String _fmtRate(AppLocalizations l10n, double r) =>
      '${r == r.roundToDouble() ? r.toInt() : l10n.localized('$r')}×';

  static String _fmt(AppLocalizations l10n, Duration d) {
    // Rounded before taking the minutes: 59.996 s is 1:00.00.
    final cs = (d.inMilliseconds / 10).round();
    final m = cs ~/ 6000;
    final s = (cs % 6000) / 100;
    return '$m:${l10n.number(s, 2).padLeft(5, '0')}';
  }

  void _select(ToolTab tab) {
    setState(() => _tab = tab);
    if (c.pitchEditMode != (tab == ToolTab.f0)) c.togglePitchEditMode();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: AnimatedBuilder(
        animation: c,
        builder: (context, _) {
          final l10n = AppLocalizations.of(context)!;
          // The notice about stored corrections can also start pitch editing.
          final tab = c.pitchEditMode
              ? ToolTab.f0
              : _tab == ToolTab.f0
              ? ToolTab.view
              : _tab;
          final side = widget.side;
          final tools = switch (tab) {
            ToolTab.view => ToolGroup(side: side, tools: _viewTools(l10n)),
            ToolTab.annotate => ToolGroup(
              side: side,
              hint: c.isOpen && c.annotation == null ? l10n.annotateHint : null,
              tools: _annotateTools(l10n),
            ),
            ToolTab.f0 => PitchEditBar(controller: c, side: side),
            ToolTab.measure => ToolGroup(
              side: side,
              // Failures have their own notice.
              hint: !c.isOpen
                  ? null
                  : c.annotation == null
                  ? c.selection == null
                        ? l10n.exportAndSaveWavNeeds
                        : l10n.exportNeedsTextGrid
                  : c.tracksLoading
                  ? l10n.analysisIncomplete
                  : c.selection == null
                  ? l10n.saveWavNeedsSelection
                  : null,
              tools: _measureTools(l10n),
            ),
          };
          return LayoutBuilder(
            builder: (context, constraints) {
              final scale = math.max(
                1.0,
                MediaQuery.textScalerOf(context).scale(14) / 14,
              );
              final wide =
                  !side &&
                  constraints.maxWidth >= TransportBar.wideFrom * scale;
              final tabs = ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: wide ? 0 : math.min(400, constraints.maxWidth),
                ),
                child: _tabs(l10n, tab, padding: wide ? 12 : 4),
              );
              if (widget.playbackOnly) {
                return SingleChildScrollView(child: _playback(context, l10n));
              }
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(child: _playback(context, l10n)),
                      if (wide) tabs,
                    ],
                  ),
                  if (side) tabs,
                  Flexible(child: SingleChildScrollView(child: tools)),
                  if (!wide && !side) Center(child: tabs),
                ],
              );
            },
          );
        },
      ),
    );
  }

  Widget _tabs(
    AppLocalizations l10n,
    ToolTab selected, {
    required double padding,
  }) {
    final unsaved = c.annotation?.dirty ?? false;
    ButtonSegment<ToolTab> tab(
      ToolTab value,
      String label, {
      bool on = true,
      bool mark = false,
    }) => ButtonSegment(
      value: value,
      enabled: on,
      label: FittedBox(
        fit: BoxFit.scaleDown,
        child: Badge(
          isLabelVisible: mark,
          smallSize: 6,
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            semanticsLabel: mark ? l10n.withUnsavedChanges(label) : null,
          ),
        ),
      ),
    );
    return SegmentedButton<ToolTab>(
      showSelectedIcon: false,
      style: ButtonStyle(
        padding: WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: padding),
        ),
      ),
      segments: [
        tab(ToolTab.view, l10n.tabView),
        tab(ToolTab.annotate, l10n.tabAnnotate, mark: unsaved),
        tab(ToolTab.f0, l10n.tabF0, on: c.f0Candidates != null),
        tab(ToolTab.measure, l10n.tabMeasure),
      ],
      selected: {selected},
      onSelectionChanged: (s) => _select(s.single),
    );
  }

  static Size _measure(BuildContext context, String text, TextStyle? style) =>
      (TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
      )..layout()).size;

  /// Playback buttons and clock, on two lines where the clock would shrink.
  /// Measured with the longest texts, to keep the layout still during playback.
  Widget _playback(BuildContext context, AppLocalizations l10n) {
    final playback = c.playback;
    final text = Theme.of(context).textTheme;
    final hasSelection = c.selection != null;
    const digits = [FontFeature.tabularFigures()];
    final clockStyle = text.labelLarge?.copyWith(fontFeatures: digits);
    final spanStyle = text.labelMedium?.copyWith(fontFeatures: digits);
    final total = _fmt(l10n, playback.duration);
    final clock = _measure(context, '$total / $total', clockStyle);
    final span = _measure(
      context,
      l10n.selectionSpan(l10n.number(c.durationS, 3)),
      spanStyle,
    );

    Widget times(Axis direction) => FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Flex(
        direction: direction,
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: direction == Axis.vertical
            ? CrossAxisAlignment.start
            : CrossAxisAlignment.center,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(minWidth: clock.width),
            child: ValueListenableBuilder<Duration>(
              valueListenable: playback.position,
              builder: (context, position, _) =>
                  Text('${_fmt(l10n, position)} / $total', style: clockStyle),
            ),
          ),
          if (hasSelection)
            Padding(
              padding: EdgeInsets.only(
                left: direction == Axis.horizontal ? 12 : 0,
              ),
              child: Text(
                l10n.selectionSpan(l10n.number(c.selection!.span, 3)),
                style: spanStyle,
              ),
            ),
        ],
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final rateWidth = constraints.maxWidth < 380 ? 40.0 : 48.0;
        final room = constraints.maxWidth - 4 * 48 - rateWidth - 4;
        final longest = math.max(clock.width, span.width);
        final beside = room >= 0.85 * longest;
        final buttons = Row(
          children: [
            ValueListenableBuilder<bool>(
              valueListenable: playback.playing,
              builder: (context, playing, _) => IconButton.filledTonal(
                icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                tooltip: playing ? l10n.pause : l10n.play,
                onPressed: c.isOpen ? c.togglePlay : null,
              ),
            ),
            IconButton(
              icon: const Icon(Icons.play_lesson_outlined),
              tooltip: l10n.playSelection,
              onPressed: hasSelection ? c.playSelection : null,
            ),
            IconButton(
              icon: const Icon(Icons.repeat),
              tooltip: l10n.loopSelectionTooltip,
              isSelected: c.loopSelection,
              // An active loop can be switched off without a selection.
              onPressed: hasSelection || c.loopSelection
                  ? c.toggleLoopSelection
                  : null,
            ),
            _rate(l10n, rateWidth),
            const SizedBox(width: 4),
            if (beside)
              Flexible(
                child: SizedBox(
                  width: longest,
                  height: math.max(48, clock.height + span.height),
                  child: times(Axis.vertical),
                ),
              )
            else
              const Spacer(),
            if (hasSelection)
              IconButton(
                icon: const Icon(Icons.close),
                tooltip: l10n.clearSelection,
                onPressed: () => c.setSelection(null),
              )
            else
              const SizedBox(width: 48),
          ],
        );
        if (beside) return buttons;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            buttons,
            Container(
              height: clock.height + (widget.side ? span.height : 0),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: times(widget.side ? Axis.vertical : Axis.horizontal),
            ),
          ],
        );
      },
    );
  }

  Widget _rate(AppLocalizations l10n, double width) =>
      ValueListenableBuilder<double>(
        valueListenable: c.playback.rate,
        builder: (context, rate, _) => Semantics(
          button: true,
          child: PopupMenuButton<double>(
            tooltip: l10n.playbackRateTooltip,
            initialValue: rate,
            onSelected: c.playback.setRate,
            itemBuilder: (context) => [
              for (final r in const [0.5, 0.75, 1.0])
                PopupMenuItem(value: r, child: Text(_fmtRate(l10n, r))),
            ],
            child: Container(
              width: width,
              height: 48,
              padding: const EdgeInsets.symmetric(horizontal: 2),
              alignment: Alignment.center,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  _fmtRate(l10n, rate),
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    color: rate != 1.0
                        ? Theme.of(context).colorScheme.primary
                        : null,
                  ),
                ),
              ),
            ),
          ),
        ),
      );

  List<Widget> _viewTools(AppLocalizations l10n) {
    final prefs = widget.prefs;
    CheckedPopupMenuItem<String> layer(String value, String label, bool on) =>
        CheckedPopupMenuItem(value: value, checked: on, child: Text(label));
    return [
      ToolMenu(
        icon: const Icon(Icons.layers_outlined),
        label: l10n.layersTooltip,
        onSelected: (v) {
          final vp = prefs.viewPrefs;
          prefs.setViewPrefs(switch (v) {
            'spectrogram' => vp.copyWith(showSpectrogram: !vp.showSpectrogram),
            'pitch' => vp.copyWith(showPitch: !vp.showPitch),
            'formants' => vp.copyWith(showFormants: !vp.showFormants),
            _ => vp.copyWith(showIntensity: !vp.showIntensity),
          });
        },
        itemBuilder: (context) {
          final vp = prefs.viewPrefs;
          return [
            layer('spectrogram', l10n.sheetSpectrogram, vp.showSpectrogram),
            layer('pitch', l10n.sheetPitch, vp.showPitch),
            layer('formants', l10n.sheetFormants, vp.showFormants),
            layer('intensity', l10n.sheetIntensity, vp.showIntensity),
          ];
        },
      ),
      ToolButton(
        icon: Icons.center_focus_strong,
        label: l10n.toolZoomIn,
        tooltip: l10n.zoomToSelection,
        onPressed: c.selection != null ? c.zoomToSelection : null,
      ),
      ToolButton(
        icon: Icons.fit_screen,
        label: l10n.toolShowAll,
        tooltip: l10n.zoomToFit,
        onPressed: c.isOpen ? c.zoomToFit : null,
      ),
      ToolButton(
        icon: Icons.tune,
        label: l10n.settings,
        tooltip: l10n.analysisSettingsTooltip,
        onPressed: c.isOpen ? widget.onOpenSettings : null,
      ),
    ];
  }

  List<Widget> _annotateTools(AppLocalizations l10n) {
    final ed = c.annotation;
    return [
      // Touch devices have no Enter or Delete key.
      ToolButton(
        icon: Icons.add,
        label: l10n.toolBoundary,
        tooltip: withShortcut(l10n.insertBoundaryTooltip, l10n.keyEnter),
        onPressed: ed != null && c.lineTimeS != null
            ? c.annotationInsertAtCursor
            : null,
      ),
      ToolButton(
        icon: Icons.backspace_outlined,
        label: l10n.delete,
        tooltip: withShortcut(l10n.deleteBoundaryTooltip, l10n.keyDelete),
        onPressed: c.annotationHit != null ? c.annotationDeleteHit : null,
      ),
      ToolButton(
        icon: Icons.undo,
        label: l10n.undoTooltip,
        tooltip: withShortcut(l10n.undoTooltip, 'Ctrl+Z'),
        onPressed: ed?.canUndo ?? false ? c.annotationUndo : null,
      ),
      ToolButton(
        icon: Icons.redo,
        label: l10n.redoTooltip,
        tooltip: withShortcut(l10n.redoTooltip, 'Ctrl+Y'),
        onPressed: ed?.canRedo ?? false ? c.annotationRedo : null,
      ),
      ToolMenu(
        icon: Badge(
          isLabelVisible: ed?.dirty ?? false,
          smallSize: 8,
          child: const Icon(Icons.notes),
        ),
        label: l10n.textGridMenu,
        tooltip: ed?.dirty ?? false
            ? l10n.withUnsavedChanges(l10n.textGridMenu)
            : null,
        enabled: c.isOpen,
        onSelected: (v) => switch (v) {
          'import' => widget.onImportTextGrid,
          'save' => widget.onSaveTextGrid,
          'export' => widget.onExportTextGrid,
          _ => widget.onNewTextGrid,
        }?.call(),
        itemBuilder: (context) => [
          PopupMenuItem(
            value: 'save',
            enabled: ed != null,
            child: Text(withShortcut(l10n.saveTextGridMenu, 'Ctrl+S')),
          ),
          PopupMenuItem(
            value: 'export',
            enabled: ed != null,
            child: Text(l10n.exportTextGridMenu),
          ),
          const PopupMenuDivider(),
          PopupMenuItem(value: 'new', child: Text(l10n.newTextGridMenu)),
          PopupMenuItem(value: 'import', child: Text(l10n.importTextGridMenu)),
        ],
      ),
    ];
  }

  List<Widget> _measureTools(AppLocalizations l10n) => [
    ToolButton(
      icon: Icons.record_voice_over_outlined,
      label: l10n.toolReport,
      tooltip: l10n.voiceReportTitle,
      onPressed: c.isOpen && c.pitchReady ? widget.onVoiceReport : null,
    ),
    ToolButton(
      icon: Icons.table_chart_outlined,
      label: l10n.toolExport,
      tooltip: l10n.exportMeasurementsMenu,
      onPressed: c.annotation != null && c.measurementsReady
          ? widget.onExportMeasurements
          : null,
    ),
    ToolButton(
      icon: Icons.content_cut,
      label: l10n.toolSaveWav,
      tooltip: l10n.saveSelectionWavTooltip,
      onPressed: c.selection != null ? widget.onExportSelection : null,
    ),
  ];
}
