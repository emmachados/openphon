import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Value;
import 'package:path/path.dart' as p;

import '../analysis/analysis_settings.dart';
import '../audio/recorder_service.dart' show sanitizeFileName;
import 'database.dart';
import 'library_backup.dart';
import 'wav_import.dart';

const libraryArchiveFormat = 'openphon-library';
const libraryArchiveVersion = 1;
const _maxManifestBytes = 16 * 1024 * 1024;

/// What is wrong with a backup.
enum ArchiveProblem { nothingReadable, notBackup, newerVersion, damaged }

class LibraryArchiveException extends FormatException {
  const LibraryArchiveException(this.problem, super.message);
  final ArchiveProblem problem;
}

/// The part of a recording missing from a backup.
enum BackupPart { audio, textGrid, pitchEdits, settings }

typedef LeftOut = ({Recording recording, BackupPart part, Object error});

Future<String> _sha256(File file) async =>
    (await sha256.bind(file.openRead()).first).toString();

AbstractFileHandle _openArchiveFile(String path, FileAccess mode) =>
    FileHandle(path, mode: mode);

Future<T> _usingArchiveFile<T>(
  AbstractFileHandle file,
  FutureOr<T> Function() action,
) async {
  var completed = false;
  try {
    final result = await action();
    completed = true;
    return result;
  } finally {
    try {
      await file.close();
    } catch (_) {
      // A close failure must not hide an earlier error.
      if (completed) rethrow;
    }
  }
}

/// Copies a backup to [destination]; an earlier one stays if this fails. The
/// temporary copy is beside it: a rename cannot cross file systems.
Future<void> publishLibraryArchive({
  required File source,
  required File destination,
}) async {
  final staging = await destination.parent.createTemp('.openphon_publish_');
  var failed = false;
  try {
    final snapshot = await source.copy(p.join(staging.path, 'library.zip'));
    await snapshot.rename(destination.path);
  } catch (_) {
    failed = true;
    rethrow;
  } finally {
    try {
      await staging.delete(recursive: true);
    } catch (_) {
      if (!failed) rethrow;
    }
  }
}

const _extensions = {
  'wav': '.wav',
  'textgrid': '.TextGrid',
  'pitch_edits': '.pitchedits.csv',
};

