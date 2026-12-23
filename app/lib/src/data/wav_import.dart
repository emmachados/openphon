import 'dart:io';

import 'package:file_selector/file_selector.dart' show XFile;
import 'package:path/path.dart' as p;

import '../audio/wav_repair.dart';

/// Outcome of [importWav] for one file.
enum WavImportStatus { imported, unsupportedFormat, unreadable }

class WavImportOutcome {
  const WavImportOutcome(
    this.status, {
    this.name,
    this.destPath,
    this.sampleRate,
    this.channels,
    this.durationMs,
    this.declaredS,
    this.error,
  });

  final WavImportStatus status;
  final String? name;
  final String? destPath;
  final int? sampleRate;
  final int? channels;
  final int? durationMs;

  /// Duration in the header of an incomplete file, in seconds.
  final double? declaredS;

  /// Why the file could not be imported.
  final Object? error;
}

/// Same fields as the bridge's WavInfo; tests run without the native library.
class WavProbe {
  const WavProbe({
    required this.sampleRate,
    required this.channels,
    required this.durationS,
  });

  final int sampleRate;
  final int channels;
  final double durationS;
}

/// First of `name.wav`, `name (2).wav`, ... with neither a file nor a sidecar
/// in [dir].
String pickUniqueDestination(Directory dir, String stem) {
  bool taken(String wav) => const [
    '.wav',
    '.TextGrid',
    '.textgrid',
    '.pitchedits.csv',
  ].any((ext) => File(p.setExtension(wav, ext)).existsSync());
  var candidate = p.join(dir.path, '$stem.wav');
  var n = 2;
  while (taken(candidate)) {
    candidate = p.join(dir.path, '$stem (${n++}).wav');
  }
  return candidate;
}

/// Ends the name of a copy until it is complete.
const partialImportSuffix = '.wav.part';

/// Whether [rawError] means a WAV in an unsupported encoding, such as 8-bit or
/// compressed.
bool isUnsupportedEncodingError(String rawError) {
  final s = rawError.toLowerCase();
  return s.contains('format tag') ||
      s.contains('bit') && s.contains('depth') ||
      s.contains('bits per sample') ||
      s.contains('unsupportedbitdepth');
}

/// Copies [file] into [recordingsDir] under a unique name and checks it with
/// [probe]; a file that fails is deleted. The caller adds the database entry.
/// Android returns content URIs, which only XFile.saveTo can read.
Future<WavImportOutcome> importWav(
  XFile file, {
  required Directory recordingsDir,
  required String sanitizedStem,
  required Future<WavProbe> Function(String path) probe,
}) async {
  await recordingsDir.create(recursive: true);
  final dest = pickUniqueDestination(
    recordingsDir,
    sanitizedStem.isEmpty ? 'imported' : sanitizedStem,
  );
  final partial = '${p.withoutExtension(dest)}$partialImportSuffix';
  try {
    await file.saveTo(partial);
  } catch (e) {
    try {
      await File(partial).delete();
    } catch (_) {}
    return WavImportOutcome(WavImportStatus.unreadable, error: e);
  }
  try {
    final declaredS = await repairTruncatedWav(partial);
    final info = await probe(partial);
    await File(partial).rename(dest);
    return WavImportOutcome(
      WavImportStatus.imported,
      name: p.basenameWithoutExtension(dest),
      destPath: dest,
      sampleRate: info.sampleRate,
      channels: info.channels,
      durationMs: (info.durationS * 1000).round(),
      declaredS: declaredS,
    );
  } catch (e) {
    try {
      await File(partial).delete();
    } catch (_) {}
    return WavImportOutcome(
      isUnsupportedEncodingError('$e')
          ? WavImportStatus.unsupportedFormat
          : WavImportStatus.unreadable,
      error: e,
    );
  }
}
