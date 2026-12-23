import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, LogicalKeyboardKey;

import '../../../l10n/app_localizations.dart';
import '../../analysis/analysis_controller.dart';
import '../../analysis/analysis_settings.dart';
import '../../analysis/library_measurements.dart';
import '../../analysis/measurements.dart';
import '../../analysis/view_prefs.dart';
import '../../analysis/viewport_math.dart';
import '../../annotation/annotation_model.dart';
import '../../audio/recorder_service.dart' show sanitizeFileName;
import '../../data/app_prefs.dart';
import '../../data/database.dart';
import '../../data/file_exchange.dart';
import '../../rust/api/core.dart' as rust;
import '../breakpoints.dart';
import '../error_text.dart';
import '../numbers.dart';
import 'overlay_painter.dart';
import 'readout_panel.dart';
import 'settings_sheet.dart';
import 'spectrogram_view.dart';
import 'tier_view.dart';
import 'transport_bar.dart';
import 'voice_report_dialog.dart';
import 'waveform_view.dart';

/// Height of the waveform strip, without the one-pixel divider below it.
const double kWaveformHeight = 110;

/// Less when there is little height, for the spectrogram.
double waveformHeightFor(double areaHeight) =>
    areaHeight < 100 ? 0 : math.min(kWaveformHeight, areaHeight * 0.3);
const double kSpectrogramTop = kWaveformHeight + 1;

/// Analysis screen of one recording.
class AnalysisView extends StatefulWidget {
  const AnalysisView({
    super.key,
    required this.recording,
    required this.db,
    required this.prefs,
    this.defaultSettings,
    this.controllerFactory,
    this.onAnnotationSaved,
  });

  final Recording recording;
  final AppDatabase db;

  /// Listened to here: pushed routes do not rebuild with main.dart.
  final AppPrefs prefs;

  /// For recordings without stored settings.
  final AnalysisSettings? defaultSettings;

  final AnalysisController Function(Recording recording)? controllerFactory;
  final VoidCallback? onAnnotationSaved;

  @override
  State<AnalysisView> createState() => AnalysisViewState();
}

