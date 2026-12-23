/// Length of the RIFF/WAVE header that the recorder writes.
const int kWavHeaderBytes = 44;

/// Duration of a PCM WAV from its length; null when it holds no audio.
int? wavDurationMs({
  required int fileBytes,
  required int sampleRate,
  int channels = 1,
  int bitsPerSample = 16,
}) {
  final payload = fileBytes - kWavHeaderBytes;
  if (payload <= 0) return null;
  final bytesPerSecond = sampleRate * channels * (bitsPerSample ~/ 8);
  return (payload / bytesPerSecond * 1000).round();
}
