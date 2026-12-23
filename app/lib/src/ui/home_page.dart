import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;
import 'package:file_selector/file_selector.dart'
    show XFile, XTypeGroup, getDirectoryPath, getSaveLocation, openFiles;
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:path/path.dart' as p;

import '../../l10n/app_localizations.dart';
import '../analysis/analysis_controller.dart';
import '../analysis/analysis_settings.dart';
import '../analysis/measurements.dart';
import '../analysis/pitch_edits.dart';
import '../annotation/annotation_model.dart';
import '../audio/recorder_service.dart';
import '../audio/wav_peek.dart';
import '../audio/wav_repair.dart';
import '../data/app_prefs.dart';
import '../data/database.dart';
import '../data/file_exchange.dart';
import '../data/library_backup.dart';
import '../data/library_archive.dart';
import '../analysis/library_measurements.dart';
import '../data/storage_privacy.dart';
import '../data/take_recovery.dart';
import '../data/wav_import.dart';
import '../rust/api/core.dart' as rust_core;
import 'analysis/analysis_view.dart';
import 'breakpoints.dart';
import 'error_text.dart';
import 'numbers.dart';
import 'settings_page.dart';
import 'tile_meta.dart';

/// Result of an import: files added, remarks on incomplete ones, and the names
/// of those refused with the reasons.
typedef _Imported = ({
  int count,
  List<String> cutShort,
  List<(String, String)> refused,
});

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.db,
    required this.prefs,
    this.controllerFactory,
  });

  final AppDatabase db;
  final AppPrefs prefs;
  final AnalysisController Function(Recording recording)? controllerFactory;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final RecorderService _recorder = RecorderService();
  bool _recording = false;
  bool _recordingPaused = false;
  final Stopwatch _recordingClock = Stopwatch();
  StreamSubscription<TakeState>? _stateSub;
  StreamSubscription<double>? _levelSub;
  DateTime? _lastClipAt;

  /// File of the take in progress and its sample rate.
  String? _takePath;
  int _takeRate = kSampleRate;

  final TileMetaCache _tileMeta = TileMetaCache();

  Future<TileMeta> _metaFor(Recording r) async =>
      _tileMeta.load(await toAbsolutePath(r.relativePath));
  Timer? _ticker;
  int? _selectedId;

  final _analysisKey = GlobalKey<AnalysisViewState>();
  String? _selectedName;
  bool _changingRecording = false;

  final _search = TextEditingController();

  /// Input level in dBFS.
  final _level = ValueNotifier<double>(double.negativeInfinity);

  void _refreshMetadata() {
    if (mounted) setState(_tileMeta.clear);
  }

  Future<void> _selectRecording(Recording? recording) async {
    if (_changingRecording || recording?.id == _selectedId) return;
    _changingRecording = true;
    try {
      final leave = await _analysisKey.currentState?.confirmLeave() ?? true;
      if (!leave || !mounted) return;
      setState(() {
        _selectedId = recording?.id;
        _selectedName = recording?.name;
        _tileMeta.clear();
      });
    } finally {
      _changingRecording = false;
    }
  }

  /// Picks WAV files and copies them into the library.
  Future<void> _importAudio() async {
    try {
      await _importAudioInner();
    } catch (e) {
      if (!mounted) return;
      final l10n = AppLocalizations.of(context)!;
      _snack(l10n.importFailed(errorText(e, l10n)));
    }
  }

  Future<void> _importAudioInner() async {
    final l10n = AppLocalizations.of(context)!;
    final files = await openFiles(acceptedTypeGroups: [wavFileType]);
    if (files.isEmpty) return;
    final _Imported result;
    try {
      result = await _addFiles(files, l10n);
    } finally {
      await deletePickedCopies(files);
    }
    if (!mounted) return;
    final (:count, :cutShort, :refused) = result;
    if (cutShort.isEmpty && refused.isEmpty) {
      _snack(l10n.importResultOk(count));
    } else if (files.length == 1 && refused.isNotEmpty) {
      _snack(l10n.importFailed(refused.single.$2));
    } else {
      await _report(l10n.importReportTitle, [
        if (count > 0) l10n.importResultOk(count),
        ...cutShort,
        if (refused.isNotEmpty) l10n.notImported,
        for (final (name, reason) in refused) '$name: $reason',
      ]);
    }
  }

  Future<_Imported> _addFiles(List<XFile> files, AppLocalizations l10n) async {
    // Recovery would take the new files for lost takes.
    await _recovery;
    final root = await libraryRoot();
    final dir = Directory(p.join(root.path, 'recordings'));
    var count = 0;
    final cutShort = <String>[];
    final refused = <(String, String)>[];
    for (final f in files) {
      final outcome = await importWav(
        f,
        recordingsDir: dir,
        sanitizedStem: sanitizeFileName(p.basenameWithoutExtension(f.name)),
        probe: (path) async {
          final info = await rust_core.wavInfo(path: path);
          return WavProbe(
            sampleRate: info.sampleRate,
            channels: info.channels,
            durationS: info.durationS,
          );
        },
      );
      if (outcome.status == WavImportStatus.imported) {
        await widget.db.addRecording(
          RecordingsCompanion.insert(
            name: outcome.name!,
            relativePath: await toRelativePath(outcome.destPath!),
            createdAt: DateTime.now(),
            durationMs: Value(outcome.durationMs!),
            sampleRate: outcome.sampleRate!,
            channels: Value(outcome.channels!),
          ),
        );
        count++;
        final actual = l10n.number(outcome.durationMs! / 1000, 2);
        final declared = l10n.number(outcome.declaredS ?? 0, 2);
        if (outcome.declaredS != null && declared != actual) {
          cutShort.add('${f.name}: ${l10n.wavCutShort(actual, declared)}');
        }
      } else {
        refused.add((f.name, errorText(outcome.error!, l10n)));
      }
    }
    return (count: count, cutShort: cutShort, refused: refused);
  }

  Future<void> _report(String title, List<String> lines) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(child: Text(lines.join('\n\n'))),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text(AppLocalizations.of(context)!.close),
        ),
      ],
    ),
  );

  @override
  void dispose() {
    _ticker?.cancel();
    _recordingClock.stop();
    _stateSub?.cancel();
    _levelSub?.cancel();
    _recorder.dispose();
    _search.dispose();
    _level.dispose();
    super.dispose();
  }

  /// A toggle is pending: a second tap must not stop and restart.
  bool _toggling = false;

  Future<void> _toggleRecording() async {
    if (_toggling) return;
    _toggling = true;
    try {
      await _recovery;
      await (_recording ? _stopTake() : _startTake());
    } catch (e) {
      if (!_recording) await _endCapture();
      if (mounted) {
        final l10n = AppLocalizations.of(context)!;
        _snack(l10n.recordingFailed(errorText(e, l10n)));
      }
    } finally {
      _toggling = false;
    }
  }

  Future<void> _startTake() async {
    final l10n = AppLocalizations.of(context)!;
    if (!await _recorder.hasPermission()) {
      _snack(
        l10n.microphonePermissionDenied,
        action: !_onPhone
            ? null
            : SnackBarAction(
                label: l10n.openSystemSettings,
                onPressed: openAppSettings,
              ),
      );
      return;
    }
    final options = widget.prefs.recordingOptions;
    _takeRate = options.sampleRate;
    _recordingPaused = false;
    _recordingClock.reset();
    Object? failure;
    // Before start, since an interruption can arrive while it is pending.
    _stateSub = _recorder.stateChanges().listen(
      (state) {
        if (!mounted) return;
        if (state == TakeState.stopped) {
          if (_recording && !_toggling) _recorderFailed(failure);
          return;
        }
        _setPaused(state == TakeState.paused);
      },
      onError: (Object error) {
        failure = error;
        if (mounted) _snack(l10n.recordingFailed(errorText(error, l10n)));
      },
    );
    listenForInterruptions(() => _setPaused(true));
    await requestRecordingNotification();
    _takePath = await _recorder.start(
      options: options,
      notification: l10n.recordingNotification,
    );
    _level.value = double.negativeInfinity;
    _levelSub = _recorder.levelDbfs().listen((db) {
      if (!mounted) return;
      _level.value = db;
      if (db >= clipThresholdDbfs) setState(() => _lastClipAt = DateTime.now());
    });
    if (!_recordingPaused) _recordingClock.start();
    _ticker = Timer.periodic(
      const Duration(seconds: 1),
      (_) => setState(() {}),
    );
    setState(() => _recording = true);
  }

  /// The take stays paused after an interruption: resuming would hide the gap.
  void _setPaused(bool paused) {
    if (!mounted) return;
    paused ? _recordingClock.stop() : _recordingClock.start();
    if (paused == _recordingPaused) return;
    setState(() => _recordingPaused = paused);
    final l10n = AppLocalizations.of(context)!;
    unawaited(
      updateRecordingNotification(
        paused ? l10n.recordingPausedNotification : l10n.recordingNotification,
      ),
    );
  }

  Future<void> _stopTake() async {
    final path = await _recorder.stop();
    await _endCapture();
    if (path != null) await _storeTake(path);
  }

  /// The recorder stopped by itself: keeps what it wrote and shows a dialog.
  Future<void> _recorderFailed(Object? error) async {
    _toggling = true;
    final path = _takePath;
    var stored = false;
    var kept = false;
    try {
      try {
        await _recorder.stop();
      } catch (_) {
        // It had already failed.
      }
      await _endCapture();
      stored = path != null && await _storeTake(path);
    } catch (e) {
      error ??= e;
      kept = path != null && await _holdsAudio(path);
    } finally {
      _toggling = false;
    }
    if (!mounted) return;
    final l10n = AppLocalizations.of(context)!;
    final detail = error == null ? '' : errorText(error, l10n);
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(l10n.recordingStoppedTitle),
        content: Text(
          (stored
                  ? l10n.recordingStoppedSaved(detail)
                  : kept
                  ? l10n.recordingStoppedKept(detail)
                  : l10n.recordingStoppedLost(detail))
              .trim(),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.close),
          ),
        ],
      ),
    );
  }

  Future<bool> _holdsAudio(String path) async {
    try {
      return (await probeWavHeader(path)).durationS > 0;
    } catch (_) {
      return false;
    }
  }

  Future<void> _endCapture() async {
    _ticker?.cancel();
    _recordingClock.stop();
    listenForInterruptions(null);
    await _stateSub?.cancel();
    _stateSub = null;
    await _levelSub?.cancel();
    _levelSub = null;
    _lastClipAt = null;
    _takePath = null;
    if (mounted) setState(() => _recording = false);
  }

  /// Adds a finished take to the library. False when it holds no audio.
  Future<bool> _storeTake(String path) async {
    final file = File(path);
    if (!await file.exists()) return false;
    await repairWavHeader(path, sampleRate: _takeRate);
    // The device may have used another sample rate.
    final info = await probeWavHeader(path);
    final relativePath = await toRelativePath(path);
    if (info.durationS <= 0 || !mounted) return false;
    final l10n = AppLocalizations.of(context)!;
    final started = takeStarted(path) ?? DateTime.now();
    await widget.db.addRecording(
      RecordingsCompanion.insert(
        name: l10n.defaultRecordingName(_stamp(started)),
        relativePath: relativePath,
        createdAt: started,
        durationMs: Value((info.durationS * 1000).round()),
        sampleRate: info.sampleRate,
        channels: Value(info.channels),
      ),
    );
    await clearTakeNote(file.parent);
    _search.clear(); // A filter would hide the new take.
    return true;
  }

  /// Adds takes that were not stored last time and clears what was left half
  /// done. Recording, importing and restoring wait for it.
  late final Future<void> _recovery = _recoverTakes();

  Future<void> _recoverTakes() async {
    try {
      final l10n = await _localizations();
      final root = await libraryRoot();
      final count = await recoverTakes(
        db: widget.db,
        root: root,
        takeName: (t) => l10n.recoveredTakeName(_stamp(t)),
      );
      if (count > 0) _snack(l10n.recoveredTakes(count));
      await clearUnfinishedRestores(
        database: widget.db,
        libraryDirectory: root,
      );
    } catch (_) {
      // The library list reports the error.
    }
  }

  /// Available after the first frame.
  Future<AppLocalizations> _localizations() async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) throw StateError('closed');
    return AppLocalizations.of(context)!;
  }

  @override
  void initState() {
    super.initState();
    unawaited(_recovery);
  }

  static String _stamp(DateTime now) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${now.year}-${two(now.month)}-${two(now.day)} '
        '${two(now.hour)}:${two(now.minute)}';
  }

  bool get _onPhone =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  void _snack(String message, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        action: action,
        // A persistent one would hold back later messages.
        persist: false,
        duration: Duration(seconds: action == null ? 4 : 10),
      ),
    );
  }

  bool _libraryOperation = false;

  /// Saves the open recording and reads the library; null when a save failed.
  /// Call it behind the progress dialog, which blocks the editor.
  Future<List<Recording>?> _savedLibrary() async {
    if (!(await _analysisKey.currentState?.prepareLibraryExport() ?? true)) {
      return null;
    }
    return widget.db.watchLibrary().first;
  }

  Future<T> _withLibraryProgress<T>(
    Future<T> Function(ValueNotifier<String> progress) action,
  ) async {
    final progress = ValueNotifier<String>('');
    final dialog = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: ValueListenableBuilder<String>(
            valueListenable: progress,
            builder: (_, label, _) => Row(
              children: [
                const CircularProgressIndicator(),
                const SizedBox(width: 16),
                Expanded(child: Text(label)),
              ],
            ),
          ),
        ),
      ),
    );
    try {
      return await action(progress);
    } finally {
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
      await dialog;
      progress.dispose();
    }
  }

  /// Measures one tier in every recording, each with its own settings.
  Future<void> _exportLibraryMeasurements() async {
    if (_libraryOperation || _changingRecording) return;
    _libraryOperation = true;
    final l10n = AppLocalizations.of(context)!;
    try {
      final sources = <int, (String, String?, AnnotationDoc?, Object?)>{};
      final tierNames = <String>{};
      final recordings = await _withLibraryProgress((progress) async {
        progress.value = l10n.preparingLibraryMeasurements;
        final recordings = await _savedLibrary();
        if (recordings == null) return null;
        for (var i = 0; i < recordings.length; i++) {
          final r = recordings[i];
          progress.value = l10n.measuringProgress(i + 1, recordings.length);
          final abs = await toAbsolutePath(r.relativePath);
          String? grid;
          try {
            grid = (await findSiblingTextGrid(abs))?.path;
            final doc = grid == null
                ? null
                : AnnotationDoc.fromTextGrid(
                    await rust_core.readTextGrid(path: grid),
                  );
            sources[r.id] = (abs, grid, doc, null);
            if (doc != null) {
              tierNames.addAll(
                doc.tiers.whereType<IntervalTierModel>().map((t) => t.name),
              );
            }
          } catch (e) {
            sources[r.id] = (abs, grid, null, e);
          }
        }
        return recordings;
      });
      if (recordings == null || !mounted) return;
      String? selectedTier;
      if (tierNames.isNotEmpty) {
        final names = tierNames.toList()..sort();
        var choice = names.first;
        selectedTier = await showDialog<String>(
          context: context,
          builder: (context) => StatefulBuilder(
            builder: (context, setDialogState) => AlertDialog(
              scrollable: true,
              title: Text(l10n.batchTierTitle),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(l10n.batchTierBody),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<String>(
                    initialValue: choice,
                    isExpanded: true,
                    items: names
                        .map(
                          (name) =>
                              DropdownMenuItem(value: name, child: Text(name)),
                        )
                        .toList(),
                    onChanged: (value) {
                      if (value != null) setDialogState(() => choice = value);
                    },
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(l10n.cancel),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, choice),
                  child: Text(l10n.measureLibraryAction),
                ),
              ],
            ),
          ),
        );
        if (selectedTier == null || !mounted) return;
      }
      final tierName = selectedTier ?? '';
      final files = <FileMeasures>[];
      final metadata = <Map<String, Object?>>[];
      final exclusions = <String>[];
      await _withLibraryProgress((progress) async {
        for (var i = 0; i < recordings.length; i++) {
          final r = recordings[i];
          final (abs, grid, doc, sourceError) = sources[r.id]!;
          progress.value = l10n.measuringProgress(i + 1, recordings.length);
          var status = 'exported';
          String? detail;
          String? shown;
          int? rowCount;
          var pastEnd = 0;
          AnalysisSettings? settings;
          String? editsPath;
          try {
            settings = settingsForRecording(
              r,
              widget.prefs.defaultAnalysisSettings ?? const AnalysisSettings(),
            );
            if (sourceError != null) throw sourceError;
            if (doc == null) {
              status = 'no_textgrid';
              detail = l10n.batchNoTextGrid;
            } else {
              final tiers = doc.tiers
                  .whereType<IntervalTierModel>()
                  .where((t) => t.name == tierName)
                  .toList();
              if (tiers.length != 1) {
                status = tiers.isEmpty ? 'missing_tier' : 'ambiguous_tier';
                detail = selectedTier == null
                    ? l10n.noIntervalTier
                    : tiers.isEmpty
                    ? l10n.batchMissingTier(tierName)
                    : l10n.batchAmbiguousTier(tierName);
              } else if (!tiers.single.intervals.any(
                (iv) => iv.text.isNotEmpty,
              )) {
                status = 'no_labelled_intervals';
                detail = l10n.noLabelledIntervals;
              } else {
                final s = settings;
                final candidateEditsPath = rust_core.pitchEditsPath(
                  wavPath: abs,
                );
                if (await File(candidateEditsPath).exists()) {
                  editsPath = candidateEditsPath;
                }
                final edits = await readPitchEdits(abs);
                if (edits != null) {
                  if (!pitchEditsMatch(
                    edits,
                    timeStepS: s.trackTimeStepS,
                    floorHz: s.pitchFloorHz,
                    ceilingHz: s.pitchCeilingHz,
                  )) {
                    throw StateError(l10n.analysisPitchBlocked);
                  }
                }
                var f0 = await rust_core.f0Track(
                  path: abs,
                  timeStepS: s.trackTimeStepS,
                  f0MinHz: s.pitchFloorHz,
                  f0MaxHz: s.pitchCeilingHz,
                );
                List<bool>? edited;
                if (edits != null) {
                  final applied = applyPitchEdits(f0, edits);
                  f0 = applied.track;
                  edited = applied.edited;
                }
                final durationS = r.durationMs == null
                    ? (await rust_core.wavInfo(path: abs)).durationS
                    : r.durationMs! / 1000;
                final inside = tiers.single.within(durationS);
                pastEnd = tiers.single.labelled - inside.labelled;
                final rows = measureIntervals(
                  inside,
                  f0: f0,
                  f0Edited: edited,
                  intensity: await rust_core.intensityTrack(
                    path: abs,
                    timeStepS: s.trackTimeStepS,
                    minPitchHz: s.intensityMinPitchHz,
                  ),
                  formants: await rust_core.formantTrack(
                    path: abs,
                    timeStepS: s.trackTimeStepS,
                    maxFormants: s.maxFormants,
                    ceilingHz: s.formantCeilingHz,
                    maxBandwidthHz: s.formantMaxBandwidthHz,
                  ),
                );
                rowCount = rows.length;
                files.add(
                  FileMeasures(
                    file: r.relativePath,
                    tierName: tierName,
                    rows: rows,
                    pitchEdited: edited != null,
                  ),
                );
              }
            }
          } catch (e) {
            status = 'error';
            detail = errorText(e);
            shown = l10n.batchFailed(errorText(e, l10n));
          }
          if (detail != null) exclusions.add('${r.name}: ${shown ?? detail}');
          metadata.add(
            await recordingMeasurementProvenance(
              recording: r,
              wavPath: abs,
              settings: settings ?? const AnalysisSettings(),
              textGridPath: grid,
              pitchEditsPath: editsPath,
              status: status,
              detail: detail,
              rows: rowCount,
            ),
          );
          if (pastEnd > 0) {
            metadata.last['intervals_outside_recording'] = pastEnd;
          }
          if (settings == null) {
            metadata.last['analysis_settings'] = null;
            metadata.last['formant_analysis'] = null;
            metadata.last['stored_analysis_settings_json'] =
                r.analysisSettingsJson;
          }
        }
      });
      if (!mounted) return;
      final rowCount = files.fold<int>(0, (n, f) => n + f.rows.length);
      final export = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l10n.batchExportReportTitle),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l10n.batchExportReportBody(
                      rowCount,
                      files.length,
                      exclusions.length,
                    ),
                  ),
                  if (exclusions.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(exclusions.join('\n\n')),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.exportResults),
            ),
          ],
        ),
      );
      if (export != true || !mounted) return;
      final csv = batchMeasurementsCsv(files);
      final report = measurementsMetadataJson(
        softwareVersion: await loadAppVersion(),
        tierName: tierName,
        recordings: metadata,
      );
      if (!mounted) return;
      if (_onPhone) {
        final (csvFile, jsonFile) = await writeExport(
          (dir) async => (
            await File(
              p.join(dir.path, 'library_measures.csv'),
            ).writeAsString(csv),
            await File(
              p.join(dir.path, 'library_measures.metadata.json'),
            ).writeAsString(report),
          ),
        );
        if (!mounted) return;
        await shareFilesFrom(context, [
          XFile(csvFile.path, mimeType: 'text/csv'),
          XFile(jsonFile.path, mimeType: 'application/json'),
        ]);
      } else {
        final location = await getSaveLocation(
          suggestedName: 'library_measures.csv',
          acceptedTypeGroups: const [
            XTypeGroup(label: 'CSV', extensions: ['csv']),
          ],
        );
        if (location == null || !mounted) return;
        await File(location.path).writeAsString(csv);
        await File(
          p.setExtension(location.path, '.metadata.json'),
        ).writeAsString(report);
        _snack(l10n.libraryMeasurementsExported(rowCount, files.length));
      }
    } catch (e) {
      if (mounted) _snack(l10n.exportFailed(errorText(e, l10n)));
    } finally {
      _libraryOperation = false;
    }
  }

  Future<void> _backupLibrary() async {
    if (_libraryOperation || _changingRecording) return;
    _libraryOperation = true;
    final l10n = AppLocalizations.of(context)!;
    try {
      final backup = await _withLibraryProgress((progress) async {
        progress.value = l10n.preparingLibraryBackup;
        final recordings = await _savedLibrary();
        if (recordings == null) return null;
        if (recordings.isEmpty) {
          _snack(l10n.libraryEmpty);
          return null;
        }
        final rows = <(Recording, String, String?, String?)>[];
        final unsaved = <String>[];
        for (final r in recordings) {
          final abs = await toAbsolutePath(r.relativePath);
          if (await File(AnalysisController.draftPath(abs)).exists()) {
            unsaved.add(r.name);
          }
          final grid = await findSiblingTextGrid(abs);
          final edits = rust_core.pitchEditsPath(wavPath: abs);
          rows.add((
            r,
            abs,
            grid?.path,
            await File(edits).exists() ? edits : null,
          ));
        }
        return writeExport((dir) async {
          final output = File(p.join(dir.path, 'openphon_library.zip'));
          final leftOut = await writeLibraryArchive(
            output: output,
            items: planBackup(rows, sanitizeFileName),
            defaultSettings:
                widget.prefs.defaultAnalysisSettings ??
                const AnalysisSettings(),
            softwareVersion: await loadAppVersion(),
            probeWav: probeWavHeader,
            validateTextGrid: (path) async {
              await rust_core.readTextGrid(path: path);
            },
            validatePitchEdits: (path) async {
              rust_core.parsePitchEdits(text: await File(path).readAsString());
            },
          );
          return (
            archive: output,
            count: recordings.length,
            leftOut: leftOut,
            unsaved: unsaved,
          );
        });
      });
      if (backup == null || !mounted) return;
      if (backup.leftOut.isNotEmpty || backup.unsaved.isNotEmpty) {
        final goOn = await _confirmIncomplete(backup.leftOut, backup.unsaved);
        if (!goOn || !mounted) return await deleteExport(backup.archive);
      }
      if (_onPhone) {
        await shareFilesFrom(context, [
          XFile(backup.archive.path, mimeType: 'application/zip'),
        ]);
      } else {
        final location = await getSaveLocation(
          suggestedName: 'openphon_library.zip',
          acceptedTypeGroups: [backupFileType(l10n.backupFileType)],
        );
        try {
          if (location == null || !mounted) return;
          await publishLibraryArchive(
            source: backup.archive,
            destination: File(location.path),
          );
        } finally {
          await deleteExport(backup.archive);
        }
        final lost = backup.leftOut.where((e) => e.part == BackupPart.audio);
        _snack(l10n.backupDone(backup.count - lost.length));
      }
    } catch (e) {
      if (mounted) _snack(l10n.exportFailed(errorText(e, l10n)));
    } finally {
      _libraryOperation = false;
    }
  }

  /// [unsaved] names the recordings with a draft.
  Future<bool> _confirmIncomplete(
    List<LeftOut> leftOut,
    List<String> unsaved,
  ) async {
    final l10n = AppLocalizations.of(context)!;
    final names = [
      for (final e in leftOut)
        '${e.recording.name} (${switch (e.part) {
          BackupPart.audio => l10n.backupAudio,
          BackupPart.textGrid => l10n.textGridMenu,
          BackupPart.pitchEdits => l10n.backupPitchEdits,
          BackupPart.settings => l10n.backupSettings,
        }})',
    ];
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(
              names.isEmpty
                  ? l10n.backupUnsavedTitle
                  : l10n.backupIncompleteTitle,
            ),
            content: SingleChildScrollView(
              child: Text(
                [
                  if (names.isNotEmpty)
                    l10n.backupIncompleteBody(names.join('\n')),
                  if (unsaved.isNotEmpty)
                    l10n.backupUnsavedBody(unsaved.join('\n')),
                ].join('\n\n'),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(l10n.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(l10n.continueAction),
              ),
            ],
          ),
        ) ??
        false;
  }

  /// Whether to restore also the recordings already in the library; null to
  /// cancel.
  Future<bool?> _confirmRepeated(int total, int repeated) async {
    if (!mounted) return null;
    final l10n = AppLocalizations.of(context)!;
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(l10n.restoreRepeatedTitle),
        content: Text(l10n.restoreRepeatedBody(total, repeated)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.restoreAll),
          ),
          if (repeated < total)
            FilledButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.restoreMissing),
            ),
        ],
      ),
    );
  }

  Future<void> _restoreLibrary() async {
    if (_libraryOperation) return;
    _libraryOperation = true;
    final l10n = AppLocalizations.of(context)!;
    var selected = const <XFile>[];
    try {
      selected = await openFiles(
        acceptedTypeGroups: [backupFileType(l10n.backupFileType)],
      );
      if (selected.isEmpty || !mounted) return;
      if (selected.length != 1) throw FormatException(l10n.selectOneBackup);
      final count = await _withLibraryProgress((progress) async {
        progress.value = l10n.validatingLibraryBackup;
        return withLocalDocument(selected.single, (path) async {
          final validated = await validateLibraryArchive(
            input: File(path),
            temporaryDirectory: File(path).parent,
            probeWav: probeWavHeader,
            validateTextGrid: (path) async {
              await rust_core.readTextGrid(path: path);
            },
            validatePitchEdits: (path) async {
              rust_core.parsePitchEdits(text: await File(path).readAsString());
            },
          );
          try {
            await _recovery;
            final root = await libraryRoot();
            var except = await alreadyInLibrary(
              archive: validated,
              database: widget.db,
              libraryDirectory: root,
            );
            if (except.isNotEmpty) {
              final all = await _confirmRepeated(
                validated.recordings.length,
                except.length,
              );
              if (all == null) return null;
              if (all) except = const {};
            }
            progress.value = l10n.restoringLibraryBackup;
            return await restoreLibraryArchive(
              archive: validated,
              database: widget.db,
              libraryDirectory: root,
              except: except,
            );
          } finally {
            await validated.dispose();
          }
        });
      });
      if (mounted && count != null) {
        _refreshMetadata();
        _snack(l10n.restoreDone(count));
      }
    } catch (e) {
      if (mounted) _snack(l10n.restoreFailed(errorText(e, l10n)));
    } finally {
      await deletePickedCopies(selected);
      _libraryOperation = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final expanded = isExpanded(context);
    return PopScope<void>(
      canPop: _selectedId == null && !_recording,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_selectedId != null) {
          _selectRecording(null);
        } else {
          _snack(AppLocalizations.of(context)!.recordingInProgress);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          // A phone held sideways has little height.
          toolbarHeight: MediaQuery.sizeOf(context).height < kExpandedMinHeight
              ? 40
              : null,
          leading: _selectedId == null
              ? null
              : BackButton(onPressed: () => _selectRecording(null)),
          title: Text(
            !expanded && _selectedName != null
                ? _selectedName!
                : AppLocalizations.of(context)!.appTitle,
          ),
          actions: [
            if (expanded || _selectedId == null) ...[
              IconButton(
                icon: const Icon(Icons.library_add_outlined),
                tooltip: AppLocalizations.of(context)!.importAudioTooltip,
                onPressed: _importAudio,
              ),
              IconButton(
                icon: const Icon(Icons.settings_outlined),
                tooltip: AppLocalizations.of(context)!.settings,
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => SettingsPage(prefs: widget.prefs),
                  ),
                ),
              ),
              PopupMenuButton<String>(
                onSelected: (v) {
                  if (v == 'measure_all') _exportLibraryMeasurements();
                  if (v == 'backup') _backupLibrary();
                  if (v == 'restore') _restoreLibrary();
                },
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: 'measure_all',
                    child: Text(
                      AppLocalizations.of(context)!.exportLibraryMeasurements,
                    ),
                  ),
                  PopupMenuItem(
                    value: 'backup',
                    child: Text(
                      AppLocalizations.of(context)!.backupLibraryMenu,
                    ),
                  ),
                  PopupMenuItem(
                    value: 'restore',
                    child: Text(
                      AppLocalizations.of(context)!.restoreLibraryMenu,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
        // Over the list, clear of the editor's controls.
        floatingActionButtonLocation: expanded
            ? FloatingActionButtonLocation.startFloat
            : FloatingActionButtonLocation.endFloat,
        floatingActionButton: !expanded && _selectedId != null
            ? null
            : Builder(
                builder: (context) {
                  final l10n = AppLocalizations.of(context)!;
                  final scheme = Theme.of(context).colorScheme;
                  // Stays lit for a while; the 1 s clock turns it off.
                  final clipping =
                      _recording &&
                      !_recordingPaused &&
                      clipIndicatorActive(_lastClipAt, DateTime.now());
                  return FloatingActionButton.extended(
                    onPressed: _toggleRecording,
                    icon: Icon(_recording ? Icons.stop : Icons.mic),
                    label: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: MediaQuery.sizeOf(context).width - 96,
                      ),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          !_recording ? l10n.record : _stopLabel(l10n),
                        ),
                      ),
                    ),
                    backgroundColor: !_recording
                        ? null
                        : clipping
                        ? scheme.error
                        : scheme.errorContainer,
                    foregroundColor: _recording && clipping
                        ? scheme.onError
                        : null,
                  );
                },
              ),
        body: StreamBuilder<List<Recording>>(
          stream: widget.db.watchLibrary(),
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    AppLocalizations.of(context)!.libraryUnreadable(
                      errorText(snapshot.error!, AppLocalizations.of(context)),
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
              );
            }
            if (!snapshot.hasData) return const SizedBox.shrink();
            final items = snapshot.data!;
            if (items.isEmpty) {
              return const _EmptyLibrary();
            }
            final list = _LibraryList(
              recordings: items,
              search: _search,
              tile: (r) => _RecordingTile(
                key: ValueKey(r.id),
                recording: r,
                meta: _metaFor(r),
                selected: expanded && r.id == _selectedId,
                onTap: () => _selectRecording(r),
                onDelete: () => _delete(r),
                onExport: () => _exportPair(r),
                onRename: () => _rename(r),
              ),
            );
            Recording? selected;
            for (final r in items) {
              if (r.id == _selectedId) selected = r;
            }
            final analysis = selected == null
                ? null
                : AnalysisView(
                    key: _analysisKey,
                    recording: selected,
                    db: widget.db,
                    prefs: widget.prefs,
                    defaultSettings: widget.prefs.defaultAnalysisSettings,
                    controllerFactory: widget.controllerFactory,
                    onAnnotationSaved: _refreshMetadata,
                  );
            if (!expanded) {
              return SafeArea(
                top: false,
                // The list scrolls under the system bar.
                bottom: analysis != null,
                child: analysis ?? list,
              );
            }
            return SafeArea(
              top: false,
              child: Row(
                children: [
                  SizedBox(width: 360, child: list),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: selected == null
                        ? Center(
                            child: Text(
                              AppLocalizations.of(context)!.selectRecordingHint,
                            ),
                          )
                        : analysis!,
                  ),
                ],
              ),
            );
          },
        ),
        bottomNavigationBar: !_recording
            ? null
            : _RecordingBar(
                level: _level,
                paused: _recordingPaused,
                tooLong: lengthLimit(_recordingClock.elapsed, _takeRate),
                // The editor of a phone hides the record button.
                stopLabel: !expanded && _selectedId != null
                    ? _stopLabel(AppLocalizations.of(context)!)
                    : null,
                clipping:
                    !_recordingPaused &&
                    clipIndicatorActive(_lastClipAt, DateTime.now()),
                onStop: _toggleRecording,
              ),
      ),
    );
  }

  String _stopLabel(AppLocalizations l10n) {
    if (_recordingPaused) return l10n.recordingPaused;
    final s = _recordingClock.elapsed.inSeconds;
    return l10n.stopElapsed(
      '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}',
    );
  }

  Future<void> _delete(Recording r) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(AppLocalizations.of(context)!.deleteRecordingTitle(r.name)),
        content: Text(AppLocalizations.of(context)!.deleteRecordingBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(AppLocalizations.of(context)!.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(AppLocalizations.of(context)!.delete),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    // A pending write would bring its file back.
    if (r.id == _selectedId) await _analysisKey.currentState?.settle();
    final abs = await toAbsolutePath(r.relativePath);
    final file = File(abs);
    if (await file.exists()) await file.delete();
    final grid = await findSiblingTextGrid(abs);
    if (grid != null) await grid.delete();
    await writePitchEdits(abs, null);
    final draft = File(AnalysisController.draftPath(abs));
    if (await draft.exists()) await draft.delete();
    await widget.db.deleteRecording(r.id);
    if (mounted) {
      setState(() {
        if (_selectedId == r.id) {
          _selectedId = null;
          _selectedName = null;
        }
        _tileMeta.clear();
      });
    }
  }

  Future<void> _rename(Recording r) async {
    final name = await showDialog<String>(
      context: context,
      builder: (context) => _RenameDialog(initial: r.name),
    );
    final trimmed = name?.trim();
    if (trimmed == null || trimmed.isEmpty || trimmed == r.name) return;
    await widget.db.renameRecording(r.id, trimmed);
    if (mounted && _selectedId == r.id) setState(() => _selectedName = trimmed);
  }

  /// Copies the WAV and its TextGrid under one name into a folder that the user
  /// picks.
  Future<void> _exportPair(Recording r) async {
    if (_libraryOperation || _changingRecording) return;
    try {
      if (r.id == _selectedId) {
        final saved = await _withLibraryProgress(
          (_) async =>
              await _analysisKey.currentState?.prepareLibraryExport() ?? true,
        );
        if (!saved) return;
      }
      await _exportPairInner(r);
    } catch (e) {
      if (!mounted) return;
      final l10n = AppLocalizations.of(context)!;
      _snack(l10n.exportFailed(errorText(e, l10n)));
    }
  }

  Future<void> _exportPairInner(Recording r) async {
    if (_onPhone) {
      final abs = await toAbsolutePath(r.relativePath);
      final stem = sanitizeFileName(r.name);
      final files = await writeExport((dir) async {
        final written = await exportPairTo(dir.path, abs, r.name);
        return [
          XFile(p.join(dir.path, '$stem.wav'), mimeType: 'audio/x-wav'),
          if (written == 2)
            XFile(p.join(dir.path, '$stem.TextGrid'), mimeType: 'text/plain'),
        ];
      });
      if (!mounted) return;
      await shareFilesFrom(context, files);
      return;
    }
    final dir = await getDirectoryPath();
    if (dir == null) return;
    final abs = await toAbsolutePath(r.relativePath);
    final stem = sanitizeFileName(r.name);
    final wavTarget = p.join(dir, '$stem.wav');
    final grid = await findSiblingTextGrid(abs);
    final gridTarget = p.join(dir, '$stem.TextGrid');
    final clash =
        await File(wavTarget).exists() ||
        (grid != null && await File(gridTarget).exists());
    if (clash && mounted) {
      final overwrite = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(AppLocalizations.of(context)!.overwriteTitle),
          content: Text(AppLocalizations.of(context)!.overwriteBody(stem)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(AppLocalizations.of(context)!.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(AppLocalizations.of(context)!.overwrite),
            ),
          ],
        ),
      );
      if (overwrite != true) return;
    }
    if (!mounted) return;
    final l10n = AppLocalizations.of(context)!;
    String message;
    try {
      final written = await exportPairTo(dir, abs, r.name);
      message = written == 2
          ? l10n.exportedPair(stem)
          : l10n.exportedWavOnly(stem);
    } catch (e) {
      message = l10n.exportFailed(errorText(e, l10n));
    }
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }
}

