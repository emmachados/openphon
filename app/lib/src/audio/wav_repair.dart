import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'wav_math.dart' show kWavHeaderBytes;

/// Completes the header of a take that was never closed: Android leaves 44 zero
/// bytes, other recorders an empty data chunk. [sampleRate] and [channels] are
/// used when the file has none. Returns whether the file was changed.
Future<bool> repairWavHeader(
  String path, {
  required int sampleRate,
  int channels = 1,
}) async {
  final raf = await File(path).open(mode: FileMode.append);
  try {
    final length = await raf.length();
    if (length <= kWavHeaderBytes) return false;
    await raf.setPosition(0);
    final head = await raf.read(kWavHeaderBytes);
    if (head.every((b) => b == 0)) {
      await raf.setPosition(0);
      await raf.writeFrom(
        _header(length - kWavHeaderBytes, sampleRate, channels),
      );
      await raf.flush();
      return true;
    }
    if (latin1.decode(head.sublist(0, 4)) != 'RIFF') return false;
    final data = await _emptyFinalData(raf, length);
    if (data == null) return false;
    await _writeUint32(raf, data + 4, length - data - 8);
    await _writeUint32(raf, 4, length - 8);
    await raf.flush();
    return true;
  } finally {
    await raf.close();
  }
}

/// Corrects a data chunk that declares more audio than the file holds. Returns
/// the declared duration in seconds; null when nothing was missing.
Future<double?> repairTruncatedWav(String path) async {
  final raf = await File(path).open(mode: FileMode.append);
  try {
    final length = await raf.length();
    if (length <= kWavHeaderBytes) return null;
    await raf.setPosition(0);
    if (latin1.decode(await raf.read(4)) != 'RIFF') return null;
    final chunk = await _findData(raf, length);
    if (chunk == null) return null;
    final (:at, :size, :rate, :frameBytes) = chunk;
    final present = length - at - 8;
    if (size <= present || rate == 0 || frameBytes == 0) return null;
    final whole = present - present % frameBytes;
    await _writeUint32(raf, at + 4, whole);
    await _writeUint32(raf, 4, at + whole);
    await raf.flush();
    // Written to a pipe: length unknown.
    return size >= 0x7fff0000 ? null : size / frameBytes / rate;
  } finally {
    await raf.close();
  }
}

/// Offset of a data chunk that declares no bytes although some follow it.
Future<int?> _emptyFinalData(RandomAccessFile raf, int length) async {
  final data = await _findData(raf, length);
  return data != null && data.size == 0 && data.at + 8 < length
      ? data.at
      : null;
}

/// The data chunk, with the sample rate and frame size declared before it.
Future<({int at, int size, int rate, int frameBytes})?> _findData(
  RandomAccessFile raf,
  int length,
) async {
  var at = 12;
  var rate = 0;
  var frameBytes = 0;
  while (at + 8 <= length) {
    await raf.setPosition(at);
    final chunk = ByteData.sublistView(await raf.read(24));
    final size = chunk.getUint32(4, Endian.little);
    final id = latin1.decode(Uint8List.sublistView(chunk, 0, 4));
    if (id == 'data') {
      return (at: at, size: size, rate: rate, frameBytes: frameBytes);
    }
    if (id == 'fmt ' && chunk.lengthInBytes == 24) {
      rate = chunk.getUint32(12, Endian.little);
      frameBytes = chunk.getUint16(20, Endian.little);
    }
    at += 8 + size + (size & 1);
  }
  return null;
}

Future<void> _writeUint32(RandomAccessFile raf, int at, int value) async {
  await raf.setPosition(at);
  final bytes = Uint8List(4);
  ByteData.sublistView(bytes).setUint32(0, value, Endian.little);
  await raf.writeFrom(bytes);
}

/// Header of 16-bit PCM, the only encoding the app records.
Uint8List _header(int dataBytes, int sampleRate, int channels) {
  final bytes = Uint8List(kWavHeaderBytes);
  final d = ByteData.sublistView(bytes);
  void text(int at, String s) => bytes.setAll(at, latin1.encode(s));
  text(0, 'RIFF');
  d.setUint32(4, dataBytes + kWavHeaderBytes - 8, Endian.little);
  text(8, 'WAVEfmt ');
  d.setUint32(16, 16, Endian.little);
  d.setUint16(20, 1, Endian.little);
  d.setUint16(22, channels, Endian.little);
  d.setUint32(24, sampleRate, Endian.little);
  d.setUint32(28, sampleRate * channels * 2, Endian.little);
  d.setUint16(32, channels * 2, Endian.little);
  d.setUint16(34, 16, Endian.little);
  text(36, 'data');
  d.setUint32(40, dataBytes, Endian.little);
  return bytes;
}