/// Writes a ZIP with every recording, its sidecars and its settings. What
/// cannot be read is left out and returned; throws when no recording could be
/// saved.
Future<List<LeftOut>> writeLibraryArchive({
  required File output,
  required List<BackupItem> items,
  required AnalysisSettings defaultSettings,
  required String softwareVersion,
  required Future<WavProbe> Function(String path) probeWav,
  required Future<void> Function(String path) validateTextGrid,
  required Future<void> Function(String path) validatePitchEdits,
  AbstractFileHandle Function(String path, FileAccess mode) openArchiveFile =
      _openArchiveFile,
}) async {
  final staging = await output.parent.createTemp('.openphon_backup_');
  final stagedArchive = File(p.join(staging.path, 'library.zip'));
  final leftOut = <LeftOut>[];
  var failed = false;
  try {
    final outputFile = openArchiveFile(stagedArchive.path, FileAccess.write);
    await _usingArchiveFile(outputFile, () async {
      final outputStream = OutputFileStream.withFileHandle(outputFile);
      final encoder = ZipEncoder()..startEncode(outputStream, level: 0);
      final records = <Map<String, Object?>>[];
      var writing = false;
      Future<void> save(BackupItem item) async {
        final r = item.recording;
        Future<File> snapshot(String kind, String source) async {
          try {
            return await File(
              source,
            ).copy(p.join(staging.path, 'snapshot${_extensions[kind]}'));
          } catch (error) {
            throw FileSystemException(
              'Could not copy $kind for ${r.name}: $error',
              source,
            );
          }
        }

        final snapshots = {'wav': await snapshot('wav', item.wavPath)};
        late WavProbe audio;
        try {
          audio = await probeWav(snapshots['wav']!.path);
        } catch (error) {
          throw FormatException('Invalid WAV for ${r.name}: $error');
        }
        var settings = defaultSettings;
        if (r.analysisSettingsJson case final stored?) {
          try {
            settings = AnalysisSettings.fromJson(stored, strict: true);
            _settings(settings.toMap());
          } catch (error) {
            settings = defaultSettings;
            leftOut.add((
              recording: r,
              part: BackupPart.settings,
              error: FormatException(
                'Invalid analysis settings for ${r.name}: $error',
              ),
            ));
          }
        }
        // An unreadable sidecar is left out; the audio stays.
        for (final (kind, part, source, validate) in [
          ('textgrid', BackupPart.textGrid, item.gridPath, validateTextGrid),
          (
            'pitch_edits',
            BackupPart.pitchEdits,
            item.editsPath,
            validatePitchEdits,
          ),
        ]) {
          if (source == null) continue;
          try {
            final copy = await snapshot(kind, source);
            await validate(copy.path);
            snapshots[kind] = copy;
          } catch (error) {
            leftOut.add((
              recording: r,
              part: part,
              error: FormatException('Invalid $kind for ${r.name}: $error'),
            ));
          }
        }
        final record = <String, dynamic>{
          'name': r.name,
          'created': r.createdAt.toUtc().toIso8601String(),
          // From the file: the library entry may be wrong.
          'sample_rate_hz': audio.sampleRate,
          'channels': audio.channels,
          'duration_ms': (audio.durationS * 1000).round(),
          // With the defaults, which may differ in another version.
          'analysis_settings': settings.toMap(),
        };
        _recordingMetadata(record, records.length);
        final files = <String, Object?>{};
        for (final MapEntry(:key, :value) in snapshots.entries) {
          files[key] = {
            'path': 'recordings/${records.length + 1}/audio${_extensions[key]}',
            'size_bytes': await value.length(),
            'sha256': await _sha256(value),
          };
        }
        writing = true;
        for (final snapshot in snapshots.entries) {
          final name =
              (files[snapshot.key] as Map<String, Object?>)['path']! as String;
          final inputFile = openArchiveFile(
            snapshot.value.path,
            FileAccess.read,
          );
          await _usingArchiveFile(inputFile, () {
            final inputStream = InputFileStream.withFileHandle(inputFile);
            final entry = ArchiveFile.stream(name, inputStream)
              ..compression = CompressionType.none;
            encoder.add(entry, autoClose: false);
          });
          await snapshot.value.delete();
        }
        writing = false;
        records.add({...record, 'files': files});
      }

      for (final item in items) {
        try {
          await save(item);
        } catch (error) {
          // The ZIP itself could not be written.
          if (writing) rethrow;
          leftOut.add((
            recording: item.recording,
            part: BackupPart.audio,
            error: error,
          ));
        }
      }
      if (records.isEmpty && leftOut.isNotEmpty) {
        throw LibraryArchiveException(
          ArchiveProblem.nothingReadable,
          '${leftOut.last.error}',
        );
      }
      final manifest = const JsonEncoder.withIndent('  ').convert({
        'format': libraryArchiveFormat,
        'version': libraryArchiveVersion,
        'software_version': softwareVersion,
        'created': DateTime.now().toUtc().toIso8601String(),
        'recordings': records,
      });
      if (utf8.encode(manifest).length > _maxManifestBytes) {
        throw const FormatException(
          'The library backup manifest exceeds 16 MiB.',
        );
      }
      encoder.add(ArchiveFile.string('manifest.json', manifest));
      // Flushes, and may fail. A ZIP written in part cannot be retried.
      encoder.endEncode();
    });
    await stagedArchive.rename(output.path);
    return leftOut;
  } catch (_) {
    failed = true;
    rethrow;
  } finally {
    try {
      await staging.delete(recursive: true);
    } catch (_) {
      if (!failed) rethrow;
    }
  }
}

class RestorableRecording {
  const RestorableRecording({
    required this.name,
    required this.createdAt,
    required this.sampleRate,
    required this.channels,
    required this.durationMs,
    required this.settings,
    required this.wav,
    this.textGrid,
    this.pitchEdits,
  });
  final String name;
  final DateTime createdAt;
  final int sampleRate;
  final int channels;
  final int? durationMs;
  final AnalysisSettings settings;
  final File wav;
  final File? textGrid;
  final File? pitchEdits;
}

/// A backup that passed every check. Its temporary files last until [dispose].
class ValidatedLibraryArchive {
  ValidatedLibraryArchive(this.directory, this.recordings);
  final Directory directory;
  final List<RestorableRecording> recordings;
  Future<void> dispose() => directory.delete(recursive: true);
}

Map<String, dynamic> _map(Object? value, String label) {
  if (value is! Map<String, dynamic>) {
    throw FormatException('Invalid $label in the backup manifest.');
  }
  return value;
}

