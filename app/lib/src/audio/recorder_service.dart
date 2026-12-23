import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../data/take_recovery.dart' show noteTake;

/// 44.1 kHz keeps the full spectrum; the analysis downsamples as needed.
const int kSampleRate = 44100;
const int kChannels = 1;

/// Longest mono take the core can open (`MAX_SAMPLES` in core/src/wav.rs).
const int kMaxAnalysisSamples = 100000000;

/// How long before that limit the recording screen warns.
const Duration kLengthWarning = Duration(minutes: 3);

/// Longest take that can be analyzed once [elapsed] is near it; null before.
Duration? lengthLimit(Duration elapsed, int sampleRate) {
  final limit = Duration(seconds: kMaxAnalysisSamples ~/ sampleRate);
  return elapsed >= limit - kLengthWarning ? limit : null;
}

/// Base directory of the library. On Windows the documents folder is often in
/// OneDrive, which would upload the recordings.
Future<Directory> libraryRoot() => getApplicationSupportDirectory();

/// Files moved from `<documents>/recordings` to `<support>/recordings`.
const _libraryFileSuffixes = ['.wav', '.textgrid', '.pitchedits.csv'];

Future<void> migrateLibraryFromDocuments() async {
  try {
    final docs = await getApplicationDocumentsDirectory();
    final oldDir = Directory(p.join(docs.path, 'recordings'));
    if (!await oldDir.exists()) return;
    final root = await libraryRoot();
    final newDir = Directory(p.join(root.path, 'recordings'));
    await newDir.create(recursive: true);
    await for (final f in oldDir.list()) {
      final name = p.basename(f.path).toLowerCase();
      if (f is! File || !_libraryFileSuffixes.any(name.endsWith)) continue;
      await _moveUnlessPresent(f, p.join(newDir.path, p.basename(f.path)));
    }
  } catch (_) {
    // The app must still start.
  }
}

/// Moves the database and its journals from the documents folder to
/// [libraryRoot], the database file last. Returns the directory to open it in:
/// documents if the copy failed. Must run before the database is opened.
Future<Directory> migrateDatabaseFromDocuments() async {
  final root = await libraryRoot();
  Directory? docs;
  String? source;
  String? target;
  try {
    target = p.join(root.path, _databaseFile);
    if (await File(target).exists()) return root;
    docs = await getApplicationDocumentsDirectory();
    source = p.join(docs.path, _databaseFile);
    if (p.equals(docs.path, root.path) || !await File(source).exists()) {
      return root;
    }
    await root.create(recursive: true);
    // A journal left by an interrupted move belongs to an older database.
    for (final suffix in ['-wal', '-journal', '-shm']) {
      final stale = File('$target$suffix');
      if (await stale.exists()) await stale.delete();
    }
    final staged = <String>[];
    for (final suffix in _carriedDatabaseSuffixes) {
      final f = File('$source$suffix');
      if (!await f.exists()) continue;
      final copy = await f.copy('$target$suffix.migrating');
      final handle = await copy.open(mode: FileMode.append);
      await handle.flush();
      await handle.close();
      staged.add(suffix);
    }
    for (final suffix in staged.reversed) {
      await File('$target$suffix.migrating').rename('$target$suffix');
    }
    for (final suffix in [..._carriedDatabaseSuffixes, '-shm']) {
      try {
        await File('$source$suffix').delete();
      } on FileSystemException {
        // The copy is in place.
      }
    }
    return root;
  } on MissingPlatformDirectoryException {
    return root; // No documents folder, nothing to move.
  } catch (_) {
    // There may be a library there; an empty one would hide it.
    if (docs == null) rethrow;
    if (target != null) {
      for (final suffix in _carriedDatabaseSuffixes) {
        try {
          await File('$target$suffix.migrating').delete();
        } catch (_) {}
      }
    }
    final stillThere =
        source != null &&
        target != null &&
        await File(source).exists() &&
        !await File(target).exists();
    return stillThere ? docs : root;
  }
}

const _databaseFile = 'openphon.sqlite';

/// Renamed in reverse: the database must not appear without its journals.
const _carriedDatabaseSuffixes = ['', '-wal', '-journal'];

Future<void> _moveUnlessPresent(File f, String target) async {
  if (await File(target).exists()) return;
  try {
    await f.rename(target);
  } on FileSystemException {
    // Other volume, or a file held open by cloud sync.
    await f.copy(target);
    try {
      await f.delete();
    } catch (_) {
      // The copy is in place.
    }
  }
}

/// Capture settings. Gain control, noise suppression and echo cancellation
/// distort the signal to be measured and are off by default.
class RecordingOptions {
  const RecordingOptions({
    this.sampleRate = kSampleRate,
    this.autoGain = false,
    this.echoCancel = false,
    this.noiseSuppress = false,
  });

  final int sampleRate;
  final bool autoGain;
  final bool echoCancel;
  final bool noiseSuppress;

  /// Rates offered in settings.
  static const List<int> allowedSampleRates = [16000, 22050, 44100, 48000];

  /// [notification] is shown while Android records: without a running service
  /// the system silences the microphone once the screen is off.
  RecordConfig toConfig({String? notification}) => RecordConfig(
    androidConfig: AndroidRecordConfig(
      service: notification == null
          ? null
          : AndroidService(title: 'openphon', content: notification),
    ),
    encoder: AudioEncoder.wav,
    sampleRate: sampleRate,
    numChannels: kChannels,
    autoGain: autoGain,
    echoCancel: echoCancel,
    noiseSuppress: noiseSuppress,
    audioInterruption: AudioInterruptionMode.pause,
  );

