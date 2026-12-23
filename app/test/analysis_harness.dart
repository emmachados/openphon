import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/l10n/app_localizations.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/analysis/analysis_settings.dart';
import 'package:openphon/src/analysis/analysis_track_loader.dart';
import 'package:openphon/src/analysis/view_prefs.dart';
import 'package:openphon/src/audio/playback_service.dart';
import 'package:openphon/src/data/app_prefs.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/rust/api/core.dart' as rust;
import 'package:openphon/src/ui/analysis/analysis_view.dart';
import 'package:openphon/src/ui/analysis/spectrogram_view.dart';
import 'package:openphon/src/ui/analysis/transport_bar.dart';

// Fakes and builders for the tests of the analysis screen.

final testRecording = Recording(
  id: 1,
  name: 'Session: 1',
  relativePath: 'session.wav',
  createdAt: DateTime(2026),
  sampleRate: 16000,
  channels: 1,
);

class FakePlayback implements PlaybackService {
  @override
  final ValueNotifier<Duration> position = ValueNotifier(Duration.zero);
  @override
  final ValueNotifier<bool> playing = ValueNotifier(false);
  @override
  final ValueNotifier<double> rate = ValueNotifier(1.0);
  @override
  Duration duration = Duration.zero;

  @override
  VoidCallback? onFinished;

  final plays = <({Duration? from, Duration? until, bool loop})>[];
  final seeks = <Duration>[];
  int pauses = 0;

  @override
  Future<void> load(String absolutePath, {Duration? fallbackDuration}) async {}

  @override
  Future<void> setRate(double r) async => rate.value = r;

  @override
  Future<void> play({
    Duration? from,
    Duration? until,
    bool loop = false,
  }) async {
    plays.add((from: from, until: until, loop: loop));
    if (from != null) position.value = from;
    playing.value = true;
  }

  @override
  Future<void> pause() async {
    pauses++;
    playing.value = false;
  }

  @override
  Future<void> seek(Duration to) async {
    seeks.add(to);
    position.value = to;
  }

  @override
  Future<void> dispose() async {}
}

/// Loader with fixed results. [pitchGate] holds the pitch result back.
class FakeTrackLoader implements AnalysisTrackLoader {
  FakeTrackLoader({this.f0, this.intensityTrack, this.formantTrack});

  rust.F0CandidatesData? f0;
  rust.IntensityTrackData? intensityTrack;
  rust.FormantTrackData? formantTrack;
  Completer<void>? pitchGate;
  Object? pitchError;
  final pitchRequests = <AnalysisSettings>[];

  @override
  Future<rust.F0CandidatesData> pitch(AnalysisSettings settings) async {
    pitchRequests.add(settings);
    await pitchGate?.future;
    if (pitchError != null) throw pitchError!;
    return f0 ?? candidates(times: const [], f0: const []);
  }

  @override
  Future<rust.IntensityTrackData> intensity(AnalysisSettings settings) async =>
      intensityTrack ?? intensityData(const [], const []);

  @override
  Future<rust.FormantTrackData> formants(AnalysisSettings settings) async =>
      formantTrack ?? formantData(const [], const []);
}

class FakeSound implements rust.Sound {
  final voiceReports =
      <
        ({
          double t0S,
          double t1S,
          double f0MinHz,
          double f0MaxHz,
          rust.F0TrackData? f0,
        })
      >[];

  @override
  Future<rust.VoiceReportData> voiceReport({
    required double t0S,
    required double t1S,
    required double f0MinHz,
    required double f0MaxHz,
    rust.F0TrackData? f0,
  }) async {
    voiceReports.add((
      t0S: t0S,
      t1S: t1S,
      f0MinHz: f0MinHz,
      f0MaxHz: f0MaxHz,
      f0: f0,
    ));
    return rust.VoiceReportData(nPeriods: BigInt.zero);
  }

  final rangeExports = <({double t0S, double t1S, String path})>[];
  Object? exportError;

