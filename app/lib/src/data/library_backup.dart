import 'database.dart' show Recording;

/// Files of one recording in a backup, and the name they get there.
class BackupItem {
  const BackupItem({
    required this.recording,
    required this.wavPath,
    this.gridPath,
    this.editsPath,
    required this.stem,
  });

  final Recording recording;
  final String wavPath;
  final String? gridPath;

  /// Manual pitch corrections (`<stem>.pitchedits.csv`), if any.
  final String? editsPath;
  final String stem;
}

/// Gives each recording a unique name: "name", "name (2)", ...
List<BackupItem> planBackup(
  Iterable<(Recording, String, String?, String?)> rows,
  String Function(String) sanitize,
) {
  final used = <String>{};
  final items = <BackupItem>[];
  for (final (rec, wav, grid, edits) in rows) {
    var stem = sanitize(rec.name);
    if (stem.isEmpty) stem = 'recording';
    var candidate = stem;
    var n = 2;
    while (!used.add(candidate)) {
      candidate = '$stem (${n++})';
    }
    items.add(
      BackupItem(
        recording: rec,
        wavPath: wav,
        gridPath: grid,
        editsPath: edits,
        stem: candidate,
      ),
    );
  }
  return items;
}

String _csv(String s) => s.contains(',') || s.contains('"') || s.contains('\n')
    ? '"${s.replaceAll('"', '""')}"'
    : s;

/// CSV index of the backup.
String backupManifestCsv(
  List<BackupItem> items,
  int Function(String path) sizeOf,
) {
  final b = StringBuffer(
    'name,file,textgrid,sample_rate_hz,channels,duration_s,size_bytes,created,'
    'pitch_edits\n',
  );
  for (final it in items) {
    final r = it.recording;
    final duration = r.durationMs == null
        ? ''
        : (r.durationMs! / 1000).toStringAsFixed(3);
    b.writeln(
      [
        _csv(r.name),
        _csv('${it.stem}.wav'),
        it.gridPath == null ? '' : _csv('${it.stem}.TextGrid'),
        '${r.sampleRate}',
        '${r.channels}',
        duration,
        '${sizeOf(it.wavPath)}',
        r.createdAt.toIso8601String(),
        it.editsPath == null ? '' : _csv('${it.stem}.pitchedits.csv'),
      ].join(','),
    );
  }
  return b.toString();
}
