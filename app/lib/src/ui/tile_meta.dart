import 'dart:io';

import '../../l10n/app_localizations.dart';
import '../audio/recorder_service.dart' show findSiblingTextGrid;
import '../audio/wav_peek.dart';
import '../rust/api/core.dart' as rust_core;
import 'numbers.dart';

/// Waveform, TextGrid badge, size and quality of a tile; null when not
/// available.
class TileMeta {
  const TileMeta({
    this.envelope,
    this.hasTextGrid = false,
    this.sizeBytes,
    this.quality,
  });

  final List<double>? envelope;
  final bool hasTextGrid;
  final int? sizeBytes;
  final rust_core.QualityData? quality;
}

/// One [TileMeta] per WAV, keyed by path and modification time.
class TileMetaCache {
  final Map<String, Future<TileMeta>> _cache = {};

  /// Kept through [clear]: each one costs a full decode.
  final Map<String, rust_core.QualityData> _quality = {};
  Future<void> _queue = Future.value();

  Future<TileMeta> load(String absWavPath) async {
    DateTime? mtime;
    try {
      mtime = await File(absWavPath).lastModified();
    } catch (_) {
      return const TileMeta();
    }
    final key = '$absWavPath:${mtime.microsecondsSinceEpoch}';
    return _cache.putIfAbsent(key, () {
      // One at a time: each decodes the whole recording.
      final result = _queue.then((_) => _load(absWavPath, key));
      _queue = result;
      return result;
    });
  }

  Future<TileMeta> _load(String absWavPath, String key) async {
    int? size;
    try {
      size = await File(absWavPath).length();
    } catch (_) {}
    try {
      _quality[key] ??= await rust_core.wavQuality(path: absWavPath);
    } catch (_) {
      // No bridge or unreadable file: no figures.
    }
    return TileMeta(
      envelope: await wavEnvelopePeek(absWavPath),
      hasTextGrid: await findSiblingTextGrid(absWavPath) != null,
      sizeBytes: size,
      quality: _quality[key],
    );
  }

  void clear() => _cache.clear();
}

/// "2.9 s", "12 s", "1 min 5 s", "1 h 2 min".
String formatDuration(int ms, AppLocalizations l10n) {
  if (ms < 9950) return '${l10n.number(ms / 1000, 1)} s';
  final s = (ms / 1000).round();
  if (s < 60) return '$s s';
  if (s < 3600) return '${s ~/ 60} min${s % 60 == 0 ? '' : ' ${s % 60} s'}';
  final min = (s / 60).round();
  return '${min ~/ 60} h${min % 60 == 0 ? '' : ' ${min % 60} min'}';
}

/// "912 kB", "12.4 MB".
String formatBytes(int bytes, AppLocalizations l10n) {
  if (bytes < 1000) return '$bytes B';
  if (bytes < 1000 * 1000) return '${(bytes / 1000).round()} kB';
  return '${l10n.number(bytes / 1e6, 1)} MB';
}

/// The tile warns from this clipping and below this SNR.
const double clipWarnPct = 0.05;
const double snrWarnDb = 15.0;

/// "16 kHz", "22.05 kHz".
String formatSampleRate(int hz, AppLocalizations l10n) {
  final khz = (hz / 1000).toStringAsFixed(3);
  return '${l10n.localized(khz.replaceFirst(RegExp(r'\.?0+$'), ''))} kHz';
}

/// SNR that the core gives when the quietest frames are digital silence.
const double snrCapDb = 96;

/// Below this peak a recording counts as almost silent.
const double silentPeakDbfs = -60;

/// Clipping is shown only when present, the SNR only when it means something.
List<String> formatQuality(rust_core.QualityData? q, AppLocalizations l10n) {
  if (q == null) return const [];
  if (q.peakDbfs < silentPeakDbfs) return [l10n.qualitySilent];
  final clipped = q.clippedPct;
  final snr = q.estSnrDb;
  return [
    if (clipped >= clipWarnPct)
      l10n.qualityClipped(l10n.number(clipped, clipped < 10 ? 1 : 0)),
    if (snr != null && snr < snrCapDb) l10n.qualitySnr(snr.round()),
  ];
}

/// Whether the figures deserve a warning.
bool isPoorQuality(rust_core.QualityData? q) =>
    q != null &&
    (q.peakDbfs < silentPeakDbfs ||
        q.clippedPct >= clipWarnPct ||
        (q.estSnrDb ?? snrCapDb) < snrWarnDb);