  @override
  Future<void> exportRangeWav({
    required double t0S,
    required double t1S,
    required String path,
  }) async {
    if (exportError != null) throw exportError!;
    rangeExports.add((t0S: t0S, t1S: t1S, path: path));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Opens with [openDurationS] of audio, at once or when [openGate] completes.
/// Records the requests for envelopes and spectrograms.
class TestController extends AnalysisController {
  TestController({
    this.openDurationS = 1.0,
    super.trackLoader,
    super.writeAnnotation = _noWrite,
    super.onSaveSettings,
    this.openGate,
    this.openError,
    this.fakeSound,
    this.wavPath,
  }) : super(
         testRecording,
         readPitchEdits: _noEdits,
         writePitchEdits: _noEditWrite,
         writeDraft: _noWrite,
       );

  final double openDurationS;
  final Completer<void>? openGate;
  final Object? openError;
  final FakeSound? fakeSound;

  /// WAV path given to exports; never opened.
  final String? wavPath;
  final fakePlayback = FakePlayback();
  final envelopeRequests = <int>[];
  final spectrogramRequests = <int>[];
  int discardRequests = 0;
  bool opened = false;
  bool disposed = false;

  @override
  PlaybackService get playback => fakePlayback;

  @override
  PlaybackService get activePlayback => fakePlayback;

  @override
  bool get isOpen => opened;

  @override
  rust.Sound? get sound => fakeSound;

  @override
  String? get absolutePath => wavPath;

  @override
  Future<void> open() async {
    await openGate?.future;
    if (disposed) return;
    if (openError != null) {
      error = openError;
      notifyListeners();
      return;
    }
    durationS = openDurationS;
    viewport = TimeViewport(0, durationS);
    annotationPath = 'session.TextGrid';
    fakePlayback.duration = Duration(
      microseconds: (openDurationS * 1e6).round(),
    );
    opened = true;
    notifyListeners();
    await loadTracks();
  }

  @override
  void requestEnvelope(int buckets) => envelopeRequests.add(buckets);

  @override
  void requestSpectrogram(int px) => spectrogramRequests.add(px);

  @override
  Future<void> discardStoredPitchEdits() async {
    discardRequests++;
    await super.discardStoredPitchEdits();
  }

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }
}

Future<rust.PitchEditsData?> _noEdits(String path) async => null;
Future<void> _noEditWrite(String path, rust.PitchEditsData? data) async {}
Future<void> _noWrite({
  required String path,
  required rust.TextGridData data,
}) async {}

/// App preferences held in memory.
class MemoryPrefs extends AppPrefs {
  @override
  Future<void> setViewPrefs(ViewPrefs next) async {
    if (next == viewPrefs) return;
    viewPrefs = next;
    notifyListeners();
  }
}

rust.F0CandidatesData candidates({
  required List<double> times,
  required List<double> f0,
  List<List<double>>? perFrame,
}) {
  final rows =
      perFrame ??
      [
        for (final hz in f0) hz > 0 ? [hz] : <double>[],
      ];
  final k = rows.fold<int>(1, (m, r) => r.length > m ? r.length : m);
  return rust.F0CandidatesData(
    timesS: Float64List.fromList(times),
    f0Hz: Float64List.fromList(f0),
    candidatesHz: Float64List.fromList([
      for (final r in rows) ...[...r, for (var j = r.length; j < k; j++) 0.0],
    ]),
    maxCandidates: k,
  );
}

rust.F0TrackData f0Data(List<double> times, List<double> f0) =>
    rust.F0TrackData(
      timesS: Float64List.fromList(times),
      f0Hz: Float64List.fromList(f0),
    );

rust.IntensityTrackData intensityData(List<double> times, List<double> db) =>
    rust.IntensityTrackData(
      timesS: Float64List.fromList(times),
      db: Float64List.fromList(db),
    );

rust.FormantTrackData formantData(
  List<double> times,
  List<List<double>> rows, {
  int? maxFormants,
}) {
  final n = maxFormants ?? (rows.isEmpty ? 5 : rows.first.length);
  return rust.FormantTrackData(
    timesS: Float64List.fromList(times),
    maxFormants: n,
    formantsHz: Float64List.fromList([for (final r in rows) ...r]),
    bandwidthsHz: Float64List(rows.length * n),
  );
}

/// Multiplied to avoid accumulated rounding.
List<double> frameTimes(int n, {double start = 0, double step = 0.01}) => [
  for (var i = 0; i < n; i++) start + i * step,
];

/// The glyphs of the test font are one em wide; [textScale] below 1 makes up
/// for it.
Widget localizedApp(Widget body, {ThemeData? theme, double textScale = 1}) =>
    MaterialApp(
      theme: theme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: textScale == 1
          ? null
          : (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
      home: Scaffold(body: body),
    );

/// Logical window size, at device pixel ratio 1.
void setWindowSize(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// The canvas calls of [painter] at [size].
List<Invocation> recordPaint(CustomPainter painter, Size size) {
  final canvas = TestRecordingCanvas();
  painter.paint(canvas, size);
  return [for (final r in canvas.invocations) r.invocation];
}

/// The painter of the only [CustomPaint] under [of].
CustomPainter painterUnder(WidgetTester tester, Finder of) => tester
    .widget<CustomPaint>(
      find.descendant(of: of, matching: find.byType(CustomPaint)),
    )
    .painter!;

/// The painter whose class is named [typeName] (for private painters).
CustomPainter painterNamed(WidgetTester tester, String typeName) => tester
    .widgetList<CustomPaint>(find.byType(CustomPaint))
    .map((w) => w.painter)
    .whereType<CustomPainter>()
    .singleWhere((p) => p.runtimeType.toString() == typeName);

Iterable<Invocation> callsNamed(List<Invocation> calls, Symbol name) =>
    calls.where((c) => c.memberName == name);

/// Colors compared as 8-bit ARGB, since [Paint] keeps them as float32.
Matcher sameColor(Color expected) =>
    isA<Color>().having((c) => c.toARGB32(), 'ARGB', expected.toARGB32());

/// Offsets compared with a tolerance.
Matcher offsetCloseTo(Offset expected, [double tol = 1e-6]) => isA<Offset>()
    .having((o) => o.dx, 'dx', closeTo(expected.dx, tol))
    .having((o) => o.dy, 'dy', closeTo(expected.dy, tol));

Matcher rectCloseTo(Rect expected, [double tol = 1e-6]) => isA<Rect>()
    .having((r) => r.left, 'left', closeTo(expected.left, tol))
    .having((r) => r.top, 'top', closeTo(expected.top, tol))
    .having((r) => r.right, 'right', closeTo(expected.right, tol))
    .having((r) => r.bottom, 'bottom', closeTo(expected.bottom, tol));

/// The [IconButton] carrying [tooltip].
IconButton iconButtonWithTooltip(WidgetTester tester, String tooltip) =>
    tester.widget<IconButton>(
      find.ancestor(
        of: find.byTooltip(tooltip),
        matching: find.byType(IconButton),
      ),
    );

/// Opens the group of tools with [name] on its tab.
Future<void> openTab(WidgetTester tester, String name) async {
  await tester.tap(
    find.descendant(
      of: find.byType(SegmentedButton<ToolTab>),
      matching: find.text(name),
    ),
  );
  await tester.pump();
}

bool isEnabled(WidgetTester tester, String tooltip) =>
    iconButtonWithTooltip(tester, tooltip).onPressed != null;

/// Pumps an [AnalysisView] around [c] and lets it open.
Future<void> pumpAnalysisView(
  WidgetTester tester,
  TestController c, {
  required AppDatabase db,
  AppPrefs? prefs,
  Size window = const Size(1200, 900),
  VoidCallback? onAnnotationSaved,
  double textScale = 1,
}) async {
  setWindowSize(tester, window);
  await tester.pumpWidget(
    localizedApp(
      textScale: textScale,
      AnalysisView(
        recording: testRecording,
        db: db,
        prefs: prefs ?? MemoryPrefs(),
        controllerFactory: (_) => c,
        onAnnotationSaved: onAnnotationSaved,
      ),
    ),
  );
  await tester.pump();
}

/// Geometry of the plots: waveform of 110 px, divider of 1 px, spectrogram with
/// a frequency gutter of 44 px and a time axis of 20 px.
class ViewportGeometry {
  ViewportGeometry(this.area);

  factory ViewportGeometry.of(WidgetTester tester) {
    final s = tester.getRect(find.byType(SpectrogramView));
    return ViewportGeometry(
      Rect.fromLTRB(s.left, s.top - kSpectrogramTop, s.right, s.bottom),
    );
  }

  final Rect area;

  double get plotWidth => area.width - kFreqAxisWidth;
  double get plotHeight => area.height - kSpectrogramTop - kTimeAxisHeight;

  double x(double t, TimeViewport vp) =>
      area.left + kFreqAxisWidth + (t - vp.t0) / vp.span * plotWidth;

  /// Screen y of a height fraction of the spectrogram (0 = bottom).
  double y(double frac) => area.top + kSpectrogramTop + (1 - frac) * plotHeight;

  Offset at(double t, TimeViewport vp, {double frac = 0.5}) =>
      Offset(x(t, vp), y(frac));

  /// Seconds covered by [px] screen pixels.
  double seconds(double px, TimeViewport vp) => px / plotWidth * vp.span;
}