  Map<String, Object> toMap() => {
    'sampleRate': sampleRate,
    'autoGain': autoGain,
    'echoCancel': echoCancel,
    'noiseSuppress': noiseSuppress,
  };

  /// Unknown or invalid values take their defaults.
  factory RecordingOptions.fromMap(Map<String, dynamic> map) {
    bool b(String key) => map[key] is bool ? map[key] as bool : false;
    final rate = map['sampleRate'];
    return RecordingOptions(
      sampleRate: rate is int && allowedSampleRates.contains(rate)
          ? rate
          : kSampleRate,
      autoGain: b('autoGain'),
      echoCancel: b('echoCancel'),
      noiseSuppress: b('noiseSuppress'),
    );
  }

  RecordingOptions copyWith({
    int? sampleRate,
    bool? autoGain,
    bool? echoCancel,
    bool? noiseSuppress,
  }) => RecordingOptions(
    sampleRate: sampleRate ?? this.sampleRate,
    autoGain: autoGain ?? this.autoGain,
    echoCancel: echoCancel ?? this.echoCancel,
    noiseSuppress: noiseSuppress ?? this.noiseSuppress,
  );

  @override
  bool operator ==(Object other) =>
      other is RecordingOptions &&
      other.sampleRate == sampleRate &&
      other.autoGain == autoGain &&
      other.echoCancel == echoCancel &&
      other.noiseSuppress == noiseSuppress;

  @override
  int get hashCode =>
      Object.hash(sampleRate, autoGain, echoCancel, noiseSuppress);
}

String _takeFile(DateTime started) =>
    'rec_${started.toIso8601String().replaceAll(':', '-')}.wav';

/// Start of the take in [path], from its name; null for any other file.
DateTime? takeStarted(String path) {
  final m = RegExp(
    r'^rec_(\d{4}-\d\d-\d\dT)([\d.-]+)\.wav$',
  ).firstMatch(p.basename(path));
  return m == null
      ? null
      : DateTime.tryParse('${m[1]}${m[2]!.replaceAll('-', ':')}');
}

enum TakeState { recording, paused, stopped }

class RecorderService {
  final AudioRecorder _recorder = AudioRecorder();

  Future<bool> hasPermission() => _recorder.hasPermission();

  /// Starts recording and returns the path of the WAV. The device may use
  /// another sample rate: read it from the header of the finished file.
  Future<String> start({
    RecordingOptions options = const RecordingOptions(),
    String? notification,
  }) async {
    final root = await libraryRoot();
    final dir = Directory(p.join(root.path, 'recordings'));
    await dir.create(recursive: true);
    final path = p.join(dir.path, _takeFile(DateTime.now()));
    await noteTake(path, sampleRate: options.sampleRate, channels: kChannels);
    await _recorder.start(
      options.toConfig(notification: notification),
      path: path,
    );
    return path;
  }

  /// Returns the path of the file, or null if nothing was recorded.
  Future<String?> stop() => _recorder.stop();

  /// An interruption pauses the take, and [stop] saves it. A stop that was not
  /// asked for means that the recorder failed.
  Stream<TakeState> stateChanges() => _recorder.onStateChanged().map(
    (state) => switch (state) {
      RecordState.record => TakeState.recording,
      RecordState.pause => TakeState.paused,
      RecordState.stop => TakeState.stopped,
    },
  );

  Stream<Amplitude> amplitude() =>
      _recorder.onAmplitudeChanged(const Duration(milliseconds: 100));

  /// Input level in dBFS, about 10 times a second.
  Stream<double> levelDbfs() => amplitude().map((a) => a.current);

  Future<void> dispose() => _recorder.dispose();
}

/// Level from which the input counts as clipping; meters rarely report 0 dBFS.
const double clipThresholdDbfs = -0.5;

/// How long the clipping warning stays lit.
const Duration clipIndicatorHold = Duration(seconds: 2);

/// Whether the warning is lit at [now].
bool clipIndicatorActive(DateTime? lastClipAt, DateTime now) =>
    lastClipAt != null && now.difference(lastClipAt) <= clipIndicatorHold;

/// TextGrid beside the WAV, as `.TextGrid` or `.textgrid`.
Future<File?> findSiblingTextGrid(String absWavPath) async {
  final upper = File(p.setExtension(absWavPath, '.TextGrid'));
  if (await upper.exists()) return upper;
  final lower = File(p.setExtension(absWavPath, '.textgrid'));
  if (await lower.exists()) return lower;
  return null;
}

/// Replaces characters that file names cannot have on some platform.
String sanitizeFileName(String name) {
  final cleaned = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '-').trim();
  return cleaned.isEmpty ? 'recording' : cleaned;
}

/// Copies the WAV and its TextGrid, if any, into [dir] under one name taken
/// from [name]. Returns the number of files.
Future<int> exportPairTo(String dir, String absWavPath, String name) async {
  final stem = sanitizeFileName(name);
  await File(absWavPath).copy(p.join(dir, '$stem.wav'));
  final grid = await findSiblingTextGrid(absWavPath);
  if (grid == null) return 1;
  await grid.copy(p.join(dir, '$stem.TextGrid'));
  return 2;
}

/// Path relative to the library root, as stored in the database.
Future<String> toRelativePath(String absolute) async {
  final root = await libraryRoot();
  return p.relative(absolute, from: root.path);
}

Future<String> toAbsolutePath(String relative) async {
  final root = await libraryRoot();
  return p.join(root.path, relative);
}
