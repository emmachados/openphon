import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../annotation/annotation_editor.dart';
import '../annotation/annotation_model.dart';
import '../audio/playback_service.dart';
import '../audio/recorder_service.dart'
    show findSiblingTextGrid, toAbsolutePath;
import '../data/database.dart';
import '../data/annotation_storage.dart';
import '../rust/api/core.dart' as rust;
import 'analysis_settings.dart';
import 'analysis_track_loader.dart';
import 'pitch_edits.dart' as pe;
import 'spectrogram_image.dart';

/// Visible time range, in seconds.
@immutable
class TimeViewport {
  const TimeViewport(this.t0, this.t1) : assert(t1 > t0);

  final double t0;
  final double t1;

  double get span => t1 - t0;

  bool contains(double t) => t >= t0 && t <= t1;

  @override
  bool operator ==(Object other) =>
      other is TimeViewport && other.t0 == t0 && other.t1 == t1;

  @override
  int get hashCode => Object.hash(t0, t1);
}

/// Selected time interval, ordered.
@immutable
class TimeSelection {
  const TimeSelection(double a, double b)
    : t0 = a < b ? a : b,
      t1 = a < b ? b : a;

  final double t0;
  final double t1;

  double get span => t1 - t0;
}

/// A boundary (index 1..n-1) or point selected in the tier strip.
@immutable
class AnnotationHit {
  const AnnotationHit({
    required this.tier,
    required this.index,
    required this.isPoint,
  });

  final int tier;
  final int index;
  final bool isPoint;
}

/// Boundary or point being dragged, with its preview time.
@immutable
class AnnotationDrag {
  const AnnotationDrag({
    required this.tier,
    required this.index,
    required this.isPoint,
    required this.timeS,
  });

  final int tier;
  final int index;
  final bool isPoint;
  final double timeS;

  AnnotationDrag at(double t) =>
      AnnotationDrag(tier: tier, index: index, isPoint: isPoint, timeS: t);
}

/// Waveform envelope and the range it was computed for.
class EnvelopeSlice {
  EnvelopeSlice(this.t0, this.t1, this.data);

  final double t0;
  final double t1;
  final rust.WaveformEnvelope data;
}

const double kMinViewportSpanS = 0.02;

/// Why an annotation could not be read or written.
enum AnnotationProblem {
  recordingNotOpen,
  noTextGrid,
  notATextGrid,

  /// The user kept the current annotation.
  declined,
}

enum AnalysisTrackKind { pitch, intensity, formants }

/// State of one open recording: sound, playback, viewport, selection, cursor.
class AnalysisController extends ChangeNotifier {
  AnalysisController(
    this.recording, {
    this.onSaveSettings,
    this.writeAnnotation = writeAnnotationAtomically,
    this.writeDraft = writeAnnotationAtomically,
    this.readPitchEdits = pe.readPitchEdits,
    this.writePitchEdits = pe.writePitchEdits,
    this.trackLoader,
    AnalysisSettings? defaultSettings,
  }) : settings = recording.analysisSettingsJson == null
           ? (defaultSettings ?? const AnalysisSettings())
           : AnalysisSettings.fromJson(recording.analysisSettingsJson!) {
    final stored = recording.analysisSettingsJson;
    try {
      if (stored != null) {
        settings = AnalysisSettings.fromJson(stored, strict: true);
      }
      settings.validate();
    } on FormatException catch (e) {
      settingsReadError = e;
    }
  }

  final Recording recording;

  final Future<void> Function(int recordingId, String json)? onSaveSettings;

  final Future<void> Function({
    required String path,
    required rust.TextGridData data,
  })
  writeAnnotation;

  /// Stores unsaved annotation edits beside the recording.
  final Future<void> Function({
    required String path,
    required rust.TextGridData data,
  })
  writeDraft;

  final Future<rust.PitchEditsData?> Function(String absWavPath) readPitchEdits;
  final Future<void> Function(String absWavPath, rust.PitchEditsData? data)
  writePitchEdits;

  final AnalysisTrackLoader? trackLoader;

  AnalysisSettings settings;

  /// Created on first use: tests run without the audio plugin.
  PlaybackService get playback => _playback ??= PlaybackService();
  PlaybackService? _playback;

  /// The player; null before its first use.
  PlaybackService? get activePlayback => _playback;

  rust.Sound? _sound;
  String? _absolutePath;
  Object? error;
  bool get isOpen => _sound != null;
  double durationS = 0;

  TimeViewport viewport = const TimeViewport(0, 1);
  TimeSelection? selection;
  double? cursorTimeS;

  EnvelopeSlice? envelope;

  /// Null until the whole waveform has been read.
  double? peakDbfs;
  Timer? _settleTimer;
  int _envelopeGeneration = 0;
  int _requestedBuckets = 0;
  bool _disposed = false;

  double get sgWindowS => settings.spectrogramWindowS;
  double get sgMaxFreqHz => settings.spectrogramMaxFreqHz;
  double get sgPreEmphasisHz => settings.spectrogramPreEmphasisHz;
  double get sgDynamicRangeDb => settings.dynamicRangeDb;
  double get sgMinTimeStepS => settings.spectrogramMinTimeStepS;

