import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart' show MethodCall;
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/analysis/analysis_settings.dart';
import 'package:openphon/src/analysis/analysis_track_loader.dart';
import 'package:openphon/src/annotation/annotation_editor.dart';
import 'package:openphon/src/annotation/annotation_model.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/rust/api/core.dart' as rust;
import 'package:openphon/src/rust/frb_generated.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'support/fake_audioplayers.dart';
import 'support/fake_rust.dart';

class _Directories extends PathProviderPlatform {
  _Directories(this.path);
  final String path;
  @override
  Future<String> getApplicationSupportPath() async => path;
}

/// Counts the requests for each track.
class _CountingLoader implements AnalysisTrackLoader {
  final requests = <String>[];

  @override
  Future<rust.F0CandidatesData> pitch(AnalysisSettings s) async {
    requests.add('pitch');
    return _candidates();
  }

  @override
  Future<rust.IntensityTrackData> intensity(AnalysisSettings s) async {
    requests.add('intensity');
    return rust.IntensityTrackData(
      timesS: Float64List.fromList([0.005]),
      db: Float64List.fromList([60]),
    );
  }

  @override
  Future<rust.FormantTrackData> formants(AnalysisSettings s) async {
    requests.add('formants');
    return rust.FormantTrackData(
      timesS: Float64List.fromList([0.005]),
      maxFormants: 3,
      formantsHz: Float64List.fromList([500, 1500, 2500]),
      bandwidthsHz: Float64List(3),
    );
  }
}

/// Four frames of 10 ms from 5 ms: 200, 200, 200 Hz and unvoiced. Candidates,
/// cheapest first: [200, 100], [200, 100], [200, 400], [150, none].
rust.F0CandidatesData _candidates() => rust.F0CandidatesData(
  timesS: Float64List.fromList([0.005, 0.015, 0.025, 0.035]),
  f0Hz: Float64List.fromList([200, 200, 200, 0]),
  candidatesHz: Float64List.fromList([200, 100, 200, 100, 200, 400, 150, 0]),
  maxCandidates: 2,
);

Recording _recording({String? settings}) => Recording(
  id: 7,
  name: 'take',
  relativePath: p.join('recordings', 'take.wav'),
  createdAt: DateTime(2026),
  sampleRate: 16000,
  channels: 1,
  analysisSettingsJson: settings,
);