/// Owns its text controller, which must outlive the exit animation.
class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.initial});

  final String initial;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  /// Keeps the focus when the phone is turned.
  final _field = GlobalKey();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // The keyboard leaves little room: sideways, one line.
    final lines =
        MediaQuery.sizeOf(context).height /
        MediaQuery.textScalerOf(context).scale(1);
    final tight = lines < kExpandedMinHeight;
    final field = TextField(
      key: _field,
      controller: _controller,
      autofocus: true,
      decoration: InputDecoration(
        labelText: tight ? l10n.renameRecordingTitle : null,
      ),
      onSubmitted: (v) => Navigator.pop(context, v),
    );
    final cancel = TextButton(
      onPressed: () => Navigator.pop(context),
      child: Text(l10n.cancel),
    );
    final rename = FilledButton(
      onPressed: () => Navigator.pop(context, _controller.text),
      child: Text(l10n.rename),
    );
    if (isShort(context)) {
      return Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 4, 16, 8),
          child: Row(
            children: [
              Expanded(child: field),
              const SizedBox(width: 8),
              cancel,
              const SizedBox(width: 8),
              rename,
            ],
          ),
        ),
      );
    }
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
      title: tight ? null : Text(l10n.renameRecordingTitle),
      content: field,
      actions: [cancel, rename],
    );
  }
}