  SpectrogramImage? spectrogramImage;
  final SpectrogramCache _sgCache = SpectrogramCache();
  int _sgWidthPx = 0;

  double get pitchFloorHz => settings.pitchFloorHz;
  double get pitchCeilingHz => settings.pitchCeilingHz;
  int get maxFormants => settings.maxFormants;
  double get formantCeilingHz => settings.formantCeilingHz;
  double get intensityMinPitchHz => settings.intensityMinPitchHz;
  double get trackTimeStepS => settings.trackTimeStepS;

  /// F0 track with the manual corrections applied.
  rust.F0TrackData? f0Track;

  /// Automatic track with each frame's candidates.
  rust.F0CandidatesData? f0Candidates;

  /// Frames of [f0Track] set by hand; null when no edits apply.
  List<bool>? f0EditedMask;

  /// Null while the track loads and when stored edits have other settings.
  pe.PitchEditor? pitchEditor;

  /// Edits in the sidecar file.
  rust.PitchEditsData? storedPitchEdits;

  bool pitchEditMode = false;

  /// Width of the plots; null before layout.
  double? plotWidthPx;

  /// Candidates are drawn and picked when frames are at least 3 px apart.
  bool candidatesFit(double plotWidthPx) {
    final times = f0Candidates?.timesS;
    return times != null &&
        times.length > 1 &&
        (times[1] - times[0]) / viewport.span * plotWidthPx >= 3;
  }

  bool get candidatesShown => switch (plotWidthPx) {
    final width? => candidatesFit(width),
    null => true,
  };

  /// Last failure writing the sidecar.
  Object? pitchEditsError;

  /// The sidecar could not be parsed. Editing stays off until it is discarded.
  Object? pitchEditsUnreadable;
  Future<void> _pitchSave = Future.value();
  bool _discardingPitchEdits = false;

  /// Stored edits have other pitch settings and are not shown.
  bool get pitchEditsMismatch =>
      f0Candidates != null && pitchEditor == null && storedPitchEdits != null;

  rust.IntensityTrackData? intensityTrack;
  rust.FormantTrackData? formantTrack;
  final _trackGenerations = <AnalysisTrackKind, int>{};
  final _loadingTracks = <AnalysisTrackKind>{};
  final _trackErrors = <AnalysisTrackKind, Object>{};
  bool get tracksLoading => _loadingTracks.isNotEmpty;
  Map<AnalysisTrackKind, Object> get trackErrors =>
      Map.unmodifiable(_trackErrors);

  Object? settingsSaveError;
  Object? settingsReadError;
  Future<void> _settingsSave = Future.value();

  bool get pitchReady =>
      settingsReadError == null &&
      !_discardingPitchEdits &&
      !_loadingTracks.contains(AnalysisTrackKind.pitch) &&
      !_trackErrors.containsKey(AnalysisTrackKind.pitch) &&
      f0Track != null &&
      !pitchEditsMismatch &&
      pitchEditsUnreadable == null;

  bool get measurementsReady =>
      !tracksLoading &&
      _trackErrors.isEmpty &&
      pitchReady &&
      intensityTrack != null &&
      formantTrack != null &&
      settingsSaveError == null &&
      pitchEditsError == null;

  AnalysisTrackLoader? get _loader =>
      trackLoader ??
      (_sound == null ? null : SoundAnalysisTrackLoader(_sound!));

  /// Null while no TextGrid is loaded.
  AnnotationEditor? annotation;

  /// Puts the label being typed into [annotation].
  void Function()? commitLabel;

  /// Tier that taps and keys edit.
  int activeTier = 0;

  /// TextGrid beside the WAV, with its name as in Praat.
  String? annotationPath;

  /// Why the TextGrid beside the recording could not be read.
  Object? annotationError;

  /// Edits left unsaved when the app was last closed.
  rust.TextGridData? unsavedDraft;

  static const draftDelay = Duration(seconds: 2);
  Timer? _draftTimer;
  AnnotationDoc? _drafted;
  Future<void> _draftSave = Future.value();

  Future<void> open() async {
    try {
      final abs = await toAbsolutePath(recording.relativePath);
      _absolutePath = abs;
      final loadClock = Stopwatch()..start();
      final sound = await rust.Sound.load(path: abs);
      if (kDebugMode || kProfileMode) {
        debugPrint('perf: Sound.load ${loadClock.elapsedMilliseconds} ms');
      }
      if (_disposed) {
        sound.dispose();
        return;
      }
      _sound = sound;
      // First opening: keep the current defaults with the recording.
      if (recording.analysisSettingsJson == null) unawaited(_persistSettings());
      durationS = sound.durationS();
      if (durationS <= 0) durationS = 0.001;
      viewport = TimeViewport(0, durationS);
      playback.onFinished = _returnToCursor;
      await playback.load(
        abs,
        fallbackDuration: Duration(microseconds: (durationS * 1e6).round()),
      );
      await _loadAnnotation(abs);
      await _findDraft(abs);
      try {
        storedPitchEdits = await readPitchEdits(abs);
      } catch (e) {
        pitchEditsUnreadable = e;
      }
    } catch (e) {
      error = e;
    }
    _notify();
    if (_sound != null) loadTracks();
  }