rust.TextGridData _pointGrid() => rust.TextGridData(
  xmin: 0,
  xmax: 1,
  tiers: [
    rust.TextGridTierData(
      isPoint: true,
      name: 'tones',
      xmin: 0,
      xmax: 1,
      xmins: Float64List.fromList([0.2, 0.5, 0.8]),
      xmaxs: Float64List(0),
      texts: ['H', 'L', 'H'],
    ),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeRustApi bridge;
  late FakeAudioplayers audio;
  late Directory dir;
  late PathProviderPlatform previous;
  late FakeSound sound;

  String libraryPath(String rel) => p.join(dir.path, rel);
  final wavPath = p.join('recordings', 'take.wav');

  setUpAll(() => bridge = installFakeRust());
  tearDownAll(RustLib.dispose);

  setUp(() async {
    bridge.reset();
    audio = FakeAudioplayers()..install();
    audio.durationMs = null;
    dir = await Directory.systemTemp.createTemp('openphon_controller_');
    await Directory(libraryPath('recordings')).create();
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Directories(dir.path);
    sound = FakeSound(duration: 2.5);
    bridge.loadSound = (_) => sound;
  });

  tearDown(() async {
    PathProviderPlatform.instance = previous;
    audio.uninstall();
    await dir.delete(recursive: true);
  });

  AnalysisController controller({
    Recording? recording,
    AnalysisTrackLoader? loader,
    Future<void> Function(int, String)? onSave,
    Future<rust.PitchEditsData?> Function(String)? readEdits,
    Future<void> Function(String, rust.PitchEditsData?)? writeEdits,
    Future<void> Function({
      required String path,
      required rust.TextGridData data,
    })?
    writeGrid,
    AnalysisSettings? defaults,
  }) {
    final c = AnalysisController(
      recording ?? _recording(),
      trackLoader: loader,
      onSaveSettings: onSave,
      readPitchEdits: readEdits ?? (_) async => null,
      writePitchEdits: writeEdits ?? (_, _) async {},
      writeAnnotation: writeGrid ?? ({required path, required data}) async {},
      defaultSettings: defaults,
    );
    addTearDown(c.dispose);
    return c;
  }

  group('opening', () {
    test('a recording opens with all its tracks', () async {
      final c = controller();
      var notified = 0;
      c.addListener(() => notified++);
      await c.open();
      await pumpEventQueue();
      expect(bridge.calls, contains('Sound.load ${libraryPath(wavPath)}'));
      expect(c.isOpen, isTrue);
      expect(c.sound, same(sound));
      expect(c.absolutePath, libraryPath(wavPath));
      expect(c.durationS, 2.5);
      expect(c.viewport, const TimeViewport(0, 2.5));
      expect(c.error, isNull);
      expect(sound.requests, [
        'pitch 0.01 75.0 600.0',
        'intensity 0.01 100.0',
        'formants 0.01 5 5500.0 null',
      ]);
      expect(c.f0Track!.f0Hz, sound.candidates.f0Hz);
      expect(c.intensityTrack, isNotNull);
      expect(c.formantTrack, isNotNull);
      expect(c.tracksLoading, isFalse);
      expect(c.measurementsReady, isTrue);
      expect(c.playback.duration, const Duration(milliseconds: 2500));
      expect(
        (audio.callsOf('setSourceUrl').single.arguments as Map)['url'],
        libraryPath(wavPath),
      );
      expect(notified, greaterThan(0));
    });

    test(
      'first open stores the effective defaults for the recording',
      () async {
        final saved = <(int, String)>[];
        final c = controller(
          defaults: const AnalysisSettings(pitchFloorHz: 60),
          onSave: (id, json) async => saved.add((id, json)),
        );
        await c.open();
        await c.settingsSaved;
        expect(saved, hasLength(1));
        expect(saved.single.$1, 7);
        expect(
          AnalysisSettings.fromJson(saved.single.$2),
          const AnalysisSettings(pitchFloorHz: 60),
        );
      },
    );

    test('a recording with stored settings is not rewritten on open', () async {
      final saved = <String>[];
      final stored = const AnalysisSettings(pitchCeilingHz: 400).toJson();
      final c = controller(
        recording: _recording(settings: stored),
        defaults: const AnalysisSettings(pitchFloorHz: 60),
        onSave: (_, json) async => saved.add(json),
      );
      await c.open();
      await c.settingsSaved;
      expect(saved, isEmpty);
      expect(c.settings.pitchCeilingHz, 400);
      expect(c.settings.pitchFloorHz, 75);
    });

    test('an empty sound gets a 1 ms duration', () async {
      sound.duration = 0;
      final c = controller(loader: _CountingLoader());
      await c.open();
      expect(c.durationS, 0.001);
      expect(c.viewport, const TimeViewport(0, 0.001));
    });

    test('no track is started for an unreadable sound', () async {
      bridge.loadSound = (_) => throw const FormatException('not a WAV');
      final loader = _CountingLoader();
      final c = controller(loader: loader);
      var notified = 0;
      c.addListener(() => notified++);
      await c.open();
      await pumpEventQueue();
      expect(c.error, isA<FormatException>());
      expect(c.isOpen, isFalse);
      expect(loader.requests, isEmpty);
      expect(notified, 1);
    });

    test('a sound that arrives after dispose is released', () async {
      final pending = Completer<rust.Sound>();
      bridge.loadSound = (_) => pending.future;
      final c = AnalysisController(_recording());
      final opening = c.open();
      await pumpEventQueue();
      c.dispose();
      pending.complete(sound);
      await opening;
      expect(sound.disposed, isTrue);
      expect(c.isOpen, isFalse);
    });

    test('the sibling TextGrid is loaded on open', () async {
      await File(libraryPath('recordings/take.TextGrid')).writeAsString('g');
      bridge.readTextGrid = (_) => textGrid(['phones', 'words']);
      final c = controller(loader: _CountingLoader());
      await c.open();
      expect(
        bridge.calls,
        contains('readTextGrid ${libraryPath('recordings/take.TextGrid')}'),
      );
      expect(c.annotation!.doc.tiers.map((t) => t.name), ['phones', 'words']);
      expect(c.annotation!.dirty, isFalse);
      expect(c.activeTier, 0);
      expect(c.annotationError, isNull);
    });

    test(
      'an unreadable TextGrid is reported but the recording opens',
      () async {
        await File(
          libraryPath('recordings/take.TextGrid'),
        ).writeAsString('bad');
        bridge.readTextGrid = (_) => throw const FormatException('bad grid');
        final loader = _CountingLoader();
        final c = controller(loader: loader);
        await c.open();
        await pumpEventQueue();
        expect(c.annotationError, isA<FormatException>());
        expect(c.annotation, isNull);
        expect(c.error, isNull);
        expect(c.isOpen, isTrue);
        expect(
          loader.requests,
          containsAll(['pitch', 'intensity', 'formants']),
        );
      },
    );

    test('without a TextGrid the sibling path is the save target', () async {
      final c = controller(loader: _CountingLoader());
      await c.open();
      expect(c.annotation, isNull);
      expect(c.annotationPath, libraryPath('recordings/take.TextGrid'));
      expect(bridge.calls.where((c) => c.startsWith('readTextGrid')), isEmpty);
    });

    test('stored pitch edits are applied on open', () async {
      final c = controller(
        loader: _CountingLoader(),
        readEdits: (path) async {
          expect(path, libraryPath(wavPath));
          return rust.PitchEditsData(
            timeStepS: 0.01,
            f0MinHz: 75,
            f0MaxHz: 600,
            timesS: Float64List.fromList([0.015]),
            f0Hz: Float64List.fromList([100]),
          );
        },
      );
      await c.open();
      await pumpEventQueue();
      expect(c.f0Track!.f0Hz, [200, 100, 200, 0]);
      expect(c.f0EditedMask, [false, true, false, false]);
      expect(c.pitchReady, isTrue);
    });

    test('unreadable pitch edits block editing', () async {
      final writes = <rust.PitchEditsData?>[];
      final c = controller(
        loader: _CountingLoader(),
        readEdits: (_) async => throw const FormatException('bad csv'),
        writeEdits: (_, data) async => writes.add(data),
      );
      await c.open();
      await pumpEventQueue();
      expect(c.pitchEditsUnreadable, isA<FormatException>());
      expect(c.pitchEditor, isNull);
      expect(c.pitchReady, isFalse);
      expect(c.measurementsReady, isFalse);
      c.setSelection(const TimeSelection(0, 0.04));
      expect(c.pitchUnvoice(), isFalse);
      await c.pitchEditsSaved;
      expect(writes, isEmpty);
      await c.discardStoredPitchEdits();
      expect(writes, [null]);
      expect(c.pitchEditsUnreadable, isNull);
      expect(c.pitchEditor, isNotNull);
      expect(c.pitchReady, isTrue);
    });
  });

  group('settings changes', () {
    Future<(AnalysisController, _CountingLoader)> loaded() async {
      final loader = _CountingLoader();
      final c = controller(loader: loader);
      await c.loadTracks();
      loader.requests.clear();
      return (c, loader);
    }

    test('only the tracks a change affects are recomputed', () async {
      final (c, loader) = await loaded();
      await c.applySettings(c.settings.copyWith(dynamicRangeDb: 50));
      expect(loader.requests, isEmpty);
      await c.applySettings(c.settings.copyWith(intensityMinPitchHz: 80));
      expect(loader.requests, ['intensity']);
      loader.requests.clear();
      await c.applySettings(c.settings.copyWith(formantCeilingHz: 5000));
      expect(loader.requests, ['formants']);
      loader.requests.clear();
      await c.applySettings(c.settings.copyWith(maxFormants: 4));
      expect(loader.requests, ['formants']);
      loader.requests.clear();
      await c.applySettings(c.settings.copyWith(formantBandwidthFilter: true));
      expect(loader.requests, ['formants']);
      loader.requests.clear();
      await c.applySettings(c.settings.copyWith(pitchCeilingHz: 500));
      expect(loader.requests, ['pitch']);
      loader.requests.clear();
      await c.applySettings(c.settings.copyWith(trackTimeStepS: 0.005));
      expect(loader.requests..sort(), ['formants', 'intensity', 'pitch']);
      expect(c.measurementsReady, isTrue);
    });

    test(
      'identical settings recompute nothing but are still persisted',
      () async {
        final saved = <String>[];
        final loader = _CountingLoader();
        final c = controller(
          loader: loader,
          onSave: (_, json) async => saved.add(json),
        );
        await c.loadTracks();
        loader.requests.clear();
        await c.applySettings(c.settings);
        expect(loader.requests, isEmpty);
        expect(saved, [const AnalysisSettings().toJson()]);
      },
    );

    test('derived getters follow the current settings', () async {
      final (c, _) = await loaded();
      await c.applySettings(
        const AnalysisSettings(
          spectrogramWindowS: 0.01,
          spectrogramMaxFreqHz: 8000,
          spectrogramPreEmphasisHz: 50,
          dynamicRangeDb: 60,
          spectrogramMinTimeStepS: 0.004,
          maxFormants: 4,
          formantCeilingHz: 5000,
          intensityMinPitchHz: 90,
        ),
      );
      expect(c.sgWindowS, 0.01);
      expect(c.sgMaxFreqHz, 8000);
      expect(c.sgPreEmphasisHz, 50);
      expect(c.sgDynamicRangeDb, 60);
      expect(c.sgMinTimeStepS, 0.004);
      expect(c.maxFormants, 4);
      expect(c.formantCeilingHz, 5000);
      expect(c.intensityMinPitchHz, 90);
    });

    test('without a sound or loader nothing is requested', () async {
      final c = controller();
      await c.loadTracks();
      await c.applySettings(c.settings.copyWith(trackTimeStepS: 0.005));
      expect(c.f0Track, isNull);
      expect(c.tracksLoading, isFalse);
    });
  });

  group('viewport, cursor and selection', () {
    AnalysisController sized(double duration) {
      final c = controller();
      c.durationS = duration;
      c.viewport = TimeViewport(0, duration);
      return c;
    }

    test('the viewport stays inside the recording and above 20 ms', () {
      final c = sized(2);
      var notified = 0;
      c.addListener(() => notified++);
      c.setViewport(-0.5, 0.5);
      expect(c.viewport, const TimeViewport(0, 1));
      c.setViewport(1.5, 2.5);
      expect(c.viewport, const TimeViewport(1, 2));
      c.setViewport(1, 1.001);
      expect(c.viewport.span, closeTo(kMinViewportSpanS, 1e-12));
      c.setViewport(-1, 5);
      expect(c.viewport, const TimeViewport(0, 2));
      expect(notified, 4);
      c.setViewport(0, 2);
      expect(notified, 4, reason: 'unchanged viewport does not notify');
    });

    test('zoom keeps the focal time at the same screen position', () {
      final c = sized(2);
      c.zoomAbout(0.5, 0.5);
      expect(c.viewport.t0, closeTo(0.25, 1e-12));
      expect(c.viewport.t1, closeTo(1.25, 1e-12));
      c.zoomAbout(0.5, 100);
      expect(c.viewport, const TimeViewport(0, 2));
    });

    test('pan moves and stops at the ends', () {
      final c = sized(2);
      c.setViewport(0.5, 1);
      c.panBy(0.25);
      expect(c.viewport.t0, closeTo(0.75, 1e-12));
      expect(c.viewport.t1, closeTo(1.25, 1e-12));
      c.panBy(5);
      expect(c.viewport.t1, closeTo(2, 1e-12));
      expect(c.viewport.span, closeTo(0.5, 1e-12));
    });

    test('zoom to fit and zoom to selection with 5 % context', () {
      final c = sized(2);
      c.setViewport(0.5, 1);
      c.zoomToFit();
      expect(c.viewport, const TimeViewport(0, 2));
      c.zoomToSelection();
      expect(c.viewport, const TimeViewport(0, 2));
      c.setSelection(const TimeSelection(1.4, 1.0));
      c.zoomToSelection();
      expect(c.viewport.t0, closeTo(0.98, 1e-12));
      expect(c.viewport.t1, closeTo(1.42, 1e-12));
    });

    test('a recording below the minimum span can be zoomed', () {
      final c = sized(0.01);
      c.zoomToFit();
      expect(c.viewport, const TimeViewport(0, 0.01));
      c.zoomAbout(0.005, 0.5);
      expect(c.viewport, const TimeViewport(0, 0.01));
      c.panBy(0.001);
      expect(c.viewport, const TimeViewport(0, 0.01));
    });

    test('selections are ordered and replace each other', () {
      final c = sized(2);
      var notified = 0;
      c.addListener(() => notified++);
      c.setSelection(const TimeSelection(1.4, 1.0));
      expect(c.selection!.t0, 1.0);
      expect(c.selection!.t1, 1.4);
      expect(c.selection!.span, closeTo(0.4, 1e-12));
      c.setSelection(null);
      expect(c.selection, isNull);
      expect(notified, 2);
    });

    test('viewport values compare by their ends', () {
      const a = TimeViewport(0.5, 1.5);
      expect(a, const TimeViewport(0.5, 1.5));
      expect(a.hashCode, const TimeViewport(0.5, 1.5).hashCode);
      expect(a.span, 1);
      expect(a.contains(0.5), isTrue);
      expect(a.contains(1.5), isTrue);
      expect(a.contains(1.6), isFalse);
      expect(a == const TimeViewport(0.5, 1.6), isFalse);
    });
  });

  group('readout', () {
    late AnalysisController c;

    setUp(() {
      c = controller();
      c.f0Track = rust.F0TrackData(
        timesS: Float64List.fromList([0.005, 0.015, 0.025]),
        f0Hz: Float64List.fromList([200, 210, 0]),
      );
      c.intensityTrack = rust.IntensityTrackData(
        timesS: Float64List.fromList([0.005, 0.015, 0.025]),
        db: Float64List.fromList([60, double.negativeInfinity, -300]),
      );
      c.formantTrack = rust.FormantTrackData(
        timesS: Float64List.fromList([0.005, 0.015]),
        maxFormants: 3,
        formantsHz: Float64List.fromList([500, 1500, 2500, 0, 1400, 0]),
        bandwidthsHz: Float64List(6),
      );
    });

    test('F0 is read at the nearest frame', () {
      expect(c.f0At(0.004), 200);
      expect(c.f0At(0.0149), 210);
      expect(c.f0At(0.021), null);
      expect(c.f0At(0.041), null);
      expect(c.f0At(-0.02), null);
    });

    test('intensity below the silence floor or infinite reads as missing', () {
      expect(c.intensityAt(0.005), 60);
      expect(c.intensityAt(0.015), null);
      expect(c.intensityAt(0.025), null);
      expect(c.intensityAt(1), null);
    });

    test('formant slots keep their positions when one is missing', () {
      expect(c.formantsAt(0.005), [500, 1500, 2500]);
      expect(c.formantsAt(0.016), [null, 1400, null]);
      expect(c.formantsAt(0.5), isEmpty);
    });

    test('nothing is read before the tracks exist', () {
      final empty = controller();
      expect(empty.f0At(0.01), isNull);
      expect(empty.intensityAt(0.01), isNull);
      expect(empty.formantsAt(0.01), isEmpty);
      empty.f0Track = rust.F0TrackData(
        timesS: Float64List(0),
        f0Hz: Float64List(0),
      );
      expect(empty.f0At(0), isNull);
    });
  });

  group('pitch correction', () {
    late List<rust.PitchEditsData?> writes;
    late AnalysisController c;
    var failWrites = false;

    setUp(() async {
      writes = [];
      failWrites = false;
      c = controller(
        loader: _CountingLoader(),
        writeEdits: (path, data) async {
          expect(path, libraryPath(wavPath));
          if (failWrites) throw const FileSystemException('read-only');
          writes.add(data);
        },
      );
      await c.open();
      await pumpEventQueue();
      expect(c.pitchReady, isTrue);
    });

    List<double> f0() => c.f0Track!.f0Hz.toList();

    test(
      'selection operations apply, persist and undo as single steps',
      () async {
        c.setSelection(const TimeSelection(0, 0.02));
        expect(c.pitchOctaveDown(), isTrue);
        expect(f0(), [100, 100, 200, 0]);
        expect(c.f0EditedMask, [true, true, false, false]);
        await c.pitchEditsSaved;
        expect(writes.last!.timesS, [0.005, 0.015]);
        expect(writes.last!.f0Hz, [100, 100]);
        expect(writes.last!.f0MinHz, 75);
        expect(writes.last!.f0MaxHz, 600);
        expect(writes.last!.timeStepS, 0.01);

        expect(c.pitchUndo(), isTrue);
        expect(f0(), [200, 200, 200, 0]);
        expect(c.f0EditedMask, isNull);
        await c.pitchEditsSaved;
        expect(writes.last, isNull, reason: 'no edits removes the sidecar');

        expect(c.pitchRedo(), isTrue);
        expect(f0(), [100, 100, 200, 0]);

        c.setSelection(const TimeSelection(0.02, 0.03));
        expect(c.pitchOctaveUp(), isTrue);
        expect(f0(), [100, 100, 400, 0]);

        c.setSelection(const TimeSelection(0, 0.02));
        expect(c.pitchUnvoice(), isTrue);
        expect(f0(), [0, 0, 400, 0]);

        c.setSelection(const TimeSelection(0.03, 0.04));
        expect(c.pitchVoice(), isTrue);
        expect(f0(), [0, 0, 400, 150]);

        c.setSelection(const TimeSelection(0, 0.04));
        expect(c.pitchRevert(), isTrue);
        expect(f0(), [200, 200, 200, 0]);
        await c.pitchEditsSaved;
        expect(writes.last, isNull);
        expect(c.pitchUndo(), isTrue);
        expect(f0(), [0, 0, 400, 150]);
      },
    );

    test('operations need a selection with a span', () {
      expect(c.pitchUnvoice(), isFalse);
      c.setSelection(const TimeSelection(0.01, 0.01));
      expect(c.pitchUnvoice(), isFalse);
      expect(c.pitchUndo(), isFalse);
      expect(c.pitchRedo(), isFalse);
    });

    test('a tap picks the candidate nearest the tapped height', () async {
      // 100 Hz is at (100 - 75) / (600 - 75) = 0.0476 of the pitch range.
      expect(c.pitchEditTap(0.015, 0.05), isTrue);
      expect(f0(), [200, 100, 200, 0]);
      expect(c.pitchEditTap(0.015, 0.5), isFalse);
      expect(c.pitchEditTap(0.5, 0.05), isFalse, reason: 'no frame there');
      await c.pitchEditsSaved;
      expect(writes.single!.f0Hz, [100]);
    });

    test('edit mode toggles and notifies', () {
      var notified = 0;
      c.addListener(() => notified++);
      c.togglePitchEditMode();
      expect(c.pitchEditMode, isTrue);
      c.togglePitchEditMode();
      expect(c.pitchEditMode, isFalse);
      expect(notified, 2);
    });

    test('a failed save stays visible and can be retried', () async {
      failWrites = true;
      c.setSelection(const TimeSelection(0, 0.02));
      expect(c.pitchUnvoice(), isTrue);
      await c.pitchEditsSaved;
      expect(c.pitchEditsError, isA<FileSystemException>());
      expect(c.measurementsReady, isFalse);
      failWrites = false;
      await c.retryPitchEditsSave();
      expect(c.pitchEditsError, isNull);
      expect(writes.single!.f0Hz, [0, 0]);
      expect(c.measurementsReady, isTrue);
    });

    test('changing the pitch range hides edits until it is restored', () async {
      c.setSelection(const TimeSelection(0, 0.02));
      expect(c.pitchOctaveDown(), isTrue);
      await c.pitchEditsSaved;
      await c.applySettings(c.settings.copyWith(pitchFloorHz: 90));
      expect(c.pitchEditsMismatch, isTrue);
      expect(f0(), [200, 200, 200, 0]);
      expect(c.pitchOctaveDown(), isFalse);
      await c.restorePitchSettings();
      expect(c.settings.pitchFloorHz, 75);
      expect(c.pitchEditsMismatch, isFalse);
      expect(f0(), [100, 100, 200, 0]);
    });

    test('restoring settings without stored edits changes nothing', () async {
      final before = c.settings;
      await c.restorePitchSettings();
      expect(c.settings, before);
    });
  });

  group('annotation files', () {
    late List<(String, rust.TextGridData)> gridWrites;
    late AnalysisController c;
    var failWrite = false;

    setUp(() async {
      gridWrites = [];
      failWrite = false;
      c = controller(
        loader: _CountingLoader(),
        writeGrid: ({required path, required data}) async {
          if (failWrite) throw const FileSystemException('disk full');
          gridWrites.add((path, data));
        },
      );
    });

    test('import is refused before the recording is open', () async {
      expect(
        await c.importTextGrid('/x.TextGrid'),
        AnnotationProblem.recordingNotOpen,
      );
      expect(gridWrites, isEmpty);
    });

    test('an imported TextGrid is copied beside the WAV', () async {
      await c.open();
      bridge.readTextGrid = (path) {
        expect(path, '/picked/source.TextGrid');
        return textGrid(['words']);
      };
      expect(await c.importTextGrid('/picked/source.TextGrid'), isNull);
      expect(gridWrites.single.$1, libraryPath('recordings/take.TextGrid'));
      expect(gridWrites.single.$2.tiers.single.name, 'words');
      expect(c.annotation!.doc.tiers.single.name, 'words');
      expect(c.annotation!.dirty, isFalse);
    });

    test('an invalid TextGrid keeps the current one', () async {
      await c.open();
      c.newAnnotation();
      final current = c.annotation;
      bridge.readTextGrid = (_) => throw const FormatException('not a grid');
      final error = await c.importTextGrid('/picked/bad.TextGrid');
      expect(error, AnnotationProblem.notATextGrid);
      expect(gridWrites, isEmpty);
      expect(c.annotation, same(current));
    });

    test('a new TextGrid spans the recording and starts unsaved', () async {
      c.newAnnotation();
      expect(c.annotation, isNull, reason: 'no duration before open');
      await c.open();
      c.newAnnotation(tierName: 'words');
      final tier = c.annotation!.doc.tiers.single as IntervalTierModel;
      expect(tier.name, 'words');
      expect(tier.intervals.single.xmin, 0);
      expect(tier.intervals.single.xmax, 2.5);
      expect(c.annotation!.dirty, isTrue);
    });

    test('save writes the sibling file and clears the dirty flag', () async {
      expect(await c.saveAnnotation(), AnnotationProblem.noTextGrid);
      await c.open();
      c.newAnnotation();
      expect(await c.saveAnnotation(), isNull);
      expect(gridWrites.single.$1, libraryPath('recordings/take.TextGrid'));
      expect(c.annotation!.dirty, isFalse);
    });

    test('a failed save reports and stays dirty', () async {
      await c.open();
      c.newAnnotation();
      failWrite = true;
      expect('${await c.saveAnnotation()}', contains('disk full'));
      expect(c.annotation!.dirty, isTrue);
    });

    test('simultaneous saves share one write', () async {
      await c.open();
      c.newAnnotation();
      final a = c.saveAnnotation();
      final b = c.saveAnnotation();
      expect(await a, isNull);
      expect(await b, isNull);
      expect(gridWrites, hasLength(1));
    });

    test(
      'export writes elsewhere and leaves the sibling file unsaved',
      () async {
        expect(
          await c.exportAnnotation('/out.TextGrid'),
          AnnotationProblem.noTextGrid,
        );
        await c.open();
        c.newAnnotation();
        final exported = <String>[];
        bridge.writeTextGrid = (path, data) => exported.add(path);
        expect(await c.exportAnnotation('/out/take.TextGrid'), isNull);
        expect(exported, ['/out/take.TextGrid']);
        expect(gridWrites, isEmpty);
        expect(c.annotation!.dirty, isTrue);
        bridge.writeTextGrid = (_, _) =>
            throw const FileSystemException('full');
        expect(
          '${await c.exportAnnotation('/out/take.TextGrid')}',
          contains('full'),
        );
      },
    );
  });

  group('point tiers', () {
    late AnalysisController c;

    setUp(() {
      c = controller();
      c.durationS = 1;
      c.annotation = AnnotationEditor(AnnotationDoc.fromTextGrid(_pointGrid()));
    });

    List<double> times() => (c.annotation!.doc.tiers.single as PointTierModel)
        .points
        .map((p) => p.time)
        .toList();

    test('a tap selects the nearer of two points within reach', () {
      c.annotationTap(0, 0.36, tolS: 0.2);
      expect(c.annotationHit!.index, 1);
      expect(c.annotationHit!.isPoint, isTrue);
      expect(c.cursorTimeS, 0.5);
      c.annotationTap(0, 0.33, tolS: 0.2);
      expect(c.annotationHit!.index, 0);
      expect(c.cursorTimeS, 0.2);
      c.annotationTap(0, 0.65, tolS: 0.01);
      expect(c.annotationHit, isNull);
      expect(c.cursorTimeS, 0.65);
    });

    test('the selected point can be deleted', () {
      c.annotationTap(0, 0.5, tolS: 0.01);
      expect(c.annotationDeleteHit(), isTrue);
      expect(times(), [0.2, 0.8]);
      expect(c.annotationHit, isNull);
      expect(c.annotationDeleteHit(), isFalse);
    });

    test('a dragged point stays between its neighbours', () {
      const eps = AnnotationEditor.minIntervalS;
      c.startAnnotationDrag(0, 1, isPoint: true);
      expect(c.annotationDrag!.timeS, 0.5);
      c.updateAnnotationDrag(0.95);
      expect(c.annotationDrag!.timeS, closeTo(0.8 - eps, 1e-12));
      c.updateAnnotationDrag(0.05);
      expect(c.annotationDrag!.timeS, closeTo(0.2 + eps, 1e-12));
      c.updateAnnotationDrag(0.4);
      c.endAnnotationDrag();
      expect(times(), [0.2, 0.4, 0.8]);
      expect(c.annotation!.canUndo, isTrue);
    });

    test('the outer points are bounded by the document', () {
      c.startAnnotationDrag(0, 2, isPoint: true);
      c.updateAnnotationDrag(1.5);
      expect(c.annotationDrag!.timeS, 1);
      c.endAnnotationDrag(commit: false);
      expect(times(), [0.2, 0.5, 0.8]);
      c.startAnnotationDrag(0, 0, isPoint: true);
      c.updateAnnotationDrag(-1);
      expect(c.annotationDrag!.timeS, 0);
    });

    test('a drag snaps to the nearest boundary on another tier', () {
      c.annotation = AnnotationEditor(
        AnnotationDoc.fromTextGrid(
          rust.TextGridData(
            xmin: 0,
            xmax: 1,
            tiers: [
              ..._pointGrid().tiers,
              rust.TextGridTierData(
                isPoint: false,
                name: 'phones',
                xmin: 0,
                xmax: 1,
                xmins: Float64List.fromList([0, 0.45, 0.52]),
                xmaxs: Float64List.fromList([0.45, 0.52, 1]),
                texts: ['', '', ''],
              ),
            ],
          ),
        ),
      );
      c.startAnnotationDrag(0, 1, isPoint: true);
      c.updateAnnotationDrag(0.5, snapTolS: 0.1);
      expect(c.annotationDrag!.timeS, 0.52);
      c.updateAnnotationDrag(0.47, snapTolS: 0.1);
      expect(c.annotationDrag!.timeS, 0.45);
      c.updateAnnotationDrag(0.7, snapTolS: 0.1);
      expect(c.annotationDrag!.timeS, 0.7);
    });

    test('a point drag needs an index on a point tier', () {
      c.startAnnotationDrag(0, 1, isPoint: false);
      expect(c.annotationDrag, isNull);
      c.startAnnotationDrag(0, 3, isPoint: true);
      expect(c.annotationDrag, isNull);
      c.startAnnotationDrag(1, 0, isPoint: true);
      expect(c.annotationDrag, isNull);
    });
  });

  group('waveform and spectrogram requests', () {
    Future<AnalysisController> opened(WidgetTester tester) async {
      final c = AnalysisController(
        _recording(),
        trackLoader: _CountingLoader(),
        readPitchEdits: (_) async => null,
      );
      await tester.runAsync(c.open);
      return c;
    }

    Future<void> close(WidgetTester tester, AnalysisController c) async {
      c.dispose();
      await tester.runAsync(pumpEventQueue);
    }

    testWidgets('the first envelope is immediate, later ones wait 100 ms', (
      tester,
    ) async {
      final c = await opened(tester);
      c.requestEnvelope(0);
      expect(sound.envelopeRequests, isEmpty);
      c.requestEnvelope(300);
      await tester.binding.delayed(Duration.zero);
      expect(sound.envelopeRequests.single, (t0: 0.0, t1: 2.5, buckets: 300));
      expect(c.envelope!.t0, 0);
      expect(c.envelope!.t1, 2.5);
      c.setViewport(0.5, 1);
      await tester.binding.delayed(const Duration(milliseconds: 99));
      expect(sound.envelopeRequests, hasLength(1));
      await tester.binding.delayed(const Duration(milliseconds: 1));
      expect(sound.envelopeRequests.last, (t0: 0.5, t1: 1.0, buckets: 300));
      expect(c.envelope!.t0, 0.5);
      c.requestEnvelope(200);
      expect(sound.envelopeRequests, hasLength(2));
      await tester.binding.delayed(const Duration(milliseconds: 100));
      expect(sound.envelopeRequests.last.buckets, 200);
      await close(tester, c);
    });

    testWidgets('the peak is that of the whole recording', (tester) async {
      final c = await opened(tester);
      rust.WaveformEnvelope wave(List<double> min, List<double> max) =>
          rust.WaveformEnvelope(
            min: Float32List.fromList(min),
            max: Float32List.fromList(max),
          );
      final whole = Completer<rust.WaveformEnvelope>();
      final part = Completer<rust.WaveformEnvelope>();
      sound.pendingEnvelopes.addAll([whole, part]);
      expect(c.peakDbfs, isNull);
      c.requestEnvelope(2);
      whole.complete(wave([-0.1, -0.001], [0.01, 0.05]));
      await tester.binding.delayed(Duration.zero);
      expect(c.peakDbfs, closeTo(-20, 1e-6));
      c.setViewport(1, 2);
      await tester.binding.delayed(const Duration(milliseconds: 100));
      part.complete(wave([0, 0], [0.0001, 0.0001]));
      await tester.binding.delayed(Duration.zero);
      expect(c.envelope!.t0, 1);
      expect(c.peakDbfs, closeTo(-20, 1e-6));
      await close(tester, c);
    });

    testWidgets('a late envelope for an old viewport is discarded', (
      tester,
    ) async {
      final c = await opened(tester);
      final first = Completer<rust.WaveformEnvelope>();
      final second = Completer<rust.WaveformEnvelope>();
      sound.pendingEnvelopes.addAll([first, second]);
      c.requestEnvelope(10);
      c.setViewport(1, 2);
      await tester.binding.delayed(const Duration(milliseconds: 100));
      expect(sound.envelopeRequests, hasLength(2));
      second.complete(
        rust.WaveformEnvelope(min: Float32List(10), max: Float32List(10)),
      );
      await tester.binding.delayed(Duration.zero);
      expect(c.envelope!.t0, 1);
      first.complete(
        rust.WaveformEnvelope(min: Float32List(10), max: Float32List(10)),
      );
      await tester.binding.delayed(Duration.zero);
      expect(c.envelope!.t0, 1);
      await close(tester, c);
    });

    testWidgets('a failed envelope keeps the previous one', (tester) async {
      final c = await opened(tester);
      c.requestEnvelope(10);
      await tester.binding.delayed(Duration.zero);
      final kept = c.envelope;
      final failing = Completer<rust.WaveformEnvelope>();
      sound.pendingEnvelopes.add(failing);
      c.setViewport(1, 2);
      await tester.binding.delayed(const Duration(milliseconds: 100));
      failing.completeError(StateError('sound disposed'));
      await tester.binding.delayed(Duration.zero);
      expect(c.envelope, same(kept));
      await close(tester, c);
    });

    testWidgets('spectrogram steps double from the minimum', (tester) async {
      sound.duration = 3.2;
      final c = await opened(tester);
      c.requestSpectrogram(0);
      expect(sound.spectrogramRequests, isEmpty);
      // 3.2 s over 128 px is 25 ms/px: doubling 2 ms gives 32 ms.
      c.requestSpectrogram(128);
      final first = sound.spectrogramRequests.single;
      expect(first.t0, 0);
      expect(first.t1, closeTo(3.2, 1e-9));
      expect(first.step, closeTo(0.032, 1e-12));
      for (var i = 0; i < 100 && c.spectrogramImage == null; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      final firstImage = c.spectrogramImage;
      expect(firstImage, isNotNull);
      // 0.8 s over 128 px is 6.25 ms/px: 8 ms, with half a view of margin.
      c.setViewport(0.8, 1.6);
      await tester.binding.delayed(const Duration(milliseconds: 100));
      final zoomed = sound.spectrogramRequests.last;
      expect(zoomed.step, closeTo(0.008, 1e-12));
      expect(zoomed.t0, closeTo(0.4, 1e-9));
      expect(zoomed.t1, closeTo(2.0, 1e-9));
      for (
        var i = 0;
        i < 100 && identical(c.spectrogramImage, firstImage);
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(c.spectrogramImage, isNot(same(firstImage)));
      final beforeReturn = sound.spectrogramRequests.length;
      c.setViewport(0, 3.2);
      await tester.binding.delayed(const Duration(milliseconds: 100));
      expect(c.spectrogramImage, same(firstImage), reason: 'cached image');
      expect(sound.spectrogramRequests.length, beforeReturn);
      c.requestSpectrogram(128);
      await tester.binding.delayed(const Duration(milliseconds: 100));
      expect(sound.spectrogramRequests.length, beforeReturn);
      final requests = sound.spectrogramRequests.length;
      await c.applySettings(c.settings.copyWith(dynamicRangeDb: 50));
      expect(c.spectrogramImage, isNull);
      expect(sound.spectrogramRequests.length, requests + 1);
      await close(tester, c);
    });
  });

  group('playback', () {
    setUpAll(() async {
      FakeAudioplayers().install();
    });

    AnalysisController sized() {
      final c = AnalysisController(_recording());
      c.durationS = 2;
      return c;
    }

    Future<void> close(WidgetTester tester, AnalysisController c) async {
      if (c.playback.playing.value) await settle(tester, c.playback.pause());
      c.dispose();
      await settle(tester, Future<void>.value());
    }

    int seekMs(MethodCall call) => (call.arguments as Map)['position'] as int;

    testWidgets('the cursor is clamped and moves the playhead', (tester) async {
      final c = sized();
      c.setCursor(-1);
      expect(c.cursorTimeS, 0);
      c.setCursor(3, freqHz: 440);
      expect(c.cursorTimeS, 2);
      expect(c.cursorFreqHz, 440);
      c.setCursor(0.75);
      for (var i = 0; i < 50 && audio.callsOf('seek').length < 3; i++) {
        await tester.binding.delayed(Duration.zero);
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      }
      expect(audio.callsOf('seek').map(seekMs), [0, 2000, 750]);
      await close(tester, c);
    });

    testWidgets('play starts at the cursor and a second toggle pauses', (
      tester,
    ) async {
      final c = sized();
      c.setCursor(0.5);
      await settle(tester, c.togglePlay());
      expect(c.playback.playing.value, isTrue);
      expect(audio.callsOf('seek').map(seekMs), [500, 500]);
      await settle(tester, c.togglePlay());
      expect(c.playback.playing.value, isFalse);
      expect(audio.callsOf('pause'), hasLength(1));
      await close(tester, c);
    });

    testWidgets('play selection plays exactly the selection, looping when '
        'asked', (tester) async {
      final c = sized();
      await settle(tester, c.playSelection());
      expect(audio.callsOf('resume'), isEmpty, reason: 'no selection');
      c.setSelection(const TimeSelection(1.0, 1.4));
      c.toggleLoopSelection();
      await settle(tester, c.playSelection());
      expect(audio.callsOf('seek').map(seekMs), [1000]);
      audio.positionMs = 1450;
      await tester.binding.delayed(const Duration(milliseconds: 416));
      expect(c.playback.playing.value, isTrue);
      expect(audio.callsOf('seek').map(seekMs), [1000, 1000]);
      await close(tester, c);
    });
  });

  test('a recording with corrupt stored settings starts from the defaults', () {
    final c = controller(
      recording: _recording().copyWith(
        analysisSettingsJson: const Value('{"pitchFloorHz": "high"}'),
      ),
    );
    expect(c.settingsReadError, isA<FormatException>());
    expect(c.settings, const AnalysisSettings());
    expect(c.pitchReady, isFalse);
  });
}