AnalysisSettings _settings(Object? value) {
  final map = _map(value, 'analysis settings');
  for (final MapEntry(:key, :value)
      in const AnalysisSettings().toMap().entries) {
    // Missing in older backups; fromJson checks the rest.
    if (value is bool) continue;
    final n = map[key];
    if (n is! num ||
        !n.isFinite ||
        (key == 'spectrogramPreEmphasisHz' ? n < 0 : n <= 0)) {
      throw FormatException('Invalid analysis setting: $key.');
    }
  }
  if (map['maxFormants'] is! int ||
      (map['pitchCeilingHz'] as num) <= (map['pitchFloorHz'] as num)) {
    throw const FormatException('Invalid formant count or pitch range.');
  }
  return AnalysisSettings.fromJson(jsonEncode(map), strict: true);
}

typedef _RecordingMetadata = ({
  String name,
  DateTime createdAt,
  int sampleRate,
  int channels,
  int? durationMs,
  AnalysisSettings settings,
});

// Used both to write and to restore.
_RecordingMetadata _recordingMetadata(Map<String, dynamic> record, int index) {
  final name = record['name'];
  final created = record['created'];
  final rate = record['sample_rate_hz'];
  final channels = record['channels'];
  final duration = record['duration_ms'];
  if (name is! String ||
      created is! String ||
      DateTime.tryParse(created) == null ||
      !DateTime.parse(created).isUtc ||
      rate is! int ||
      rate <= 0 ||
      channels is! int ||
      channels <= 0 ||
      (duration != null && (duration is! int || duration < 0))) {
    throw FormatException(
      'Invalid recording metadata for ${name is String ? name : 'entry ${index + 1}'}.',
    );
  }
  late AnalysisSettings settings;
  try {
    settings = _settings(record['analysis_settings']);
  } catch (error) {
    throw FormatException('Invalid analysis settings for $name: $error');
  }
  return (
    name: name,
    createdAt: DateTime.parse(created),
    sampleRate: rate,
    channels: channels,
    durationMs: duration as int?,
    settings: settings,
  );
}

Future<void> _validateRecordingContents({
  required _RecordingMetadata metadata,
  required Map<String, File> files,
  required Future<WavProbe> Function(String path) probeWav,
  required Future<void> Function(String path) validateTextGrid,
  required Future<void> Function(String path) validatePitchEdits,
}) async {
  final name = metadata.name;
  late WavProbe actual;
  try {
    actual = await probeWav(files['wav']!.path);
  } catch (error) {
    throw FormatException('Invalid WAV for $name: $error');
  }
  if (!actual.durationS.isFinite ||
      actual.durationS < 0 ||
      actual.sampleRate != metadata.sampleRate ||
      actual.channels != metadata.channels ||
      (metadata.durationMs != null &&
          ((actual.durationS * 1000).round() - metadata.durationMs!).abs() >
              1)) {
    throw FormatException(
      'Audio metadata does not match the backup for $name.',
    );
  }
  final grid = files['textgrid'];
  final pitch = files['pitch_edits'];
  if (grid != null) {
    try {
      await validateTextGrid(grid.path);
    } catch (error) {
      throw FormatException('Invalid TextGrid for $name: $error');
    }
  }
  if (pitch != null) {
    try {
      await validatePitchEdits(pitch.path);
    } catch (error) {
      throw FormatException('Invalid pitch corrections for $name: $error');
    }
  }
}