  /// Computes the F0, intensity and formant tracks in parallel.
  Future<void> loadTracks() =>
      Future.wait([_loadF0(), _loadIntensity(), _loadFormants()]).then((_) {});

  Future<void> _runTrack<T>(
    AnalysisTrackKind kind,
    Future<T> Function() task,
    void Function(T) accept,
  ) async {
    final generation = (_trackGenerations[kind] ?? 0) + 1;
    _trackGenerations[kind] = generation;
    _loadingTracks.add(kind);
    _trackErrors.remove(kind);
    _notify();
    final clock = Stopwatch()..start();
    try {
      final result = await task();
      if (!_disposed && _trackGenerations[kind] == generation) accept(result);
    } catch (e) {
      if (!_disposed && _trackGenerations[kind] == generation) {
        _trackErrors[kind] = e;
      }
    }
    if (kDebugMode || kProfileMode) {
      debugPrint('perf: track ${clock.elapsedMilliseconds} ms');
    }
    if (_trackGenerations[kind] == generation) _loadingTracks.remove(kind);
    _notify();
  }

  Future<void> _loadF0() {
    final loader = _loader;
    if (loader == null) return Future.value();
    final requested = settings;
    f0Track = null;
    f0Candidates = null;
    f0EditedMask = null;
    pitchEditor = null;
    return _runTrack(AnalysisTrackKind.pitch, () => loader.pitch(requested), (
      c,
    ) {
      f0Candidates = c;
      final stored = storedPitchEdits;
      if (pitchEditsUnreadable != null) {
        // No editor: see [pitchEditsUnreadable].
      } else if (stored == null) {
        pitchEditor = _emptyPitchEditor(c);
      } else if (pe.pitchEditsMatch(
        stored,
        timeStepS: requested.trackTimeStepS,
        floorHz: requested.pitchFloorHz,
        ceilingHz: requested.pitchCeilingHz,
      )) {
        pitchEditor = pe.PitchEditor.fromData(c, stored);
      }
      _refreshF0();
    });
  }

  pe.PitchEditor _emptyPitchEditor(rust.F0CandidatesData c) => pe.PitchEditor(
    c,
    timeStepS: trackTimeStepS,
    floorHz: pitchFloorHz,
    ceilingHz: pitchCeilingHz,
  );

  void _refreshF0() {
    final c = f0Candidates;
    if (c == null) return;
    final ed = pitchEditor;
    f0Track = rust.F0TrackData(
      timesS: c.timesS,
      f0Hz: ed == null ? c.f0Hz : ed.corrected(),
    );
    f0EditedMask = ed == null || ed.isEmpty ? null : ed.editedMask();
  }

  // Manual pitch correction

  void togglePitchEditMode() {
    pitchEditMode = !pitchEditMode;
    _notify();
  }

  bool _pitchOp(bool Function(pe.PitchEditor ed) op) {
    if (_discardingPitchEdits) return false;
    final ed = pitchEditor;
    if (ed == null || !op(ed)) return false;
    _refreshF0();
    _persistPitchEdits(ed);
    _notify();
    return true;
  }

  void _persistPitchEdits(pe.PitchEditor ed) {
    final abs = _absolutePath;
    if (abs == null) return;
    final data = ed.isEmpty ? null : ed.toData();
    storedPitchEdits = data;
    _pitchSave = _pitchSave.then((_) async {
      try {
        await writePitchEdits(abs, data);
        pitchEditsError = null;
      } catch (e) {
        pitchEditsError = e;
      }
      _notify();
    });
  }

  /// Completes when every edit so far has been written.
  Future<void> get pitchEditsSaved => _pitchSave;

  Future<void> retryPitchEditsSave() async {
    if (_discardingPitchEdits) return;
    final ed = pitchEditor;
    if (ed != null) _persistPitchEdits(ed);
    await _pitchSave;
  }

  Future<void> restorePitchSettings() async {
    final stored = storedPitchEdits;
    if (stored == null) return;
    await applySettings(
      settings.copyWith(
        pitchFloorHz: stored.f0MinHz,
        pitchCeilingHz: stored.f0MaxHz,
        trackTimeStepS: stored.timeStepS,
      ),
    );
  }

  /// Tap at time [t] and height [frac] (0 = floor, 1 = ceiling): chooses the
  /// nearest candidate. False when none is within [tolFrac].
  bool pitchEditTap(double t, double frac, {double tolFrac = 0.04}) {
    final ed = pitchEditor;
    if (ed == null) return false;
    final i = ed.nearestFrame(t);
    if (i == null) return false;
    final span = pitchCeilingHz - pitchFloorHz;
    double? best;
    var bestD = tolFrac;
    for (final hz in ed.candidatesAt(i)) {
      final d = ((hz - pitchFloorHz) / span - frac).abs();
      if (d <= bestD) {
        bestD = d;
        best = hz;
      }
    }
    if (best == null) return false;
    final hz = best;
    _pitchOp((ed) => ed.chooseCandidate(i, hz));
    return true;
  }

  bool _selectionOp(bool Function(pe.PitchEditor ed, double t0, double t1) op) {
    final sel = selection;
    if (sel == null || sel.span <= 0) return false;
    return _pitchOp((ed) => op(ed, sel.t0, sel.t1));
  }

