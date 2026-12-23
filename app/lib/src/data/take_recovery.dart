import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:path/path.dart' as p;

import '../audio/recorder_service.dart'
    show kChannels, kSampleRate, takeStarted;
import '../audio/wav_peek.dart';
import '../audio/wav_repair.dart';
import 'database.dart';
import 'wav_import.dart' show partialImportSuffix;

/// Holds the format of the take in progress, in case its file is not closed.
File _note(Directory recordings) =>
    File(p.join(recordings.path, 'take_in_progress.json'));

Future<void> noteTake(
  String wavPath, {
  required int sampleRate,
  required int channels,
}) => _note(File(wavPath).parent).writeAsString(
  jsonEncode({
    'file': p.basename(wavPath),
    'sampleRate': sampleRate,
    'channels': channels,
  }),
  flush: true,
);

Future<void> clearTakeNote(Directory recordings) async {
  try {
    await _note(recordings).delete();
  } on FileSystemException {
    // None was left.
  }
}

/// Adds to the library the WAVs in its folder that it does not list, and
/// returns how many. Deletes copies that an import left incomplete. Not to be
/// called while recording or importing.
Future<int> recoverTakes({
  required AppDatabase db,
  required Directory root,
  required String Function(DateTime started) takeName,
}) async {
  final folder = Directory(p.join(root.path, 'recordings'));
  if (!await folder.exists()) return 0;
  final known = {
    for (final r in await db.watchLibrary().first)
      p.canonicalize(p.join(root.path, r.relativePath)),
  };
  Map<String, Object?>? note;
  try {
    note =
        jsonDecode(await _note(folder).readAsString()) as Map<String, Object?>;
  } catch (_) {
    // No note, or an incomplete one.
  }
  var added = 0;
  final files = await folder.list().toList();
  for (final f in files.whereType<File>()) {
    if (f.path.endsWith(partialImportSuffix)) {
      try {
        await f.delete();
      } on FileSystemException {
        // Tried again at the next start.
      }
      continue;
    }
    if (p.extension(f.path).toLowerCase() != '.wav') continue;
    if (known.contains(p.canonicalize(f.path))) continue;
    final noted = note?['file'] == p.basename(f.path) ? note : null;
    try {
      final started = takeStarted(f.path) ?? await f.lastModified();
      await repairWavHeader(
        f.path,
        sampleRate: noted?['sampleRate'] as int? ?? kSampleRate,
        channels: noted?['channels'] as int? ?? kChannels,
      );
      final info = await probeWavHeader(f.path);
      if (info.durationS <= 0) continue;
      final stem = p.basenameWithoutExtension(f.path);
      await db.addRecording(
        RecordingsCompanion.insert(
          name: stem.startsWith('rec_') ? takeName(started) : stem,
          relativePath: p.relative(f.path, from: root.path),
          createdAt: started,
          durationMs: Value((info.durationS * 1000).round()),
          sampleRate: info.sampleRate,
          channels: Value(info.channels),
        ),
      );
      added++;
    } catch (_) {
      // Not a readable WAV; left where it is.
    }
  }
  await clearTakeNote(folder);
  return added;
}

/// Adds to [db] the entries of a library left in [documents] by an older
/// version, and deletes that library once none of its audio is left there.
Future<void> mergeEarlierLibrary({
  required AppDatabase db,
  required Directory documents,
  required Directory root,
}) async {
  if (p.equals(documents.path, root.path)) return;
  final file = File(p.join(documents.path, 'openphon.sqlite'));
  if (!await file.exists()) return;
  final earlier = AppDatabase(directory: documents);
  final List<Recording> rows;
  try {
    rows = await earlier.watchLibrary().first;
  } finally {
    await earlier.close();
  }
  final known = {for (final r in await db.watchLibrary().first) r.relativePath};
  await db.transaction(() async {
    for (final r in rows) {
      if (known.contains(r.relativePath)) continue;
      if (!await File(p.join(root.path, r.relativePath)).exists()) continue;
      await db.addRecording(
        r.toCompanion(true).copyWith(id: const Value.absent()),
      );
    }
  });
  for (final r in rows) {
    if (await File(p.join(documents.path, r.relativePath)).exists()) return;
  }
  for (final suffix in ['', '-wal', '-shm', '-journal']) {
    final f = File('${file.path}$suffix');
    if (await f.exists()) await f.delete();
  }
}
