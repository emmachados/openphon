import 'dart:io';

import 'package:flutter/services.dart' show PlatformException;

import '../../l10n/app_localizations.dart';
import '../data/library_archive.dart';
import '../data/wav_import.dart' show isUnsupportedEncodingError;

/// Message of [error] without its class name or paths inside the app. With
/// [l10n], known errors are given in the language of the app.
String errorText(Object error, [AppLocalizations? l10n]) {
  if (l10n != null && error is LibraryArchiveException) {
    return switch (error.problem) {
      ArchiveProblem.nothingReadable => l10n.backupNothingReadable,
      ArchiveProblem.notBackup => l10n.errorNotBackup,
      ArchiveProblem.newerVersion => l10n.errorNewerBackup,
      ArchiveProblem.damaged => l10n.errorDamagedBackup,
    };
  }
  final message = switch (error) {
    FormatException(:final message) => message,
    StateError(:final message) => message,
    PlatformException(:final message?) => message,
    FileSystemException(:final osError?) => osError.message,
    FileSystemException(:final message) => message,
    _ => '$error'.replaceFirst(_className, ''),
  }.replaceFirst(_path, '');
  if (l10n != null && _full.hasMatch(message)) return l10n.errorNoSpace;
  return (l10n == null ? null : _fromCore(message, l10n)) ?? message;
}

final _className = RegExp(r'^\w*(Exception|Error)(\(\d+\))?: ');
final _full = RegExp('No space left on device|disk is full');
final _path = RegExp(r'^(/|[A-Za-z]:[\\/]).*?: ');
final _tooLong = RegExp(r'about (\d+) min; openphon can open up to ~(\d+) min');
final _notWav = RegExp(
  '^(not a RIFF/WAVE file|missing (fmt|data) chunk|fmt chunk declares|'
  'float sample at frame)',
);

/// Messages of core/src/wav.rs and core/src/textgrid.rs.
String? _fromCore(String message, AppLocalizations l10n) {
  if (message.startsWith('TextGrid parse error')) return l10n.errorTextGrid;
  if (_notWav.hasMatch(message)) return l10n.errorWav;
  if (isUnsupportedEncodingError(message)) return l10n.errorWavFormat;
  if (_tooLong.firstMatch(message) case final m?) {
    return l10n.errorTooLong(m[1]!, m[2]!);
  }
  return null;
}