  bool pitchOctaveDown() => _selectionOp((ed, a, b) => ed.octave(a, b, 0.5));
  bool pitchOctaveUp() => _selectionOp((ed, a, b) => ed.octave(a, b, 2));
  bool pitchUnvoice() => _selectionOp((ed, a, b) => ed.unvoice(a, b));
  bool pitchVoice() => _selectionOp((ed, a, b) => ed.voice(a, b));
  bool pitchRevert() => _selectionOp((ed, a, b) => ed.revert(a, b));
  bool pitchUndo() => _pitchOp((ed) => ed.undo());
  bool pitchRedo() => _pitchOp((ed) => ed.redo());

  /// Deletes edits stored at other settings.
  Future<void> discardStoredPitchEdits() async {
    final abs = _absolutePath;
    if (abs == null || _discardingPitchEdits) return;
    _discardingPitchEdits = true;
    _notify();
    try {
      Object? deletionError;
      // On the same queue, after the pending writes.
      final deletion = _pitchSave.then((_) async {
        try {
          await writePitchEdits(abs, null);
        } catch (e) {
          deletionError = e;
          pitchEditsError = e;
          _notify();
        }
      });
      _pitchSave = deletion;
      await deletion;
      if (deletionError != null) return;
      storedPitchEdits = null;
      pitchEditsUnreadable = null;
      pitchEditsError = null;
      // Settings may have changed during the write.
      if (!_disposed) await _loadF0();
    } finally {
      _discardingPitchEdits = false;
      _notify();
    }
  }

  Future<void> _loadIntensity() {
    final loader = _loader;
    if (loader == null) return Future.value();
    final requested = settings;
    intensityTrack = null;
    return _runTrack(
      AnalysisTrackKind.intensity,
      () => loader.intensity(requested),
      (t) => intensityTrack = t,
    );
  }

  Future<void> _loadFormants() {
    final loader = _loader;
    if (loader == null) return Future.value();
    final requested = settings;
    formantTrack = null;
    return _runTrack(
      AnalysisTrackKind.formants,
      () => loader.formants(requested),
      (t) => formantTrack = t,
    );
  }

  /// Recomputes only what the change affects.
  Future<void> applySettings(AnalysisSettings next) async {
    next.validate();
    settingsReadError = null;
    final prev = settings;
    settings = next;
    final futures = <Future<void>>[];
    if (next.spectrogramDiffers(prev)) {
      spectrogramImage = null;
      _sgCache.clear();
      _refreshSpectrogram();
    }
    if (next.pitchDiffers(prev)) futures.add(_loadF0());
    if (next.intensityDiffers(prev)) futures.add(_loadIntensity());
    if (next.formantsDiffer(prev)) futures.add(_loadFormants());
    _notify();
    futures.add(_persistSettings());
    await Future.wait(futures);
  }

  /// Writes in order: a slow one must not replace newer settings.
  Future<void> _persistSettings() {
    final save = onSaveSettings;
    if (save == null) return Future.value();
    final json = settings.toJson();
    _settingsSave = _settingsSave.then((_) async {
      try {
        await save(recording.id, json);
        settingsSaveError = null;
      } catch (e) {
        settingsSaveError = e;
      }
      _notify();
    });
    return _settingsSave;
  }

  Future<void> retrySettingsSave() => _persistSettings();
  Future<void> get settingsSaved => _settingsSave;

  String? get absolutePath => _absolutePath;
  rust.Sound? get sound => _sound;

  // Viewport

  /// Shorter recordings are always shown whole.
  double _minSpan(double maxSpan) =>
      kMinViewportSpanS < maxSpan ? kMinViewportSpanS : maxSpan;

  void setViewport(double t0, double t1) {
    var span = (t1 - t0).clamp(_minSpan(durationS), durationS);
    var start = t0;
    if (start < 0) start = 0;
    if (start + span > durationS) start = durationS - span;
    if (start < 0) {
      start = 0;
      span = durationS;
    }
    final next = TimeViewport(start, start + span);
    if (next == viewport) return;
    viewport = next;
    _notify();
    _scheduleSettled();
  }

  void zoomAbout(double focalT, double factor) {
    final maxSpan = durationS <= 0 ? 1.0 : durationS;
    final span = (viewport.span * factor).clamp(_minSpan(maxSpan), maxSpan);
    final ratio = viewport.span == 0
        ? 0.5
        : (focalT - viewport.t0) / viewport.span;
    final t0 = focalT - span * ratio;
    setViewport(t0, t0 + span);
  }

  void panBy(double dt) => setViewport(viewport.t0 + dt, viewport.t1 + dt);

  void zoomToFit() => setViewport(0, durationS);

  /// Adds 5% of context on either side.
  void zoomToSelection() {
    final sel = selection;
    if (sel == null || sel.span <= 0) return;
    final pad = sel.span * 0.05;
    setViewport(sel.t0 - pad, sel.t1 + pad);
  }

  // Cursor and selection

  void setCursor(double t, {double? freqHz}) {
    cursorTimeS = t.clamp(0.0, durationS);
    cursorFreqHz = freqHz;
    playback.seek(_toDuration(cursorTimeS!));
    _notify();
  }

