import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_settings.dart';
import 'package:openphon/src/audio/recorder_service.dart'
    show findSiblingTextGrid;
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/data/library_archive.dart';
import 'package:openphon/src/data/library_backup.dart';
import 'package:openphon/src/data/wav_import.dart';
import 'package:path/path.dart' as p;

class _FailingDatabase extends AppDatabase {
  _FailingDatabase() : super.forTesting(NativeDatabase.memory());
  int inserts = 0;
  @override
  Future<int> addRecording(RecordingsCompanion entry) {
    if (++inserts == 2) {
      throw const FileSystemException('simulated database failure');
    }
    return super.addRecording(entry);
  }
}

class _FailingCopyFile implements File {
  @override
  Future<File> copy(String newPath) async {
    await File(newPath).writeAsString('incomplete replacement');
    throw const FileSystemException('simulated copy failure');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FaultyFileHandle extends FileHandle {
  _FaultyFileHandle(
    super.path, {
    required super.mode,
    this.failRead = false,
    this.failWrite = false,
    this.failClose = false,
  });

  final bool failRead;
  final bool failWrite;
  final bool failClose;
  int closeCalls = 0;
  int writeCalls = 0;

  @override
  int readInto(Uint8List buffer, [int? length]) {
    if (failRead) throw const FileSystemException('simulated read failure');
    return super.readInto(buffer, length);
  }

  @override
  void writeFromSync(List<int> buffer, [int start = 0, int? end]) {
    writeCalls++;
    if (failWrite) throw const FileSystemException('simulated write failure');
    super.writeFromSync(buffer, start, end);
  }

  @override
  Future<void> close() async {
    closeCalls++;
    await super.close();
    if (failClose) throw const FileSystemException('simulated close failure');
  }
}

TypeMatcher<LibraryArchiveException> problem(ArchiveProblem problem) =>
    isA<LibraryArchiveException>().having((e) => e.problem, 'problem', problem);

void main() {
  late Directory tmp;
  late File backup;
  late List<BackupItem> items;
  const settings = AnalysisSettings(pitchFloorHz: 150, pitchCeilingHz: 450);
  final created = DateTime.utc(2026, 3, 4, 5, 6);

  Future<WavProbe> probeWav(String path) async {
    if (await File(path).readAsString() != 'WAV bytes') {
      throw const FormatException('Unrecognised WAV.');
    }
    return const WavProbe(sampleRate: 48000, channels: 1, durationS: 1);
  }

  Future<void> validateTextGrid(String path) async {
    if (await File(path).readAsString() != 'TextGrid bytes') {
      throw const FormatException('Unrecognised TextGrid.');
    }
  }

  Future<void> validatePitchEdits(String path) async {
    if (await File(path).readAsString() != 'pitch correction bytes') {
      throw const FormatException('Unrecognised pitch corrections.');
    }
  }

  Future<void> create({File? output, List<BackupItem>? sourceItems}) =>
      writeLibraryArchive(
        output: output ?? backup,
        items: sourceItems ?? items,
        defaultSettings: const AnalysisSettings(formantCeilingHz: 5000),
        softwareVersion: '0.1.0+4',
        probeWav: probeWav,
        validateTextGrid: validateTextGrid,
        validatePitchEdits: validatePitchEdits,
      );

  Future<ValidatedLibraryArchive> validate() => validateLibraryArchive(
    input: backup,
    temporaryDirectory: tmp,
    probeWav: probeWav,
    validateTextGrid: validateTextGrid,
    validatePitchEdits: validatePitchEdits,
  );

  Future<void> rewrite(void Function(Archive archive) edit) async {
    final archive = ZipDecoder().decodeBytes(await backup.readAsBytes());
    edit(archive);
    await backup.writeAsBytes(ZipEncoder().encode(archive));
  }

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('openphon_archive_test_');
    backup = File('${tmp.path}/library.zip');
    final wav = await File('${tmp.path}/audio.wav').writeAsString('WAV bytes');
    final grid = await File(
      '${tmp.path}/audio.TextGrid',
    ).writeAsString('TextGrid bytes');
    final edits = await File(
      '${tmp.path}/audio.pitchedits.csv',
    ).writeAsString('pitch correction bytes');
    items = [
      BackupItem(
        recording: Recording(
          id: 1,
          name: 'name, with / symbols',
          relativePath: 'recordings/audio.wav',
          createdAt: created,
          durationMs: 1000,
          sampleRate: 48000,
          channels: 1,
          analysisSettingsJson: settings.toJson(),
        ),
        wavPath: wav.path,
        gridPath: grid.path,
        editsPath: edits.path,
        stem: 'unused',
      ),
      BackupItem(
        recording: Recording(
          id: 2,
          name: 'defaults',
          relativePath: 'recordings/other.wav',
          createdAt: created,
          durationMs: 1000,
          sampleRate: 48000,
          channels: 1,
        ),
        wavPath: wav.path,
        stem: 'other',
      ),
    ];
    await create();
  });