/// The recordings, with a search field when there are many.
class _LibraryList extends StatelessWidget {
  const _LibraryList({
    required this.recordings,
    required this.search,
    required this.tile,
  });

  static const searchFrom = 6;

  static final _combiningMark = RegExp('[\u0300-\u036f]');

  /// Lower case without accents: "senal" finds "Señal".
  static String _plain(String s) {
    const from = 'áàâäãéèêëíìîïóòôöõúùûüñç';
    const to = 'aaaaaeeeeiiiiooooouuuunc';
    final out = StringBuffer();
    for (final c in s.toLowerCase().split('')) {
      if (_combiningMark.hasMatch(c)) continue;
      final i = from.indexOf(c);
      out.write(i < 0 ? c : to[i]);
    }
    return out.toString();
  }

  final List<Recording> recordings;
  final TextEditingController search;
  final Widget Function(Recording recording) tile;

  @override
  Widget build(BuildContext context) {
    // Keeps the last recording clear of the record button.
    const padding = EdgeInsets.only(bottom: 88);
    if (recordings.length < searchFrom) {
      return ListView(
        padding: padding,
        children: [for (final r in recordings) tile(r)],
      );
    }
    final l10n = AppLocalizations.of(context)!;
    return ListenableBuilder(
      listenable: search,
      builder: (context, _) {
        final query = _plain(search.text.trim());
        final found = [
          for (final r in recordings)
            if (_plain(r.name).contains(query)) r,
        ];
        // A sliver can be cut when the keyboard leaves too little height.
        return CustomScrollView(
          slivers: [
            PinnedHeaderSliver(
              child: Container(
                color: Theme.of(context).scaffoldBackgroundColor,
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: TextField(
                  controller: search,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: l10n.searchRecordings,
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: query.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.close),
                            tooltip: l10n.clearSearch,
                            onPressed: search.clear,
                          ),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
            ),
            if (found.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      l10n.noSearchResults(search.text.trim()),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              )
            else
              SliverPadding(
                padding: padding,
                sliver: SliverList.builder(
                  itemCount: found.length,
                  itemBuilder: (context, i) => tile(found[i]),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Level of the take in progress, from -60 to 0 dBFS, in the error color while
/// clipping; or what has paused it. Has a Stop button where there is no other.
class _RecordingBar extends StatelessWidget {
  const _RecordingBar({
    required this.level,
    required this.onStop,
    required this.clipping,
    required this.paused,
    this.stopLabel,
    this.tooLong,
  });

  static const floorDbfs = -60.0;

  final ValueNotifier<double> level;
  final VoidCallback onStop;
  final bool clipping;
  final bool paused;
  final String? stopLabel;
  final Duration? tooLong;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final state = paused
        ? _interruption(context, l10n, scheme)
        : _meter(l10n, scheme);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (tooLong case final limit?)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  l10n.recordingTooLong(limit.inMinutes),
                  style: TextStyle(color: scheme.error),
                ),
              ),
            if (stopLabel == null)
              state
            else if (isShort(context))
              Row(
                children: [
                  Expanded(child: state),
                  const SizedBox(width: 16),
                  _stop(stopLabel!),
                ],
              )
            else ...[
              _stop(stopLabel!),
              const SizedBox(height: 8),
              state,
            ],
          ],
        ),
      ),
    );
  }

  Widget _stop(String label) => FilledButton.icon(
    onPressed: onStop,
    icon: const Icon(Icons.stop),
    label: Text(label),
  );

  Widget _interruption(
    BuildContext context,
    AppLocalizations l10n,
    ColorScheme scheme,
  ) => Semantics(
    liveRegion: true,
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height / 5,
      ),
      child: SingleChildScrollView(
        child: Text(
          l10n.recordingInterrupted,
          style: TextStyle(color: scheme.error),
        ),
      ),
    ),
  );

  Widget _meter(AppLocalizations l10n, ColorScheme scheme) =>
      ValueListenableBuilder<double>(
        valueListenable: level,
        builder: (context, db, _) {
          final shown = db.isFinite ? db.clamp(floorDbfs, 0.0) : floorDbfs;
          final loud = clipping || db >= clipThresholdDbfs;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                children: [
                  Text(l10n.inputLevel),
                  Text(
                    loud
                        ? l10n.inputClipping
                        : l10n.inputLevelValue('${shown.round()}'),
                    style: loud ? TextStyle(color: scheme.error) : null,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              LinearProgressIndicator(
                value: 1 - shown / floorDbfs,
                minHeight: 8,
                borderRadius: BorderRadius.circular(4),
                color: loud ? scheme.error : null,
                semanticsLabel: l10n.inputLevel,
              ),
            ],
          );
        },
      );
}