  /// The playhead while the sound plays, the cursor otherwise.
  double? get lineTimeS {
    final p = activePlayback;
    return p != null && p.playing.value
        ? p.position.value.inMicroseconds / 1e6
        : cursorTimeS;
  }

  void _returnToCursor() {
    activePlayback?.seek(_toDuration(cursorTimeS ?? 0));
    _notify();
  }

  double? cursorFreqHz;

  // Readout

  int? _nearestIndex(Float64List times, double t) {
    if (times.isEmpty) return null;
    final step = times.length > 1 ? times[1] - times[0] : 1.0;
    final i = ((t - times[0]) / step).round();
    if (i < 0 || i >= times.length) return null;
    return i;
  }

  /// Whether there is an F0 frame at [t], voiced or not.
  bool hasF0At(double t) =>
      f0Track != null && _nearestIndex(f0Track!.timesS, t) != null;

  /// F0 at the frame nearest [t]; null when unvoiced or not computed.
  double? f0At(double t) {
    final track = f0Track;
    if (track == null) return null;
    final i = _nearestIndex(track.timesS, t);
    if (i == null) return null;
    final f = track.f0Hz[i];
    return f > 0 ? f : null;
  }

  double? intensityAt(double t) {
    final track = intensityTrack;
    if (track == null) return null;
    final i = _nearestIndex(track.timesS, t);
    if (i == null) return null;
    final db = track.db[i];
    return db.isFinite && db > -250 ? db : null;
  }

  /// Formants at the frame nearest [t], F1 first; null where one is missing.
  List<double?> formantsAt(double t) {
    final track = formantTrack;
    if (track == null) return const [];
    final i = _nearestIndex(track.timesS, t);
    if (i == null) return const [];
    final n = track.maxFormants;
    return List.generate(n, (k) {
      final f = track.formantsHz[i * n + k];
      return f > 0 ? f : null;
    });
  }

  /// Formants of frames this far below the loudest are neither plotted nor
  /// read out. The exports keep them.
  static const formantDynamicRangeDb = 30.0;

  rust.IntensityTrackData? _loudestOf;
  double _loudestDb = double.negativeInfinity;

  bool tooQuietForFormants(double t) {
    final track = intensityTrack;
    if (track == null || track.timesS.length < 2) return false;
    if (!identical(track, _loudestOf)) {
      _loudestOf = track;
      _loudestDb = double.negativeInfinity;
      for (final db in track.db) {
        if (db.isFinite && db > _loudestDb) _loudestDb = db;
      }
    }
    final start = track.timesS[0];
    final step = track.timesS[1] - start;
    final i = ((t - start) / step).round().clamp(0, track.db.length - 1);
    return !(track.db[i] >= _loudestDb - formantDynamicRangeDb);
  }

  void setSelection(TimeSelection? s) {
    selection = s;
    _notify();
  }

  // Annotation

  /// Loads the TextGrid beside the WAV, if there is one.
  Future<void> _loadAnnotation(String absWav) async {
    annotationPath = p.setExtension(absWav, '.TextGrid');
    try {
      final file = await findSiblingTextGrid(absWav);
      if (file == null) return;
      final data = await rust.readTextGrid(path: file.path);
      annotation = AnnotationEditor(AnnotationDoc.fromTextGrid(data));
      activeTier = 0;
      annotationError = null;
    } catch (e) {
      annotationError = e;
    }
  }

  static String draftPath(String absWav) =>
      p.setExtension(absWav, '.draft.TextGrid');

  Future<void> _findDraft(String absWav) async {
    try {
      final file = File(draftPath(absWav));
      if (await file.exists()) {
        unsavedDraft = await rust.readTextGrid(path: file.path);
      }
    } catch (_) {
      // Unreadable; the next draft replaces it.
    }
  }

  void takeDraft() {
    final draft = unsavedDraft;
    if (draft == null) return;
    unsavedDraft = null;
    annotation = AnnotationEditor.unsaved(AnnotationDoc.fromTextGrid(draft));
    activeTier = 0;
    annotationHit = null;
    _notify();
  }

  /// Drops unsaved edits and their draft.
  Future<void> discardDraft() {
    _draftTimer?.cancel();
    unsavedDraft = null;
    _drafted = annotation?.doc;
    final abs = _absolutePath;
    if (abs == null) return Future.value();
    return _draftSave = _draftSave.then((_) async {
      try {
        await File(draftPath(abs)).delete();
      } on FileSystemException {
        // There was none.
      }
    });
  }

  /// Writes unsaved edits to the draft now.
  Future<void> saveDraft() {
    _draftTimer?.cancel();
    final abs = _absolutePath;
    final ed = annotation;
    if (abs == null || ed == null || !ed.dirty || identical(ed.doc, _drafted)) {
      return _draftSave;
    }
    final doc = _drafted = ed.doc;
    return _draftSave = _draftSave.then((_) async {
      try {
        await writeDraft(path: draftPath(abs), data: doc.toTextGrid());
      } catch (_) {
        // The next change tries again.
        _drafted = null;
      }
    });
  }

  /// Completes when the draft has been written or deleted.
  Future<void> get draftSettled => _draftSave;