  tearDown(() async => tmp.delete(recursive: true));

  test(
    'desktop publication preserves an earlier backup after a partial copy',
    () async {
      final original = await backup.readAsBytes();
      await expectLater(
        publishLibraryArchive(source: _FailingCopyFile(), destination: backup),
        throwsA(
          isA<FileSystemException>().having(
            (error) => error.message,
            'message',
            'simulated copy failure',
          ),
        ),
      );
      expect(await backup.readAsBytes(), original);
      expect(tmp.listSync().whereType<Directory>(), isEmpty);
      final replacement = await File(
        '${tmp.path}/replacement.zip',
      ).writeAsString('complete replacement');
      await publishLibraryArchive(source: replacement, destination: backup);
      expect(await backup.readAsString(), 'complete replacement');
      expect(await replacement.readAsString(), 'complete replacement');
      expect(tmp.listSync().whereType<Directory>(), isEmpty);
    },
  );

  for (final failure in ['read', 'write', 'close']) {
    test('a $failure failure keeps the error and the backup', () async {
      final original = await backup.readAsBytes();
      final handles = <_FaultyFileHandle>[];
      await expectLater(
        writeLibraryArchive(
          output: backup,
          items: [items.first],
          defaultSettings: const AnalysisSettings(),
          softwareVersion: 'test',
          probeWav: probeWav,
          validateTextGrid: validateTextGrid,
          validatePitchEdits: validatePitchEdits,
          openArchiveFile: (path, mode) {
            final handle = _FaultyFileHandle(
              path,
              mode: mode,
              failRead: mode == FileAccess.read && failure == 'read',
              failWrite: mode == FileAccess.write && failure == 'write',
              // A second failure, which must not replace the first.
              failClose: mode == FileAccess.write || failure == 'read',
            );
            handles.add(handle);
            return handle;
          },
        ),
        throwsA(
          isA<FileSystemException>().having(
            (error) => error.message,
            'message',
            'simulated $failure failure',
          ),
        ),
      );
      expect(handles, hasLength(greaterThanOrEqualTo(2)));
      expect(handles.every((handle) => !handle.isOpen), isTrue);
      expect(handles.every((handle) => handle.closeCalls == 1), isTrue);
      if (failure == 'write') expect(handles.first.writeCalls, 1);
      expect(await backup.readAsBytes(), original);
      expect(tmp.listSync().whereType<Directory>(), isEmpty);
    });
  }

  test('without one readable recording an earlier backup is kept', () async {
    final original = await backup.readAsBytes();
    await File(items.first.wavPath).writeAsString('malformed');
    await expectLater(
      create(sourceItems: [items.first]),
      throwsA(
        isA<LibraryArchiveException>()
            .having(
              (error) => error.message,
              'message',
              contains('Invalid WAV for name, with / symbols:'),
            )
            .having(
              (error) => error.problem,
              'problem',
              ArchiveProblem.nothingReadable,
            ),
      ),
    );
    expect(await backup.readAsBytes(), original);
    expect(tmp.listSync().whereType<Directory>(), isEmpty);
  });