/// Extracts a backup into temporary storage and checks its paths, checksums
/// and contents.
Future<ValidatedLibraryArchive> validateLibraryArchive({
  required File input,
  required Directory temporaryDirectory,
  required Future<WavProbe> Function(String path) probeWav,
  required Future<void> Function(String path) validateTextGrid,
  required Future<void> Function(String path) validatePitchEdits,
}) async {
  final staging = await temporaryDirectory.createTemp('openphon_restore_');
  InputFileStream? stream;
  try {
    stream = InputFileStream(input.path);
    final decoder = ZipDecoder();
    final Archive archive;
    try {
      archive = decoder.decodeStream(stream);
    } catch (error) {
      throw LibraryArchiveException(ArchiveProblem.notBackup, '$error');
    }
    final entries = <String, ArchiveFile>{};
    for (final header in decoder.directory.fileHeaders) {
      final name = header.filename;
      if (name.contains('\\') ||
          name.startsWith('/') ||
          name
              .split('/')
              .any((part) => part == '..' || part == '.' || part.isEmpty) ||
          name.contains(':') ||
          entries.containsKey(name)) {
        throw FormatException('Invalid or duplicate archive path: $name.');
      }
      final entry = archive.find(name)!;
      if (!entry.isFile || entry.isSymbolicLink) {
        throw FormatException('The backup contains a non-file entry: $name.');
      }
      entries[name] = entry;
    }
    final manifestEntry = entries.remove('manifest.json');
    if (manifestEntry == null || manifestEntry.size > _maxManifestBytes) {
      throw const LibraryArchiveException(
        ArchiveProblem.notBackup,
        'This is not an openphon library backup.',
      );
    }
    final manifest = _map(
      jsonDecode(utf8.decode(manifestEntry.content)),
      'manifest',
    );
    final version = manifest['version'];
    if (manifest['format'] != libraryArchiveFormat || version is! int) {
      throw const LibraryArchiveException(
        ArchiveProblem.notBackup,
        'Unsupported openphon backup format.',
      );
    }
    if (version != libraryArchiveVersion) {
      throw LibraryArchiveException(
        ArchiveProblem.newerVersion,
        'Unsupported openphon backup version: $version.',
      );
    }
    final records = manifest['recordings'];
    if (records is! List) {
      throw const FormatException('Missing backup recordings.');
    }
    final restored = <RestorableRecording>[];
    for (var i = 0; i < records.length; i++) {
      final record = _map(records[i], 'recording');
      final metadata = _recordingMetadata(record, i);
      final name = metadata.name;
      final files = _map(record['files'], 'recording files');
      if (!files.containsKey('wav') ||
          files.keys.any(
            (k) => !{'wav', 'textgrid', 'pitch_edits'}.contains(k),
          )) {
        throw FormatException('Invalid file list for $name.');
      }
      final extracted = <String, File>{};
      final recordDirectory = await Directory(
        p.join(staging.path, '$i'),
      ).create();
      for (final file in files.entries) {
        final description = _map(file.value, 'file');
        final path = description['path'];
        final size = description['size_bytes'];
        final checksum = description['sha256'];
        final entry = entries.remove(path);
        if (path is! String ||
            size is! int ||
            size < 0 ||
            checksum is! String ||
            !RegExp(r'^[a-f0-9]{64}$').hasMatch(checksum) ||
            entry == null ||
            entry.size != size) {
          throw FormatException(
            'Missing file or invalid size/checksum for $name (${file.key}).',
          );
        }
        final extension = switch (file.key) {
          'wav' => '.wav',
          'textgrid' => '.TextGrid',
          _ => '.pitchedits.csv',
        };
        final target = File(p.join(recordDirectory.path, 'audio$extension'));
        final output = OutputFileStream(target.path);
        try {
          entry.writeContent(output);
        } finally {
          await output.close();
        }
        if (await target.length() != size ||
            await _sha256(target) != checksum) {
          throw FormatException(
            'Checksum verification failed for $name (${file.key}).',
          );
        }
        extracted[file.key] = target;
      }
      final wav = extracted['wav']!;
      final grid = extracted['textgrid'];
      final pitch = extracted['pitch_edits'];
      await _validateRecordingContents(
        metadata: metadata,
        files: extracted,
        probeWav: probeWav,
        validateTextGrid: validateTextGrid,
        validatePitchEdits: validatePitchEdits,
      );
      restored.add(
        RestorableRecording(
          name: name,
          createdAt: metadata.createdAt,
          sampleRate: metadata.sampleRate,
          channels: metadata.channels,
          durationMs: metadata.durationMs,
          settings: metadata.settings,
          wav: wav,
          textGrid: grid,
          pitchEdits: pitch,
        ),
      );
    }
    if (entries.isNotEmpty) {
      throw const FormatException(
        'The backup contains files absent from its manifest.',
      );
    }
    return ValidatedLibraryArchive(staging, restored);
  } catch (error) {
    await staging.delete(recursive: true);
    if (error is! FormatException || error is LibraryArchiveException) rethrow;
    throw LibraryArchiveException(ArchiveProblem.damaged, error.message);
  } finally {
    await stream?.close();
  }
}

/// Recordings of [archive] whose audio is already in the library.
Future<Set<RestorableRecording>> alreadyInLibrary({
  required ValidatedLibraryArchive archive,
  required AppDatabase database,
  required Directory libraryDirectory,
}) async {
  final bySize = <int, List<File>>{};
  for (final r in await database.watchLibrary().first) {
    final file = File(p.join(libraryDirectory.path, r.relativePath));
    try {
      (bySize[await file.length()] ??= []).add(file);
    } on FileSystemException {
      // Its audio is missing.
    }
  }
  final present = <RestorableRecording>{};
  final sums = <String, String>{};
  for (final r in archive.recordings) {
    final candidates = bySize[await r.wav.length()];
    if (candidates == null) continue;
    final sum = await _sha256(r.wav);
    for (final file in candidates) {
      if ((sums[file.path] ??= await _sha256(file)) != sum) continue;
      present.add(r);
      break;
    }
  }
  return present;
}