  void _scheduleDraft() {
    final ed = annotation;
    if (_absolutePath == null || ed == null || unsavedDraft != null) return;
    if (identical(ed.doc, _drafted)) return;
    if (!ed.dirty) {
      // Undone: the draft would bring the changes back.
      if (_drafted != null) unawaited(discardDraft());
      return;
    }
    _draftTimer?.cancel();
    _draftTimer = Timer(draftDelay, saveDraft);
  }

  /// Waits for the pending writes, before the files are deleted.
  Future<void> settle() async {
    await _annotationSave;
    await _pitchSave;
    await _settingsSave;
    await discardDraft();
  }

  /// Copies [sourcePath] beside the WAV and loads it. Returns the error, or
  /// null. [acceptLonger] is asked when the TextGrid ends after the recording.
  Future<Object?> importTextGrid(
    String sourcePath, {
    Future<bool> Function(double endS)? acceptLonger,
  }) async {
    final target = annotationPath;
    if (target == null) return AnnotationProblem.recordingNotOpen;
    final rust.TextGridData data;
    try {
      data = await rust.readTextGrid(path: sourcePath);
    } catch (e) {
      if (kDebugMode) debugPrint('import of $sourcePath: $e');
      return AnnotationProblem.notATextGrid;
    }
    if (acceptLonger != null &&
        data.xmax > durationS + kSoundEdgeToleranceS &&
        !await acceptLonger(data.xmax)) {
      return AnnotationProblem.declined;
    }
    try {
      await writeAnnotation(path: target, data: data);
      annotation = AnnotationEditor(AnnotationDoc.fromTextGrid(data));
      activeTier = 0;
      annotationHit = null;
      annotationDrag = null;
      annotationError = null;
      unawaited(discardDraft());
      _notify();
      return null;
    } catch (e) {
      return e;
    }
  }

  /// Selected boundary or point, which Delete removes.
  AnnotationHit? annotationHit;

  /// Drag preview; [endAnnotationDrag] commits it as one undo step.
  AnnotationDrag? annotationDrag;

  /// Tap on tier [tier] at [t]: selects the boundary or point within [tolS],
  /// or else the interval, and moves the cursor and the playhead.
  void annotationTap(int tier, double t, {double tolS = 0}) {
    final doc = annotation?.doc;
    if (doc == null || tier < 0 || tier >= doc.tiers.length) return;
    activeTier = tier;
    annotationHit = null;
    cursorFreqHz = null;
    switch (doc.tiers[tier]) {
      case IntervalTierModel it:
        for (var j = 1; j < it.intervals.length; j++) {
          final b = it.intervals[j].xmin;
          if ((b - t).abs() <= tolS) {
            annotationHit = AnnotationHit(tier: tier, index: j, isPoint: false);
            cursorTimeS = b.clamp(0.0, durationS);
            _returnToCursor();
            return;
          }
        }
        final i = it.intervalIndexAt(t);
        if (i >= 0) {
          final iv = it.intervals[i];
          selection = TimeSelection(
            iv.xmin.clamp(0.0, durationS),
            iv.xmax.clamp(0.0, durationS),
          );
        }
        cursorTimeS = t.clamp(0.0, durationS);
      case PointTierModel pt:
        for (var j = 0; j < pt.points.length; j++) {
          if ((pt.points[j].time - t).abs() <= tolS) {
            final nearer =
                annotationHit == null ||
                (pt.points[j].time - t).abs() <
                    (pt.points[annotationHit!.index].time - t).abs();
            if (nearer) {
              annotationHit = AnnotationHit(
                tier: tier,
                index: j,
                isPoint: true,
              );
            }
          }
        }
        final hit = annotationHit;
        cursorTimeS = (hit != null ? pt.points[hit.index].time : t).clamp(
          0.0,
          durationS,
        );
    }
    _returnToCursor();
  }

  /// Removes the selected boundary or point.
  bool annotationDeleteHit() {
    final ed = annotation;
    final hit = annotationHit;
    if (ed == null || hit == null) return false;
    final ok = hit.isPoint
        ? ed.removePoint(hit.tier, hit.index)
        : ed.removeBoundary(hit.tier, hit.index);
    if (ok) {
      annotationHit = null;
      _notify();
    }
    return ok;
  }

  /// Inserts a boundary or an empty point at the cursor on the active tier.
  bool annotationInsertAtCursor() {
    final ed = annotation;
    final t = lineTimeS;
    if (ed == null || t == null) return false;
    if (activeTier < 0 || activeTier >= ed.doc.tiers.length) return false;
    final ok = switch (ed.doc.tiers[activeTier]) {
      IntervalTierModel() => ed.insertBoundary(activeTier, t),
      PointTierModel() => ed.addPoint(activeTier, t, ''),
    };
    if (ok) {
      annotationHit = _hitAt(ed.doc, activeTier, t);
      _notify();
    }
    return ok;
  }

  /// The mark just made at [t].
  AnnotationHit? _hitAt(AnnotationDoc doc, int tier, double t) {
    final (times, isPoint) = switch (doc.tiers[tier]) {
      IntervalTierModel(:final intervals) => (
        [for (final iv in intervals) iv.xmin],
        false,
      ),
      PointTierModel(:final points) => ([for (final q in points) q.time], true),
    };
    final i = times.indexWhere((x) => (x - t).abs() < 1e-9);
    return i < (isPoint ? 0 : 1)
        ? null
        : AnnotationHit(tier: tier, index: i, isPoint: isPoint);
  }

