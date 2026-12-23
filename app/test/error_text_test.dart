import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/l10n/app_localizations_es.dart';
import 'package:openphon/src/ui/error_text.dart';

void main() {
  final es = AppLocalizationsEs();

  test('neither class names nor internal paths are shown', () {
    const path = '/data/user/0/app.openphon.openphon/cache/a: b/document.bin';
    for (final (error, shown) in <(Object, String)>[
      (const FormatException('torn'), 'torn'),
      (StateError('read-only'), 'read-only'),
      (Exception('no space'), 'no space'),
      ('SqliteException(26): not a database', 'not a database'),
      ('Tier: bad', 'Tier: bad'),
      (PlatformException(code: 'record', message: 'ENOSPC'), 'ENOSPC'),
      (
        const FileSystemException(
          'Cannot open file',
          path,
          OSError('No such file or directory', 2),
        ),
        'No such file or directory',
      ),
      (const FileSystemException('Closed', path), 'Closed'),
      ('/cache/document.bin: expected a number', 'expected a number'),
      (r'C:\Users\x\take.wav: expected a number', 'expected a number'),
    ]) {
      expect(errorText(error), shown);
    }
  });

  test('a full disk is reported in both languages', () {
    for (final error in <Object>[
      PlatformException(
        code: 'save_failed',
        message: 'fsync failed: ENOSPC (No space left on device)',
      ),
      const FileSystemException(
        'Cannot copy file',
        '/data/a.wav',
        OSError('No space left on device', 28),
      ),
      'SqliteException(13): database or disk is full',
    ]) {
      expect(errorText(error, es), es.errorNoSpace);
    }
  });

  test('errors of the core are translated', () {
    for (final (error, shown) in [
      ('/x.bin: TextGrid parse error: not an ooTextFile', es.errorTextGrid),
      ('/x.wav: not a RIFF/WAVE file', es.errorWav),
      ('/x.wav: missing data chunk', es.errorWav),
      ('/x.wav: fmt chunk declares zero channels', es.errorWav),
      ('/x.wav: float sample at frame 3 is NaN or infinite', es.errorWav),
      (
        '/x.wav: unsupported audio format tag 85 (PCM or IEEE float)',
        es.errorWavFormat,
      ),
      (
        '/x.wav: unsupported bit depth 8 (16/24/32 PCM or 32 float)',
        es.errorWavFormat,
      ),
      (
        '/x.wav: recording is about 40 min; openphon can open up to ~37 min at '
            'this sample rate. Trim the file and retry',
        'Dura 40 min. openphon puede abrir hasta 37 min con esta frecuencia '
            'de muestreo.',
      ),
      ('/x.wav: something else', 'something else'),
    ]) {
      expect(errorText(error, es), shown);
    }
  });

  test('the phrases looked for are the ones the core writes', () {
    String core(String file) => File('../core/src/$file').readAsStringSync();
    for (final phrase in [
      'not a RIFF/WAVE file',
      'missing fmt chunk',
      'missing data chunk',
      'fmt chunk declares',
      'float sample at frame',
      'unsupported audio format tag',
      'unsupported bit depth',
      'is about {minutes} min; openphon can open up to',
    ]) {
      expect(core('wav.rs'), contains(phrase));
    }
    expect(core('textgrid.rs'), contains('"TextGrid parse error: {}"'));
  });
}