/// File name from the recording's name, unique in [used] ignoring case.
String _restoredStem(String name, Set<String> used) {
  final plain = sanitizeFileName(name.replaceAll(RegExp(r'[\x00-\x1f]'), ' '));
  // At most 200 bytes; a file name can have 255.
  final stem = String.fromCharCodes(plain.runes.take(50)).trimRight();
  var candidate = stem;
  for (var n = 2; !used.add(candidate.toLowerCase()); n++) {
    candidate = '$stem ($n)';
  }
  return candidate;
}

/// Lists the files of a restore, in its folder, until the library has them.
File _restoreNote(Directory folder) =>
    File(p.join(folder.path, 'restore_in_progress.json'));

/// Deletes the folders of restores that the end of the app cut short. One in
/// use, or with any file that the restore did not write, is kept. Not to be
/// called while restoring.
Future<void> clearUnfinishedRestores({
  required AppDatabase database,
  required Directory libraryDirectory,
}) async {
  final recordings = Directory(p.join(libraryDirectory.path, 'recordings'));
  if (!await recordings.exists()) return;
  final listed = [
    for (final r in await database.watchLibrary().first)
      p.join(libraryDirectory.path, r.relativePath),
  ];
  for (final folder in await recordings.list(followLinks: false).toList()) {
    if (folder is! Directory) continue;
    if (!p.basename(folder.path).startsWith('restored_')) continue;
    final note = _restoreNote(folder);
    if (!await note.exists()) continue;
    if (listed.any((path) => p.isWithin(folder.path, path))) {
      await note.delete();
      continue;
    }
    final written = {p.basename(note.path)};
    try {
      written.addAll(
        (jsonDecode(await note.readAsString()) as List).cast<String>(),
      );
    } catch (_) {
      // An incomplete note: nothing had been copied.
    }
    final files = await folder.list(followLinks: false).toList();
    if (files.every((f) => f is File && written.contains(p.basename(f.path)))) {
      await folder.delete(recursive: true);
    }
  }
}

/// Restores into a new directory all recordings but those in [except]. A
/// failure undoes the rows and files of this restore only.
Future<int> restoreLibraryArchive({
  required ValidatedLibraryArchive archive,
  required AppDatabase database,
  required Directory libraryDirectory,
  Set<RestorableRecording> except = const {},
}) async {
  final recordings = await Directory(
    p.join(libraryDirectory.path, 'recordings'),
  ).create(recursive: true);
  final destination = await recordings.createTemp('restored_');
  final note = _restoreNote(destination);
  final rows = <RecordingsCompanion>[];
  try {
    final used = <String>{};
    final stems = {
      for (final r in archive.recordings)
        if (!except.contains(r)) r: _restoredStem(r.name, used),
    };
    await note.writeAsString(
      jsonEncode([
        for (final stem in stems.values)
          for (final extension in _extensions.values) '$stem$extension',
      ]),
      flush: true,
    );
    for (final MapEntry(key: r, value: stem) in stems.entries) {
      final path = p.join(destination.path, '$stem.wav');
      await r.wav.copy(path);
      if (r.textGrid != null) {
        await r.textGrid!.copy(p.setExtension(path, '.TextGrid'));
      }
      if (r.pitchEdits != null) {
        await r.pitchEdits!.copy(p.setExtension(path, '.pitchedits.csv'));
      }
      rows.add(
        RecordingsCompanion.insert(
          name: r.name,
          relativePath: p.relative(path, from: libraryDirectory.path),
          createdAt: r.createdAt,
          sampleRate: r.sampleRate,
          channels: Value(r.channels),
          durationMs: Value(r.durationMs),
          analysisSettingsJson: Value(r.settings.toJson()),
        ),
      );
    }
    await database.transaction(() async {
      for (final row in rows) {
        await database.addRecording(row);
      }
    });
  } catch (_) {
    await destination.delete(recursive: true);
    rethrow;
  }
  try {
    await note.delete();
  } on FileSystemException {
    // Deleted at the next start.
  }
  return rows.length;
}