  bool annotationSetLabel(int tier, int index, bool isPoint, String text) {
    final ed = annotation;
    if (ed == null) return false;
    final ok = isPoint
        ? ed.setPointMark(tier, index, text)
        : ed.setIntervalText(tier, index, text);
    if (ok) _notify();
    return ok;
  }

  bool annotationUndo() {
    annotationDrag = null;
    final ok = annotation?.undo() ?? false;
    if (ok) {
      annotationHit = null;
      _notify();
    }
    return ok;
  }

  bool annotationRedo() {
    annotationDrag = null;
    final ok = annotation?.redo() ?? false;
    if (ok) {
      annotationHit = null;
      _notify();
    }
    return ok;
  }

  /// Starts a drag and selects the boundary or point.
  void startAnnotationDrag(int tier, int index, {required bool isPoint}) {
    final doc = annotation?.doc;
    if (doc == null || tier < 0 || tier >= doc.tiers.length) return;
    final double t;
    switch (doc.tiers[tier]) {
      case IntervalTierModel it:
        if (isPoint || index < 1 || index >= it.intervals.length) return;
        t = it.intervals[index].xmin;
      case PointTierModel pt:
        if (!isPoint || index < 0 || index >= pt.points.length) return;
        t = pt.points[index].time;
    }
    annotationDrag = AnnotationDrag(
      tier: tier,
      index: index,
      isPoint: isPoint,
      timeS: t,
    );
    annotationHit = AnnotationHit(tier: tier, index: index, isPoint: isPoint);
    activeTier = tier;
    _notify();
  }

  /// Moves the preview to [t], between its neighbors, and snaps it to marks on
  /// other tiers within [snapTolS].
  void updateAnnotationDrag(double t, {double snapTolS = 0}) {
    final doc = annotation?.doc;
    final drag = annotationDrag;
    if (doc == null || drag == null) return;
    if (snapTolS > 0) {
      double? best;
      for (final b in doc.boundaryTimes(excludeTier: drag.tier)) {
        if ((b - t).abs() <= snapTolS &&
            (best == null || (b - t).abs() < (best - t).abs())) {
          best = b;
        }
      }
      if (best != null) t = best;
    }
    const eps = AnnotationEditor.minIntervalS;
    switch (doc.tiers[drag.tier]) {
      case IntervalTierModel it:
        final left = it.intervals[drag.index - 1];
        final right = it.intervals[drag.index];
        t = t.clamp(left.xmin + eps, right.xmax - eps).toDouble();
      case PointTierModel pt:
        var lo = doc.xmin;
        var hi = doc.xmax;
        if (drag.index > 0) lo = pt.points[drag.index - 1].time + eps;
        if (drag.index < pt.points.length - 1) {
          hi = pt.points[drag.index + 1].time - eps;
        }
        if (lo > hi) return;
        t = t.clamp(lo, hi).toDouble();
    }
    annotationDrag = drag.at(t);
    _notify();
  }

  /// The save under way.
  Future<Object?>? _annotationSave;

  Future<Object?> saveAnnotation() => _annotationSave ??= _saveAnnotation()
      .whenComplete(() => _annotationSave = null);

  Future<Object?> _saveAnnotation() async {
    final ed = annotation;
    final path = annotationPath;
    if (ed == null || path == null) return AnnotationProblem.noTextGrid;
    final saved = ed.doc;
    try {
      await writeAnnotation(path: path, data: saved.toTextGrid());
      ed.markSaved(saved);
      annotationError = null;
      if (!ed.dirty) unawaited(discardDraft());
      _notify();
      return null;
    } catch (e) {
      return e;
    }
  }

  /// Writes a copy to [path]. The dirty flag stays.
  Future<Object?> exportAnnotation(String path) async {
    final ed = annotation;
    if (ed == null) return AnnotationProblem.noTextGrid;
    try {
      await rust.writeTextGrid(path: path, data: ed.doc.toTextGrid());
      return null;
    } catch (e) {
      return e;
    }
  }

  /// Starts an annotation with one empty interval tier, not saved yet.
  void newAnnotation({String tierName = 'phones'}) {
    if (durationS <= 0) return;
    annotation = AnnotationEditor.unsaved(
      AnnotationDoc.singleIntervalTier(
        xmin: 0,
        xmax: durationS,
        tierName: tierName,
      ),
    );
    activeTier = 0;
    annotationHit = null;
    annotationDrag = null;
    _notify();
  }

  /// Ends the drag; [commit] applies it as one undo step.
  void endAnnotationDrag({bool commit = true}) {
    final ed = annotation;
    final drag = annotationDrag;
    annotationDrag = null;
    if (ed == null || drag == null) return;
    if (commit) {
      if (drag.isPoint) {
        ed.movePoint(drag.tier, drag.index, drag.timeS);
      } else {
        ed.moveBoundary(drag.tier, drag.index, drag.timeS);
      }
    }
    _notify();
  }

  // Waveform envelope