  for (final content in ['TextGrid', 'pitch corrections', 'settings', 'WAV']) {
    test('unreadable $content cost nothing but themselves', () async {
      var first = items.first;
      switch (content) {
        case 'WAV':
          first = BackupItem(
            recording: first.recording,
            wavPath: '${tmp.path}/missing.wav',
            stem: first.stem,
          );
        case 'TextGrid':
          await File(first.gridPath!).writeAsString('malformed');
        case 'pitch corrections':
          await File(first.editsPath!).writeAsString('malformed');
        default:
          first = BackupItem(
            recording: first.recording.copyWith(
              analysisSettingsJson: const Value('{"pitchFloorHz":-1}'),
            ),
            wavPath: first.wavPath,
            gridPath: first.gridPath,
            editsPath: first.editsPath,
            stem: first.stem,
          );
      }
      final leftOut = await writeLibraryArchive(
        output: backup,
        items: [first, items.last],
        defaultSettings: const AnalysisSettings(),
        softwareVersion: 'test',
        probeWav: probeWav,
        validateTextGrid: validateTextGrid,
        validatePitchEdits: validatePitchEdits,
      );
      expect(leftOut.single.recording.name, first.recording.name);
      expect(leftOut.single.part, switch (content) {
        'WAV' => BackupPart.audio,
        'TextGrid' => BackupPart.textGrid,
        'pitch corrections' => BackupPart.pitchEdits,
        _ => BackupPart.settings,
      });
      expect('${leftOut.single.error}', contains('name, with / symbols'));
      final archive = await validateLibraryArchive(
        input: backup,
        temporaryDirectory: tmp,
        probeWav: probeWav,
        validateTextGrid: validateTextGrid,
        validatePitchEdits: validatePitchEdits,
      );
      expect(archive.recordings.map((r) => r.name), [
        if (content != 'WAV') first.recording.name,
        items.last.recording.name,
      ]);
      if (content != 'WAV') {
        final r = archive.recordings.first;
        expect(r.textGrid == null, content == 'TextGrid');
        expect(r.pitchEdits == null, content == 'pitch corrections');
      }
      await archive.dispose();
    });
  }

  test('the format comes from the audio', () async {
    final stale = BackupItem(
      recording: items.last.recording.copyWith(
        sampleRate: 16000,
        channels: 2,
        durationMs: const Value(2000),
      ),
      wavPath: items.last.wavPath,
      stem: 'defaults',
    );
    await create(sourceItems: [stale]);
    final archive = await validateLibraryArchive(
      input: backup,
      temporaryDirectory: tmp,
      probeWav: probeWav,
      validateTextGrid: validateTextGrid,
      validatePitchEdits: validatePitchEdits,
    );
    final actual = await probeWav(items.last.wavPath);
    final r = archive.recordings.single;
    expect((r.sampleRate, r.channels), (actual.sampleRate, actual.channels));
    expect(r.durationMs, (actual.durationS * 1000).round());
    await archive.dispose();
  });

  test('validation and archived bytes use the staged snapshot', () async {
    final source = items.first.wavPath;
    await writeLibraryArchive(
      output: backup,
      items: [items.first],
      defaultSettings: const AnalysisSettings(),
      softwareVersion: 'test',
      probeWav: (path) async {
        expect(path, isNot(source));
        expect(path, contains('.openphon_backup_'));
        await File(source).writeAsString('changed after snapshot');
        return probeWav(path);
      },
      validateTextGrid: validateTextGrid,
      validatePitchEdits: validatePitchEdits,
    );
    final validated = await validate();
    try {
      expect(await validated.recordings.single.wav.readAsString(), 'WAV bytes');
      expect(await File(source).readAsString(), 'changed after snapshot');
    } finally {
      await validated.dispose();
    }
  });

