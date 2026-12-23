import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../l10n/app_localizations.dart';
import 'storage_privacy.dart' show storageChannel;

/// Type that Android gives to unknown extensions, as in "take.wav (1)".
const _unknownType = 'application/octet-stream';

const wavFileType = XTypeGroup(
  label: 'WAV',
  extensions: ['wav'],
  mimeTypes: ['audio/x-wav', 'audio/wav', _unknownType],
  uniformTypeIdentifiers: ['com.microsoft.waveform-audio'],
);

XTypeGroup backupFileType(String label) => XTypeGroup(
  label: label,
  extensions: const ['zip'],
  mimeTypes: const ['application/zip', _unknownType],
  uniformTypeIdentifiers: const ['public.zip-archive'],
);

// iOS has no type identifier for TextGrid: the picker offers every document
// and the parser checks it.
const textGridFileType = XTypeGroup(
  label: 'TextGrid',
  extensions: ['TextGrid', 'textgrid'],
  uniformTypeIdentifiers: ['public.data'],
);

/// Runs [read] on a local copy of a picked document, which may be a provider
/// URI, and deletes the copy.
Future<T> withLocalDocument<T>(
  XFile file,
  Future<T> Function(String path) read,
) async {
  Directory? directory;
  try {
    final String path;
    try {
      directory = await (await getTemporaryDirectory()).createTemp(
        'openphon_import_',
      );
      path = p.join(directory.path, 'document${p.extension(file.name)}');
      await file.saveTo(path);
    } finally {
      await deletePickedCopies([file]);
    }
    return await read(path);
  } finally {
    await directory?.delete(recursive: true);
  }
}

/// One directory for each export: another app may still be reading the last.
Future<Directory> exportDirectory() async =>
    (await getTemporaryDirectory()).createTemp('openphon_export_');

/// Where the picker leaves copies that it never deletes: `<cache>/<uuid>/` on
/// Android, `<container>/tmp/<bundle>-Inbox/` on iOS. Null elsewhere.
Future<(Directory, RegExp)?> _pickerCopies() async {
  if (kIsWeb) return null;
  switch (defaultTargetPlatform) {
    case TargetPlatform.android:
      return (
        await getTemporaryDirectory(),
        RegExp(r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'),
      );
    case TargetPlatform.iOS:
      // The plugin names Library/Caches; the picker uses tmp beside Library.
      final caches = (await getTemporaryDirectory()).path;
      final library = p.dirname(caches);
      if (p.basename(library) != 'Library') return null;
      return (
        Directory(p.join(p.dirname(library), 'tmp')),
        RegExp(r'^[\w.-]+-Inbox$'),
      );
    default:
      return null;
  }
}

/// Deletes the picker's copies of [files] once read; originals are left alone.
Future<void> deletePickedCopies(List<XFile> files) async {
  final copies = await _pickerCopies();
  if (copies == null) return;
  final (root, folderName) = copies;
  for (final f in files) {
    final folder = File(f.path).parent;
    if (!folderName.hasMatch(p.basename(folder.path))) continue;
    try {
      // /var is a symbolic link on iOS.
      final parent = await folder.parent.resolveSymbolicLinks();
      if (parent != await root.resolveSymbolicLinks()) continue;
      await File(f.path).delete();
      if (await folder.list().isEmpty) await folder.delete();
    } on FileSystemException {
      // Retried at the next start.
    }
  }
}

/// Deletes the copies left by earlier exports, imports and pickers.
Future<void> clearTemporaryCopies() async {
  final temporary = await getTemporaryDirectory();
  await _deleteFolders(
    temporary,
    RegExp(r'^(openphon_(export|import)_.*|share_plus)$'),
  );
  if (await _pickerCopies() case (final root, final folderName)?) {
    await _deleteFolders(root, folderName);
  }
}

Future<void> _deleteFolders(Directory root, RegExp name) async {
  try {
    await for (final entry in root.list(followLinks: false)) {
      if (entry is! Directory || !name.hasMatch(p.basename(entry.path))) {
        continue;
      }
      try {
        await entry.delete(recursive: true);
      } on FileSystemException {
        // Retried at the next start.
      }
    }
  } on FileSystemException {
    // Nothing there.
  }
}

/// Runs [write] on an [exportDirectory], deleted if it fails.
Future<T> writeExport<T>(Future<T> Function(Directory folder) write) async {
  final folder = await exportDirectory();
  try {
    return await write(folder);
  } catch (_) {
    await folder.delete(recursive: true);
    rethrow;
  }
}

/// Deletes the export directory that holds [file].
Future<void> deleteExport(File file) async {
  final folder = file.parent;
  if (!p.basename(folder.path).startsWith('openphon_export_')) return;
  try {
    await folder.delete(recursive: true);
  } on FileSystemException {
    // Retried at the next start.
  }
}

/// Shares [files], all in one [exportDirectory], and deletes it. Android asks
/// first whether to save them, which its share sheet does not offer.
Future<void> shareFilesFrom(BuildContext context, List<XFile> files) async {
  final android = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  var beingRead = false;
  try {
    if (!context.mounted) return;
    if (android) {
      final save = await _askWhetherToSave(context);
      if (save == null || !context.mounted) return;
      if (save) return await _saveToDevice(context, files);
    }
    // The popover of the iPad needs an origin inside the view with room around
    // it: a point works for any width.
    final box = context.findRenderObject() as RenderBox;
    final origin = Rect.fromCenter(
      center: box.localToGlobal(box.size.center(Offset.zero)),
      width: 1,
      height: 1,
    );
    final result = await SharePlus.instance.share(
      ShareParams(files: files, sharePositionOrigin: origin),
    );
    // On Android the other app reads the plugin's own copy.
    beingRead = !android && result.status != ShareResultStatus.dismissed;
  } finally {
    if (!beingRead) await deleteExport(File(files.first.path));
  }
}

Future<bool?> _askWhetherToSave(BuildContext context) =>
    showModalBottomSheet<bool>(
      context: context,
      builder: (context) {
        final l10n = AppLocalizations.of(context)!;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.save_alt),
                title: Text(l10n.exportSave),
                onTap: () => Navigator.pop(context, true),
              ),
              ListTile(
                leading: const Icon(Icons.share),
                title: Text(l10n.exportShare),
                onTap: () => Navigator.pop(context, false),
              ),
            ],
          ),
        );
      },
    );

/// One system dialog for each file; it needs no permission.
Future<void> _saveToDevice(BuildContext context, List<XFile> files) async {
  final l10n = AppLocalizations.of(context)!;
  final messenger = ScaffoldMessenger.of(context);
  final saved = <String>[];
  for (final f in files) {
    final name = await storageChannel.invokeMethod<String>('saveDocument', {
      'path': f.path,
      'name': p.basename(f.path),
    });
    if (name == null) break;
    saved.add(name);
  }
  if (saved.isEmpty) return;
  messenger.showSnackBar(
    SnackBar(content: Text(l10n.filesSaved(saved.length, saved.join(', ')))),
  );
}