  /// Called by the waveform view with its width in pixels.
  void requestEnvelope(int buckets) {
    if (buckets <= 0 || _sound == null) return;
    _requestedBuckets = buckets;
    if (envelope == null) {
      _refreshEnvelope(); // first paint: no debounce
    } else {
      _scheduleSettled();
    }
  }

  void _scheduleSettled() {
    _settleTimer?.cancel();
    _settleTimer = Timer(const Duration(milliseconds: 100), _onSettled);
  }

  void _onSettled() {
    if (_disposed) return;
    _refreshEnvelope();
    _refreshSpectrogram();
  }

  // Spectrogram

  /// Called by the spectrogram view with its width in pixels.
  void requestSpectrogram(int px) {
    if (px <= 0 || _sound == null) return;
    _sgWidthPx = px;
    if (spectrogramImage == null) {
      _refreshSpectrogram();
    } else {
      _scheduleSettled();
    }
  }

  /// The minimum step, doubled until it reaches [raw]: small zooms reuse
  /// cached images.
  double _quantizedStep(double raw) {
    var s = sgMinTimeStepS;
    while (s < raw) {
      s *= 2;
    }
    return s;
  }

  void _refreshSpectrogram() {
    final sound = _sound;
    if (sound == null || _sgWidthPx <= 0) return;
    final vp = viewport;
    final margin = vp.span / 2;
    final step = _quantizedStep(vp.span / _sgWidthPx);
    double snap(double v) => (v / step).round() * step;
    final req = SpectrogramRequest(
      t0: snap((vp.t0 - margin).clamp(0.0, durationS)),
      t1: snap((vp.t1 + margin).clamp(0.0, durationS)),
      timeStepS: step,
      settingsKey: Object.hash(
        sgWindowS,
        sgMaxFreqHz,
        sgPreEmphasisHz,
        sgDynamicRangeDb,
      ),
    );
    final cached = _sgCache.lookup(req);
    if (cached != null) {
      if (!identical(cached, spectrogramImage)) {
        spectrogramImage = cached;
        _notify();
      }
      return;
    }
    _sgCache.request(
      req,
      (r) async {
        final clock = Stopwatch()..start();
        final sg = await sound.spectrogramRange(
          t0S: r.t0,
          t1S: r.t1,
          windowS: sgWindowS,
          timeStepS: r.timeStepS,
          maxFreqHz: sgMaxFreqHz,
          preEmphasisHz: sgPreEmphasisHz,
        );
        final image = await buildSpectrogramImage(
          sg,
          dynamicRangeDb: sgDynamicRangeDb,
          maxFreqHz: sgMaxFreqHz,
        );
        if (kDebugMode || kProfileMode) {
          debugPrint(
            'perf: spectrogram ${(r.t1 - r.t0).toStringAsFixed(2)} s '
            '@${(r.timeStepS * 1000).toStringAsFixed(1)} ms step -> '
            '${clock.elapsedMilliseconds} ms',
          );
        }
        return image;
      },
      (image) {
        if (_disposed) return;
        spectrogramImage = image;
        _notify();
      },
    );
  }

  Future<void> _refreshEnvelope() async {
    final sound = _sound;
    if (sound == null || _requestedBuckets <= 0) return;
    final gen = ++_envelopeGeneration;
    final vp = viewport;
    try {
      final data = await sound.envelope(
        t0S: vp.t0,
        t1S: vp.t1,
        nBuckets: _requestedBuckets,
      );
      if (_disposed || gen != _envelopeGeneration) return;
      envelope = EnvelopeSlice(vp.t0, vp.t1, data);
      if (vp.t0 <= 0 && vp.t1 >= durationS) {
        var peak = 0.0;
        for (final v in data.min.followedBy(data.max)) {
          peak = math.max(peak, v.abs());
        }
        peakDbfs = 20 * math.log(peak) / math.ln10;
      }
      _notify();
    } catch (_) {
      // Disposed or transient failure; the next settle retries.
    }
  }

  // Playback

  Future<void> togglePlay() async {
    if (playback.playing.value) {
      await playback.pause();
      // The cursor stays where the sound stopped.
      cursorTimeS = playback.position.value.inMicroseconds / 1e6;
      cursorFreqHz = null;
      _notify();
    } else {
      final from = cursorTimeS;
      await playback.play(from: from == null ? null : _toDuration(from));
    }
  }

  /// Repeats the selection until paused.
  bool loopSelection = false;

  void toggleLoopSelection() {
    loopSelection = !loopSelection;
    _notify();
  }

  /// Plays the selection, over and over with [loopSelection].
  Future<void> playSelection() async {
    final sel = selection;
    if (sel == null || sel.span <= 0) return;
    await playback.play(
      from: _toDuration(sel.t0),
      until: _toDuration(sel.t1),
      loop: loopSelection,
    );
  }

  Duration _toDuration(double seconds) =>
      Duration(microseconds: (seconds * 1e6).round());

  void _notify() {
    if (_disposed) return;
    _scheduleDraft();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _settleTimer?.cancel();
    _draftTimer?.cancel();
    spectrogramImage = null;
    _sgCache.clear();
    _playback?.dispose();
    _sound?.dispose();
    _sound = null;
    super.dispose();
  }
}