  test(
    'backup restores settings, names, dates, and sidecars without overwriting',
    () async {
      final validated = await validate();
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final library = await Directory('${tmp.path}/library').create();
      final existing = await File(
        '${library.path}/existing.wav',
      ).writeAsString('original');
      await db.addRecording(
        RecordingsCompanion.insert(
          name: 'name, with / symbols',
          relativePath: 'existing.wav',
          createdAt: created,
          sampleRate: 48000,
        ),
      );
      try {
        expect(
          await restoreLibraryArchive(
            archive: validated,
            database: db,
            libraryDirectory: library,
          ),
          2,
        );
        expect(
          await restoreLibraryArchive(
            archive: validated,
            database: db,
            libraryDirectory: library,
          ),
          2,
        );
        final rows = await db.watchLibrary().first;
        expect(rows.length, 5);
        expect(rows.map((r) => r.relativePath).toSet().length, 5);
        expect(await existing.readAsString(), 'original');
        final restored = rows.where((r) => r.relativePath != 'existing.wav');
        for (final r in restored) {
          expect(r.createdAt.isAtSameMomentAs(created), isTrue);
          final s = AnalysisSettings.fromJson(r.analysisSettingsJson!);
          if (r.name == 'defaults') {
            expect(s.formantCeilingHz, 5000);
          } else {
            expect(s.pitchFloorHz, 150);
            expect(s.pitchCeilingHz, 450);
            final stem = '${library.path}/${r.relativePath}'.replaceFirst(
              RegExp(r'\.wav$'),
              '',
            );
            expect(
              await File('$stem.TextGrid').readAsString(),
              'TextGrid bytes',
            );
            expect(
              await File('$stem.pitchedits.csv').readAsString(),
              'pitch correction bytes',
            );
          }
        }
      } finally {
        await validated.dispose();
        await db.close();
      }
    },
  );

  test('damaged content is rejected before restoring', () async {
    await rewrite(
      (archive) => archive.add(
        ArchiveFile.string('recordings/1/audio.wav', 'bad bytes'),
      ),
    );
    await expectLater(validate(), throwsA(problem(ArchiveProblem.damaged)));
    expect(
      tmp.listSync().whereType<Directory>().where(
        (d) => d.path.contains('openphon_restore_'),
      ),
      isEmpty,
    );
  });

  test('unsafe paths and unexpected files are rejected', () async {
    await rewrite(
      (archive) => archive.add(ArchiveFile.string('../outside.txt', 'bad')),
    );
    await expectLater(validate(), throwsA(isA<FormatException>()));
    expect(File('${tmp.parent.path}/outside.txt').existsSync(), isFalse);
  });

  test('other files and damaged backups are told apart', () async {
    final whole = await backup.readAsBytes();
    for (final bytes in [
      utf8.encode('not a zip'),
      whole.sublist(0, whole.length ~/ 2),
      const <int>[],
      ZipEncoder().encode(Archive()..add(ArchiveFile.string('a.txt', 'a'))),
    ]) {
      await backup.writeAsBytes(bytes);
      await expectLater(validate(), throwsA(problem(ArchiveProblem.notBackup)));
    }
  });

  test('restored files are named after their recordings', () async {
    BackupItem named(String name) => BackupItem(
      recording: items.last.recording.copyWith(name: name),
      wavPath: items.last.wavPath,
      gridPath: items.first.gridPath,
      stem: 'unused',
    );
    final long = 'ñ' * 300;
    await create(
      sourceItems: [
        for (final name in ['Ana 1', 'ana 1', 'a/b\n?', '', 'v1.2', long])
          named(name),
      ],
    );
    final validated = await validate();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final library = await Directory('${tmp.path}/library').create();
    try {
      await restoreLibraryArchive(
        archive: validated,
        database: db,
        libraryDirectory: library,
      );
      final rows = await db.watchLibrary().first;
      expect(
        {for (final r in rows) r.name: p.basename(r.relativePath)},
        {
          'Ana 1': 'Ana 1.wav',
          'ana 1': 'ana 1 (2).wav',
          'a/b\n?': 'a-b -.wav',
          '': 'recording.wav',
          'v1.2': 'v1.2.wav',
          long: '${'ñ' * 50}.wav',
        },
      );
      for (final r in rows) {
        final wav = p.join(library.path, r.relativePath);
        expect(File(wav).existsSync(), isTrue);
        expect(await findSiblingTextGrid(wav), isNotNull);
      }
    } finally {
      await validated.dispose();
      await db.close();
    }
  });