class AnalysisViewState extends State<AnalysisView>
    with WidgetsBindingObserver {
  late AnalysisController _controller;
  bool _askingAboutDraft = false;
  final _tierScroll = ScrollController();

  AnalysisController _newController() =>
      (widget.controllerFactory?.call(widget.recording) ??
            AnalysisController(
              widget.recording,
              onSaveSettings: widget.db.updateAnalysisSettings,
              defaultSettings: widget.defaultSettings,
            ))
        ..open();

  /// Saves the annotation and waits for the pending writes. False when one
  /// failed. The caller blocks the editor first.
  Future<bool> prepareLibraryExport() async {
    final c = _controller;
    c.commitLabel?.call();
    final l10n = AppLocalizations.of(context)!;
    if (c.settingsReadError != null) {
      _snack(
        l10n.analysisSettingsReadFailed(errorText(c.settingsReadError!, l10n)),
      );
      return false;
    }
    if (c.annotation?.dirty == true) {
      final error = await c.saveAnnotation();
      if (!mounted) return false;
      if (error != null || c.annotation?.dirty == true) {
        _snack(
          l10n.saveFailed(
            error == null ? l10n.annotationsChanged : _reason(error),
          ),
        );
        return false;
      }
      widget.onAnnotationSaved?.call();
    }
    await c.draftSettled;
    await c.pitchEditsSaved;
    await c.settingsSaved;
    if (!mounted) return false;
    final error = c.pitchEditsError ?? c.settingsSaveError;
    if (error != null) {
      _snack(l10n.saveFailed(errorText(error, l10n)));
      return false;
    }
    return true;
  }

  /// Asks before leaving with unsaved edits.
  Future<bool> confirmLeave() async {
    final l10n = AppLocalizations.of(context)!;
    await _controller.pitchEditsSaved;
    await _controller.settingsSaved;
    if (!mounted) return false;
    if (_controller.pitchEditsError != null) {
      _snack(
        l10n.pitchEditsSaveFailed(
          errorText(_controller.pitchEditsError!, l10n),
        ),
      );
      return false;
    }
    if (_controller.settingsSaveError != null) {
      _snack(
        l10n.analysisSettingsSaveFailed(
          errorText(_controller.settingsSaveError!, l10n),
        ),
      );
      return false;
    }
    // On Android the field keeps the focus after Back hides the keyboard.
    _controller.commitLabel?.call();
    if (_controller.annotation?.dirty != true) return true;
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(l10n.unsavedAnnotationsTitle),
        content: Text(l10n.unsavedAnnotationsBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'discard'),
            child: Text(l10n.discard),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, 'save'),
            child: Text(l10n.save),
          ),
        ],
      ),
    );
    if (!mounted) return false;
    if (choice == 'discard') {
      await _controller.discardDraft();
      return true;
    }
    if (choice != 'save') return false;
    final error = await _controller.saveAnnotation();
    if (!mounted) return false;
    if (error != null) {
      _snack(l10n.saveFailed(_reason(error)));
      return false;
    }
    widget.onAnnotationSaved?.call();
    return _controller.annotation?.dirty != true;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _useNewController();
  }

  void _useNewController() {
    _controller = _newController()..addListener(_offerDraft);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden) _controller.commitLabel?.call();
    if (state != AppLifecycleState.resumed) _controller.saveDraft();
  }

  /// Asks once whether to recover edits that were never saved.
  void _offerDraft() {
    if (_controller.unsavedDraft == null || _askingAboutDraft) return;
    _askingAboutDraft = true;
    final c = _controller;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final l10n = AppLocalizations.of(context)!;
      final take = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(l10n.draftFoundTitle),
          content: Text(l10n.draftFoundBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.discard),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.recover),
            ),
          ],
        ),
      );
      _askingAboutDraft = false;
      if (take == true) c.takeDraft();
      if (take == false) await c.discardDraft();
    });
  }

  /// Waits for the pending writes, before the recording is deleted.
  Future<void> settle() => _controller.settle();

  @override
  void didUpdateWidget(AnalysisView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.recording.id != widget.recording.id) {
      _controller.dispose();
      _useNewController();
    }
  }

  Future<void> _openSettings() async {
    final next = await showAnalysisSettings(context, _controller.settings);
    if (next != null) await _controller.applySettings(next);
  }

  Future<void> _importTextGrid() async {
    try {
      await _importTextGridInner();
    } catch (e) {
      if (mounted) {
        _snack(
          AppLocalizations.of(
            context,
          )!.importFailed(errorText(e, AppLocalizations.of(context))),
        );
      }
    }
  }

  Future<void> _importTextGridInner() async {
    final file = await openFile(acceptedTypeGroups: const [textGridFileType]);
    if (file == null || !mounted) return;
    final l10n = AppLocalizations.of(context)!;
    final unreadable = _controller.annotationError != null;
    if (_controller.annotation != null || unreadable) {
      final replace = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(l10n.replaceTextGridTitle),
          content: Text(
            unreadable ? l10n.replaceUnreadableBody : l10n.replaceOnImportBody,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.replace),
            ),
          ],
        ),
      );
      if (replace != true) return deletePickedCopies([file]);
    }
    final error = await withLocalDocument(
      file,
      (path) =>
          _controller.importTextGrid(path, acceptLonger: _confirmLongerGrid),
    );
    if (!mounted || error == AnnotationProblem.declined) return;
    if (error == null) widget.onAnnotationSaved?.call();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(switch (error) {
          null => l10n.textGridImported,
          AnnotationProblem.notATextGrid => l10n.errorTextGrid,
          _ => l10n.importFailed(_reason(error)),
        }),
      ),
    );
  }

  Future<bool> _confirmLongerGrid(double endS) async {
    if (!mounted) return false;
    final l10n = AppLocalizations.of(context)!;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(l10n.longerTextGridTitle),
        content: Text(
          l10n.longerTextGridBody(
            l10n.number(endS, 2),
            l10n.number(_controller.durationS, 2),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.importAnyway),
          ),
        ],
      ),
    );
    return accepted ?? false;
  }

  String _reason(Object error) {
    final l10n = AppLocalizations.of(context)!;
    return switch (error) {
      AnnotationProblem.recordingNotOpen => l10n.recordingNotOpen,
      AnnotationProblem.noTextGrid => l10n.noTextGridOpen,
      AnnotationProblem.notATextGrid => l10n.errorTextGrid,
      _ => errorText(error, l10n),
    };
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _saveTextGrid() async {
    final l10n = AppLocalizations.of(context)!;
    final error = await _controller.saveAnnotation();
    if (!mounted) return;
    if (error == null) widget.onAnnotationSaved?.call();
    _snack(
      error == null ? l10n.textGridSaved : l10n.saveFailed(_reason(error)),
    );
  }

  /// file_selector has no save dialog on Android and iOS.
  bool get _useShareSheet =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  Future<void> _shareFile(String path, String mimeType) async {
    if (!mounted) return;
    await shareFilesFrom(context, [XFile(path, mimeType: mimeType)]);
  }

  Future<void> _exportTextGrid() async {
    try {
      await _exportTextGridInner();
    } catch (e) {
      if (mounted) {
        _snack(
          AppLocalizations.of(
            context,
          )!.exportFailed(errorText(e, AppLocalizations.of(context))),
        );
      }
    }
  }

  Future<void> _exportTextGridInner() async {
    final l10n = AppLocalizations.of(context)!;
    // Default names have colons, which Android and Windows do not accept.
    final stem = sanitizeFileName(widget.recording.name);
    if (_useShareSheet) {
      final dir = await exportDirectory();
      final path = '${dir.path}/$stem.TextGrid';
      final error = await _controller.exportAnnotation(path);
      if (error != null) {
        _snack(l10n.exportFailed(_reason(error)));
        return;
      }
      await _shareFile(path, 'text/plain');
      return;
    }
    const grids = XTypeGroup(
      label: 'TextGrid',
      extensions: ['TextGrid', 'textgrid'],
    );
    final location = await getSaveLocation(
      suggestedName: '$stem.TextGrid',
      acceptedTypeGroups: const [grids],
    );
    if (location == null || !mounted) return;
    final error = await _controller.exportAnnotation(location.path);
    _snack(
      error == null ? l10n.textGridExported : l10n.exportFailed(_reason(error)),
    );
  }

  /// Exports the columns of the CLI's `measure` for the active tier, or for the
  /// first interval tier when that is a point tier.
  Future<void> _exportMeasurements() async {
    try {
      await _exportMeasurementsInner();
    } catch (e) {
      if (mounted) {
        _snack(
          AppLocalizations.of(
            context,
          )!.exportFailed(errorText(e, AppLocalizations.of(context))),
        );
      }
    }
  }

  Future<void> _exportMeasurementsInner() async {
    final l10n = AppLocalizations.of(context)!;
    final recording = widget.recording;
    if (!_controller.measurementsReady) {
      _snack(l10n.analysisIncomplete);
      return;
    }
    final doc = _controller.annotation?.doc;
    if (doc == null) return;
    IntervalTierModel? tier;
    if (_controller.activeTier < doc.tiers.length &&
        doc.tiers[_controller.activeTier] is IntervalTierModel) {
      tier = doc.tiers[_controller.activeTier] as IntervalTierModel;
    } else {
      tier = doc.tiers.whereType<IntervalTierModel>().firstOrNull;
    }
    if (tier == null) {
      _snack(l10n.noIntervalTier);
      return;
    }
    final edited = _controller.f0EditedMask;
    final inside = tier.within(_controller.durationS);
    final pastEnd = tier.labelled - inside.labelled;
    final rows = measureIntervals(
      inside,
      f0: _controller.f0Track,
      f0Edited: edited,
      intensity: _controller.intensityTrack,
      formants: _controller.formantTrack,
    );
    if (rows.isEmpty) {
      _snack(
        pastEnd > 0 ? l10n.intervalsPastEnd(pastEnd) : l10n.noLabelledIntervals,
      );
      return;
    }
    // Taken before the next await; the document may still be edited.
    final settings = _controller.settings;
    final corrections = _controller.pitchEditor?.toData();
    final annotationSnapshot = {
      'tier': tier.name,
      'intervals': [
        for (final iv in tier.intervals)
          {'tmin_s': iv.xmin, 'tmax_s': iv.xmax, 'label': iv.text},
      ],
    };
    final wavPath = _controller.absolutePath;
    if (wavPath == null) {
      throw StateError(l10n.recordingFileMissing);
    }
    final provenance = await recordingMeasurementProvenance(
      recording: recording,
      wavPath: wavPath,
      settings: settings,
      status: 'measured',
      rows: rows.length,
    );
    provenance['settings_origin'] = 'active_recording';
    provenance['annotation_snapshot'] = annotationSnapshot;
    if (pastEnd > 0) provenance['intervals_outside_recording'] = pastEnd;
    if (corrections != null && corrections.timesS.isNotEmpty) {
      provenance['pitch_corrections'] = {
        'time_step_s': corrections.timeStepS,
        'floor_hz': corrections.f0MinHz,
        'ceiling_hz': corrections.f0MaxHz,
        'time_s': corrections.timesS.toList(),
        'f0_hz': corrections.f0Hz.toList(),
      };
    }
    provenance['core_version'] = rust.coreVersion();
    final metadata = measurementsMetadataJson(
      softwareVersion: await loadAppVersion(),
      tierName: tier.name,
      recordings: [provenance],
    );
    if (!mounted) return;
    final stem = sanitizeFileName(recording.name);
    if (_useShareSheet) {
      try {
        final dir = await exportDirectory();
        final path = '${dir.path}/${stem}_measures.csv';
        await File(
          path,
        ).writeAsString(measurementsCsv(tier.name, rows, editedColumn: true));
        final metadataPath = '${dir.path}/${stem}_measures.metadata.json';
        await File(metadataPath).writeAsString(metadata);
        if (!mounted) return;
        await shareFilesFrom(context, [
          XFile(path, mimeType: 'text/csv'),
          XFile(metadataPath, mimeType: 'application/json'),
        ]);
        if (pastEnd > 0) _snack(l10n.intervalsPastEnd(pastEnd));
      } catch (e) {
        _snack(l10n.exportFailed(errorText(e, l10n)));
      }
      return;
    }
    const csvType = XTypeGroup(label: 'CSV', extensions: ['csv']);
    final location = await getSaveLocation(
      suggestedName: '${stem}_measures.csv',
      acceptedTypeGroups: const [csvType],
    );
    if (location == null || !mounted) return;
    try {
      await File(
        location.path,
      ).writeAsString(measurementsCsv(tier.name, rows, editedColumn: true));
      await File('${location.path}.metadata.json').writeAsString(metadata);
      _snack(
        [
          l10n.measurementsExported(rows.length),
          if (pastEnd > 0) l10n.intervalsPastEnd(pastEnd),
        ].join('. '),
      );
    } catch (e) {
      _snack(l10n.exportFailed(errorText(e, l10n)));
    }
  }

  /// Exports the selection as a 16-bit WAV.
  Future<void> _exportSelection() async {
    final l10n = AppLocalizations.of(context)!;
    final sound = _controller.sound;
    final sel = _controller.selection;
    if (sound == null || sel == null || sel.span <= 0) return;
    final stem = sanitizeFileName(widget.recording.name);
    final name =
        '${stem}_${sel.t0.toStringAsFixed(3)}-${sel.t1.toStringAsFixed(3)}s.wav';
    try {
      if (_useShareSheet) {
        final dir = await exportDirectory();
        final path = '${dir.path}/$name';
        await sound.exportRangeWav(t0S: sel.t0, t1S: sel.t1, path: path);
        await _shareFile(path, 'audio/x-wav');
        return;
      }
      const wavType = XTypeGroup(label: 'WAV', extensions: ['wav']);
      final location = await getSaveLocation(
        suggestedName: name,
        acceptedTypeGroups: const [wavType],
      );
      if (location == null) return;
      await sound.exportRangeWav(t0S: sel.t0, t1S: sel.t1, path: location.path);
      _snack(l10n.selectionSaved);
    } catch (e) {
      _snack(l10n.exportFailed(errorText(e, l10n)));
    }
  }

  /// Voice report of the selection, or of the whole recording, from the
  /// displayed F0 track.
  Future<void> _voiceReport() async {
    final sound = _controller.sound;
    if (sound == null || !_controller.pitchReady) return;
    final sel = _controller.selection;
    final t0 = sel?.t0 ?? 0.0;
    final t1 = sel?.t1 ?? _controller.durationS;
    final f0 = _controller.f0Track;
    await showDialog<void>(
      context: context,
      builder: (context) => VoiceReportDialog(
        load: () => sound.voiceReport(
          t0S: t0,
          t1S: t1,
          f0MinHz: _controller.pitchFloorHz,
          f0MaxHz: _controller.pitchCeilingHz,
          f0: f0,
        ),
        t0: t0,
        t1: t1,
        isSelection: sel != null,
        pitchFloorHz: _controller.pitchFloorHz,
        pitchCeilingHz: _controller.pitchCeilingHz,
      ),
    );
  }

  Future<void> _newTextGrid() async {
    final l10n = AppLocalizations.of(context)!;
    final unreadable = _controller.annotationError != null;
    if (_controller.annotation != null || unreadable) {
      final replace = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(l10n.replaceTextGridTitle),
          content: Text(
            unreadable ? l10n.replaceUnreadableBody : l10n.replaceOnNewBody,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.replace),
            ),
          ],
        ),
      );
      if (replace != true) return;
    }
    _controller.newAnnotation();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tierScroll.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([_controller, widget.prefs]),
      builder: (context, _) {
        if (_controller.error != null) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                AppLocalizations.of(context)!.couldNotOpenRecording(
                  errorText(_controller.error!, AppLocalizations.of(context)),
                ),
                textAlign: TextAlign.center,
              ),
            ),
          );
        }
        if (!_controller.isOpen) {
          return const Center(child: CircularProgressIndicator());
        }
        // Shortcuts work wherever the focus is in this view. A text field
        // keeps its keys and a focused button keeps Enter.
        return Focus(
          onKeyEvent: (node, event) {
            if (event is! KeyDownEvent || _typing) {
              return KeyEventResult.ignored;
            }
            final ctrl = HardwareKeyboard.instance.isControlPressed;
            final shift = HardwareKeyboard.instance.isShiftPressed;
            final key = event.logicalKey;
            // As in Praat: Enter inserts a boundary, Delete removes it.
            bool handled;
            // In pitch edit mode, undo and redo act on the pitch edits.
            final pitch = _controller.pitchEditMode;
            if (ctrl && key == LogicalKeyboardKey.keyZ) {
              handled = switch ((pitch, shift)) {
                (true, true) => _controller.pitchRedo(),
                (true, false) => _controller.pitchUndo(),
                (false, true) => _controller.annotationRedo(),
                (false, false) => _controller.annotationUndo(),
              };
            } else if (ctrl && key == LogicalKeyboardKey.keyY) {
              handled = pitch
                  ? _controller.pitchRedo()
                  : _controller.annotationRedo();
            } else if (key == LogicalKeyboardKey.enter ||
                key == LogicalKeyboardKey.numpadEnter) {
              handled =
                  !pitch &&
                  !_onButton &&
                  _controller.annotationInsertAtCursor();
            } else if (key == LogicalKeyboardKey.delete ||
                key == LogicalKeyboardKey.backspace) {
              handled = !pitch && _controller.annotationDeleteHit();
            } else if (ctrl && key == LogicalKeyboardKey.keyS) {
              handled = _controller.annotation != null;
              if (handled) _saveTextGrid();
            } else {
              handled = false;
            }
            return handled ? KeyEventResult.handled : KeyEventResult.ignored;
          },
          child: _arrange(context),
        );
      },
    );
  }

  /// The controls go below the plots or, on a phone held sideways, beside them.
  /// The order of the widgets is the same, which keeps their state on rotation.
  Widget _arrange(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final side = isShort(context);
      final height = constraints.maxHeight;
      final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
      // The body of a Scaffold does not see the keyboard; the view does.
      final typing =
          View.of(context).viewInsets.bottom > 0 && height < kExpandedMinHeight;
      Widget limited(double share, Widget child) => ConstrainedBox(
        constraints: BoxConstraints(maxHeight: height * share),
        child: SingleChildScrollView(child: child),
      );
      return Flex(
        direction: side ? Axis.horizontal : Axis.vertical,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Column(
              children: [
                Expanded(child: _plotsAndTiers(leastPlot: typing ? 60 : 120)),
                if (_controller.tracksLoading)
                  const LinearProgressIndicator(minHeight: 2),
                limited(0.2, Column(children: _notices(context))),
                if (!typing) ...[
                  const Divider(height: 1),
                  limited(
                    side ? 0.25 : 0.18,
                    ReadoutPanel(
                      controller: _controller,
                      viewPrefs: widget.prefs.viewPrefs,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (side)
            const VerticalDivider(width: 1)
          else
            const Divider(height: 1),
          ConstrainedBox(
            constraints: side
                ? BoxConstraints.tightFor(
                    width: math.max(
                      256,
                      math.min(256 * scale, constraints.maxWidth * 0.42),
                    ),
                  )
                : BoxConstraints(maxHeight: height * 0.55),
            child: TransportBar(
              side: side,
              playbackOnly: typing,
              controller: _controller,
              prefs: widget.prefs,
              onOpenSettings: _openSettings,
              onImportTextGrid: _importTextGrid,
              onSaveTextGrid: _saveTextGrid,
              onExportTextGrid: _exportTextGrid,
              onNewTextGrid: _newTextGrid,
              onExportMeasurements: _exportMeasurements,
              onVoiceReport: _voiceReport,
              onExportSelection: _exportSelection,
            ),
          ),
        ],
      );
    },
  );

  /// Tiers take their full height until the plots reach [leastPlot]; then they
  /// scroll.
  Widget _plotsAndTiers({required double leastPlot}) => LayoutBuilder(
    builder: (context, constraints) {
      final room = constraints.maxHeight;
      final rows = _controller.annotation?.doc.tiers.length ?? 0;
      final all = rows * kTierHeight;
      final tiers = math.min(
        all,
        math.max(math.min(kTierHeight, room), room - leastPlot),
      );
      return Column(
        children: [
          Expanded(
            child: _ViewportArea(
              controller: _controller,
              viewPrefs: widget.prefs.viewPrefs,
            ),
          ),
          SizedBox(
            height: tiers,
            child: Scrollbar(
              controller: _tierScroll,
              thumbVisibility: tiers < all,
              child: SingleChildScrollView(
                controller: _tierScroll,
                child: TierView(controller: _controller),
              ),
            ),
          ),
        ],
      );
    },
  );

  List<Widget> _notices(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final c = _controller;
    return [
      if (almostSilent(c)) _analysisNotice(l10n.almostSilentNotice, null),
      if (c.trackErrors.isNotEmpty)
        _analysisNotice(
          l10n.analysisFailed(
            [
              for (final e in c.trackErrors.entries)
                '${_trackName(context, e.key)}: ${errorText(e.value, AppLocalizations.of(context))}',
            ].join('; '),
          ),
          c.loadTracks,
        ),
      if (c.annotationError case final error? when c.annotation == null)
        _analysisNotice(l10n.textGridUnreadable(errorText(error, l10n)), null),
      if (c.settingsSaveError case final error?)
        _analysisNotice(
          l10n.analysisSettingsSaveFailed(errorText(error, l10n)),
          c.retrySettingsSave,
        ),
      if (c.settingsReadError case final error?)
        _analysisNotice(
          l10n.analysisSettingsReadFailed(errorText(error, l10n)),
          _openSettings,
          action: l10n.analysisSettingsTooltip,
        ),
      if (c.pitchEditsError case final error?)
        _analysisNotice(
          l10n.pitchEditsSaveFailed(errorText(error, l10n)),
          c.retryPitchEditsSave,
        ),
      if ((c.pitchEditsMismatch || c.pitchEditsUnreadable != null) &&
          !c.pitchEditMode)
        _analysisNotice(
          l10n.analysisPitchBlocked,
          c.togglePitchEditMode,
          action: l10n.editPitchTooltip,
        ),
    ];
  }

  static String _trackName(BuildContext context, AnalysisTrackKind kind) {
    final l10n = AppLocalizations.of(context)!;
    return switch (kind) {
      AnalysisTrackKind.pitch => l10n.sheetPitch,
      AnalysisTrackKind.intensity => l10n.sheetIntensity,
      AnalysisTrackKind.formants => l10n.sheetFormants,
    };
  }

  static BuildContext? get _focused =>
      FocusManager.instance.primaryFocus?.context;

  bool get _typing =>
      _focused?.findAncestorWidgetOfExactType<EditableText>() != null;

  bool get _onButton {
    final at = _focused;
    return at != null && Actions.maybeFind<ActivateIntent>(at) != null;
  }

  Widget _analysisNotice(
    String message,
    VoidCallback? retry, {
    String? action,
  }) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    child: Row(
      children: [
        Expanded(
          child: Text(message, style: Theme.of(context).textTheme.bodySmall),
        ),
        if (retry != null)
          TextButton(
            onPressed: retry,
            child: Text(action ?? AppLocalizations.of(context)!.retry),
          ),
      ],
    ),
  );
}

/// Waveform and spectrogram on one time axis. Tap = cursor, drag = selection,
/// pinch = zoom and pan, double tap = zoom to fit, wheel = zoom,
/// Shift+wheel = pan.
class _ViewportArea extends StatefulWidget {
  const _ViewportArea({required this.controller, required this.viewPrefs});

  final ViewPrefs viewPrefs;

  final AnalysisController controller;

  @override
  State<_ViewportArea> createState() => _ViewportAreaState();
}

enum _DragMode { newSelection, adjustStart, adjustEnd }

class _ViewportAreaState extends State<_ViewportArea> {
  double? _dragAnchorT;
  _DragMode _dragMode = _DragMode.newSelection;
  double _scaleStartSpan = 0;
  double _scaleFocalT = 0;
  bool _shiftDown = false;
  PointerDeviceKind? _lastPointerKind;
  double? _lastPointerDownX;
  int _pointers = 0;

  /// Two fingers have been down: lifting one must not start a selection.
  bool _pinched = false;
  Size _lastSize = Size.zero;

  AnalysisController get c => widget.controller;

  void _pointerGone() {
    _pointers = math.max(0, _pointers - 1);
    if (_pointers == 0) {
      // After the gesture that ends with this event has read the flag.
      scheduleMicrotask(() => _pinched = _pointers > 1);
    }
  }

  double _plotWidth(BoxConstraints constraints) =>
      math.max(1, constraints.maxWidth - kFreqAxisWidth);

  double _xToT(double dx, double plotWidth) => xToTime(
    dx - kFreqAxisWidth,
    c.viewport,
    plotWidth,
  ).clamp(0.0, c.durationS);

  double get _spectrogramTop => waveformHeightFor(_lastSize.height) + 1;

  /// Null outside the spectrogram.
  double? _yToFreq(double dy) {
    final plotHeight = _lastSize.height - _spectrogramTop - kTimeAxisHeight;
    if (dy < _spectrogramTop || plotHeight <= 0) return null;
    final frac = 1 - (dy - _spectrogramTop) / plotHeight;
    if (frac < 0) return null;
    return frac * c.sgMaxFreqHz;
  }

  /// Chooses the candidate near a tap. Returns whether there was one.
  bool _pitchTap(double dx, double dy, double plotWidth) {
    if (!c.pitchEditMode || !c.candidatesShown) return false;
    final plotHeight = _lastSize.height - _spectrogramTop - kTimeAxisHeight;
    if (dy < _spectrogramTop || plotHeight <= 0) return false;
    final frac = 1 - (dy - _spectrogramTop) / plotHeight;
    if (frac < 0) return false;
    final slop = selectionEdgeSlopFor(_lastPointerKind);
    return c.pitchEditTap(
      _xToT(dx, plotWidth),
      frac,
      tolFrac: slop / plotHeight,
    );
  }

  /// A drag near an edge of the selection moves that edge.
  _DragMode _modeFor(double dx, double plotWidth) {
    final sel = c.selection;
    if (sel == null) return _DragMode.newSelection;
    final slop = selectionEdgeSlopFor(_lastPointerKind);
    final x0 = kFreqAxisWidth + timeToX(sel.t0, c.viewport, plotWidth);
    final x1 = kFreqAxisWidth + timeToX(sel.t1, c.viewport, plotWidth);
    if ((dx - x0).abs() <= slop) return _DragMode.adjustStart;
    if ((dx - x1).abs() <= slop) return _DragMode.adjustEnd;
    return _DragMode.newSelection;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final plotWidth = _plotWidth(constraints);
        _lastSize = Size(constraints.maxWidth, constraints.maxHeight);
        return Listener(
          // ScaleStartDetails has no pointer kind and starts where the drag
          // passed the slop, so the press itself is kept.
          onPointerDown: (event) {
            _lastPointerKind = event.kind;
            _lastPointerDownX = event.localPosition.dx;
            if (++_pointers > 1) _pinched = true;
          },
          onPointerUp: (_) => _pointerGone(),
          onPointerCancel: (_) => _pointerGone(),
          onPointerSignal: (event) {
            if (event is! PointerScrollEvent) return;
            final t = _xToT(event.localPosition.dx, plotWidth);
            if (_shiftDown) {
              c.panBy(event.scrollDelta.dy / plotWidth * c.viewport.span);
            } else {
              c.zoomAbout(t, math.exp(event.scrollDelta.dy * 0.0015));
            }
          },
          child: Focus(
            autofocus: true,
            onKeyEvent: (node, event) {
              _shiftDown = HardwareKeyboard.instance.isShiftPressed;
              return KeyEventResult.ignored;
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) {
                final pos = d.localPosition;
                if (_pitchTap(pos.dx, pos.dy, plotWidth)) return;
                c.setCursor(_xToT(pos.dx, plotWidth), freqHz: _yToFreq(pos.dy));
              },
              // Two quick candidate choices are not a double tap.
              onDoubleTap: c.pitchEditMode ? null : c.zoomToFit,
              onScaleStart: (d) {
                _scaleStartSpan = c.viewport.span;
                _scaleFocalT = _xToT(d.localFocalPoint.dx, plotWidth);
                if (d.pointerCount == 1 && !_pinched) {
                  final pressX = _lastPointerDownX ?? d.localFocalPoint.dx;
                  _dragMode = _modeFor(pressX, plotWidth);
                  final sel = c.selection;
                  _dragAnchorT = switch (_dragMode) {
                    _DragMode.newSelection => _xToT(pressX, plotWidth),
                    _DragMode.adjustStart => sel!.t1,
                    _DragMode.adjustEnd => sel!.t0,
                  };
                } else {
                  _dragAnchorT = null;
                }
              },
              onScaleUpdate: (d) {
                if (d.pointerCount >= 2) {
                  _dragAnchorT = null;
                  final span = (_scaleStartSpan / d.scale).clamp(
                    kMinViewportSpanS,
                    math.max(c.durationS, 0.001),
                  );
                  final focalFrac =
                      (d.localFocalPoint.dx - kFreqAxisWidth) / plotWidth;
                  final t0 = _scaleFocalT - focalFrac * span;
                  c.setViewport(t0, t0 + span);
                } else {
                  final anchor = _dragAnchorT;
                  if (anchor == null) return;
                  final t = _xToT(d.localFocalPoint.dx, plotWidth);
                  if ((t - anchor).abs() > 1e-6) {
                    c.setSelection(TimeSelection(anchor, t));
                  }
                }
              },
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        height: waveformHeightFor(constraints.maxHeight),
                        child: Padding(
                          padding: const EdgeInsets.only(left: kFreqAxisWidth),
                          child: WaveformView(controller: c),
                        ),
                      ),
                      const Divider(height: 1),
                      Expanded(
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            SpectrogramView(
                              controller: c,
                              showImage: widget.viewPrefs.showSpectrogram,
                            ),
                            TrackOverlay(
                              controller: c,
                              viewPrefs: widget.viewPrefs,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: c,
                      builder: (context, _) => CustomPaint(
                        painter: _SelectionPainter(
                          selection: c.selection,
                          viewport: c.viewport,
                          color: Theme.of(
                            context,
                          ).colorScheme.primary.withValues(alpha: 0.2),
                        ),
                      ),
                    ),
                  ),
                  RepaintBoundary(
                    child: ValueListenableBuilder<Duration>(
                      valueListenable: c.playback.position,
                      builder: (context, position, _) => AnimatedBuilder(
                        animation: c,
                        builder: (context, _) => CustomPaint(
                          painter: _CursorPainter(
                            timeS: position.inMicroseconds / 1e6,
                            viewport: c.viewport,
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Reach of a selection edge in px. For a finger, half of a 48 dp target.
double selectionEdgeSlopFor(PointerDeviceKind? kind) =>
    kind == PointerDeviceKind.touch ? 24.0 : 12.0;

class _SelectionPainter extends CustomPainter {
  _SelectionPainter({
    required this.selection,
    required this.viewport,
    required this.color,
  });

  final TimeSelection? selection;
  final TimeViewport viewport;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final sel = selection;
    if (sel == null) return;
    final plotWidth = size.width - kFreqAxisWidth;
    final x0 = kFreqAxisWidth + timeToX(sel.t0, viewport, plotWidth);
    final x1 = kFreqAxisWidth + timeToX(sel.t1, viewport, plotWidth);
    final left = x0.clamp(kFreqAxisWidth, size.width);
    final right = x1.clamp(kFreqAxisWidth, size.width);
    if (right <= left) return;
    final bottom = size.height - kTimeAxisHeight;
    canvas.drawRect(
      Rect.fromLTRB(left, 0, right, bottom),
      Paint()..color = color,
    );
    // Edge handles, each with a grab pill.
    final edge = Paint()
      ..color = color.withValues(alpha: 0.9)
      ..strokeWidth = 3;
    final pill = Paint()..color = color.withValues(alpha: 1.0);
    for (final x in [left, right]) {
      canvas.drawLine(Offset(x, 0), Offset(x, bottom), edge);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(x, bottom / 2), width: 6, height: 28),
          const Radius.circular(3),
        ),
        pill,
      );
    }
  }

  @override
  bool shouldRepaint(_SelectionPainter old) =>
      old.selection != selection || old.viewport != viewport;
}

class _CursorPainter extends CustomPainter {
  _CursorPainter({
    required this.timeS,
    required this.viewport,
    required this.color,
  });

  final double timeS;
  final TimeViewport viewport;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (!viewport.contains(timeS)) return;
    final plotWidth = size.width - kFreqAxisWidth;
    final x = kFreqAxisWidth + timeToX(timeS, viewport, plotWidth);
    canvas.drawLine(
      Offset(x, 0),
      Offset(x, size.height - kTimeAxisHeight),
      Paint()
        ..color = color
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_CursorPainter old) =>
      old.timeS != timeS || old.viewport != viewport;
}