class _RecordingTile extends StatelessWidget {
  const _RecordingTile({
    super.key,
    required this.recording,
    required this.meta,
    required this.selected,
    required this.onTap,
    required this.onDelete,
    required this.onExport,
    required this.onRename,
  });

  final Recording recording;
  final Future<TileMeta> meta;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  final VoidCallback onExport;
  final VoidCallback onRename;

  /// Keeps a figure on one line.
  static String _figure(String s) =>
      s.contains(RegExp(r'\d')) ? s.replaceAll(' ', '\u00a0') : s;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<TileMeta>(
      future: meta,
      builder: (context, snapshot) {
        final m = snapshot.data;
        final envelope = m?.envelope;
        final l10n = AppLocalizations.of(context)!;
        final poor = isPoorQuality(m?.quality);
        final recorded = DateFormat.yMMMd(
          l10n.localeName,
        ).add_Hm().format(recording.createdAt);
        final details = [
          if (recording.durationMs case final ms?) formatDuration(ms, l10n),
          formatSampleRate(recording.sampleRate, l10n),
          switch (recording.channels) {
            1 => l10n.channelsMono,
            2 => l10n.channelsStereo,
            final n => l10n.channelsMany(n),
          },
          if (m?.sizeBytes != null) formatBytes(m!.sizeBytes!, l10n),
          ...formatQuality(m?.quality, l10n),
        ].map(_figure).join(', ');
        // No room beside the drawing at the largest text sizes of iOS.
        final huge = MediaQuery.textScalerOf(context).scale(14) > 28;
        return ListTile(
          selected: selected,
          onTap: onTap,
          leading: huge
              ? null
              : envelope == null
              ? const Icon(Icons.graphic_eq)
              : ExcludeSemantics(
                  child: SizedBox(
                    width: 56,
                    height: 40,
                    child: CustomPaint(
                      painter: _EnvelopeThumb(
                        envelope,
                        Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ),
                ),
          title: Row(
            children: [
              Flexible(
                child: Text(
                  recording.name,
                  maxLines: huge ? null : 2,
                  overflow: huge ? null : TextOverflow.ellipsis,
                ),
              ),
              if (m?.hasTextGrid ?? false) ...[
                const SizedBox(width: 6),
                Icon(
                  Icons.notes,
                  size: 14,
                  semanticLabel: AppLocalizations.of(context)!.textGridBadge,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ],
            ],
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(recorded),
              Text(
                details,
                style: poor
                    ? TextStyle(color: Theme.of(context).colorScheme.error)
                    : null,
              ),
            ],
          ),
          trailing: PopupMenuButton<String>(
            tooltip: AppLocalizations.of(context)!.recordingActions,
            onSelected: (v) {
              switch (v) {
                case 'rename':
                  onRename();
                case 'export':
                  onExport();
                case 'delete':
                  onDelete();
              }
            },
            itemBuilder: (context) => [
              PopupMenuItem(
                value: 'rename',
                child: Text(AppLocalizations.of(context)!.rename),
              ),
              PopupMenuItem(
                value: 'export',
                child: Text(AppLocalizations.of(context)!.exportPairMenu),
              ),
              PopupMenuItem(
                value: 'delete',
                child: Text(AppLocalizations.of(context)!.delete),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Waveform thumbnail of a library tile.
class _EnvelopeThumb extends CustomPainter {
  const _EnvelopeThumb(this.envelope, this.color);

  final List<double> envelope;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (envelope.isEmpty) return;
    final paint = Paint()
      ..color = color
      ..strokeWidth = math.max(1.0, size.width / envelope.length - 0.5)
      ..strokeCap = StrokeCap.round;
    final mid = size.height / 2;
    for (var i = 0; i < envelope.length; i++) {
      final x = (i + 0.5) * size.width / envelope.length;
      // At least 1 px, for silence.
      final h = math.max(1.0, envelope[i] * mid);
      canvas.drawLine(Offset(x, mid - h), Offset(x, mid + h), paint);
    }
  }

  @override
  bool shouldRepaint(_EnvelopeThumb old) =>
      old.color != color || !identical(old.envelope, envelope);
}

class _EmptyLibrary extends StatelessWidget {
  const _EmptyLibrary();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.mic_none,
            size: 56,
            color: Theme.of(context).colorScheme.outline,
          ),
          const SizedBox(height: 12),
          Text(
            AppLocalizations.of(context)!.noRecordingsYet,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text(AppLocalizations.of(context)!.tapRecordHint),
        ],
      ),
    );
  }
}