  test('recordings already in the library can be left out', () async {
    final validated = await validate();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final library = await Directory('${tmp.path}/library').create();
    Future<Set<RestorableRecording>> repeated() => alreadyInLibrary(
      archive: validated,
      database: db,
      libraryDirectory: library,
    );
    Future<void> add(String file, String? content) async {
      if (content != null) {
        await File('${library.path}/$file').writeAsString(content);
      }
      await db.addRecording(
        RecordingsCompanion.insert(
          name: 'renamed',
          relativePath: file,
          createdAt: DateTime(2020),
          sampleRate: 48000,
        ),
      );
    }

    try {
      expect(await repeated(), isEmpty);
      await add('gone.wav', null);
      await add('same length.wav', 'wav BYTES');
      expect(await repeated(), isEmpty);
      await add('same.wav', 'WAV bytes');
      expect(await repeated(), validated.recordings.toSet());
      expect(
        await restoreLibraryArchive(
          archive: validated,
          database: db,
          libraryDirectory: library,
          except: {validated.recordings.first},
        ),
        1,
      );
      final names = (await db.watchLibrary().first).map((r) => r.name);
      expect(names.where((n) => n == 'defaults'), hasLength(1));
      expect(names, isNot(contains('name, with / symbols')));
    } finally {
      await validated.dispose();
      await db.close();
    }
  });

  test('future schema and invalid pitch range are rejected', () async {
    await rewrite((archive) {
      final manifest =
          jsonDecode(utf8.decode(archive.find('manifest.json')!.content))
              as Map<String, dynamic>;
      manifest['version'] = 2;
      archive.add(ArchiveFile.string('manifest.json', jsonEncode(manifest)));
    });
    await expectLater(
      validate(),
      throwsA(problem(ArchiveProblem.newerVersion)),
    );
    await rewrite((archive) {
      final manifest =
          jsonDecode(utf8.decode(archive.find('manifest.json')!.content))
              as Map<String, dynamic>;
      manifest['version'] = 1;
      manifest['recordings'][0]['analysis_settings']['pitchCeilingHz'] = 100;
      archive.add(ArchiveFile.string('manifest.json', jsonEncode(manifest)));
    });
    await expectLater(validate(), throwsA(isA<FormatException>()));
  });

  test('the bandwidth filter is restored, off in older backups', () async {
    Future<bool> restored(Object? Function(Map settings) edit) async {
      await create();
      await rewrite((archive) {
        final manifest =
            jsonDecode(utf8.decode(archive.find('manifest.json')!.content))
                as Map<String, dynamic>;
        edit(manifest['recordings'][0]['analysis_settings'] as Map);
        archive.add(ArchiveFile.string('manifest.json', jsonEncode(manifest)));
      });
      final validated = await validate();
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final library = await tmp.createTemp('library');
      try {
        await restoreLibraryArchive(
          archive: validated,
          database: db,
          libraryDirectory: library,
        );
        final row = (await db.watchLibrary().first).singleWhere(
          (r) => r.name == 'name, with / symbols',
        );
        return AnalysisSettings.fromJson(
          row.analysisSettingsJson!,
          strict: true,
        ).formantBandwidthFilter;
      } finally {
        await db.close();
        await validated.dispose();
      }
    }

    expect(await restored((s) => s['formantBandwidthFilter']), isFalse);
    expect(await restored((s) => s['formantBandwidthFilter'] = true), isTrue);
    expect(await restored((s) => s.remove('formantBandwidthFilter')), isFalse);
    await expectLater(
      restored((s) => s['formantBandwidthFilter'] = 'yes'),
      throwsFormatException,
    );
  });

  test('a database failure undoes the restore', () async {
    final validated = await validate();
    final db = _FailingDatabase();
    final library = await Directory('${tmp.path}/library').create();
    final recordings = await Directory('${library.path}/recordings').create();
    final existing = await File(
      '${recordings.path}/keep.wav',
    ).writeAsString('keep');
    try {
      await expectLater(
        restoreLibraryArchive(
          archive: validated,
          database: db,
          libraryDirectory: library,
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(await db.watchLibrary().first, isEmpty);
      expect(recordings.listSync().map((f) => f.path), [existing.path]);
      expect(await existing.readAsString(), 'keep');
    } finally {
      await validated.dispose();
      await db.close();
    }
  });
}
