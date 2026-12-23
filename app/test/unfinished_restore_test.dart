import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart' show AlertDialog, TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_settings.dart';
import 'package:openphon/src/audio/wav_peek.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/data/library_archive.dart';
import 'package:openphon/src/data/library_backup.dart';
import 'package:path/path.dart' as p;

import 'support/fake_platforms.dart';
import 'support/fake_rust.dart';
import 'support/home_harness.dart';

/// Its copy never ends, as when the app is closed meanwhile.
class _EndlessFile implements File {
  @override
  Future<File> copy(String newPath) async {
    await File(newPath).writeAsString('half');
    return Completer<File>().future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Holds its first new entry until [gate] is completed.
class _HeldDatabase extends AppDatabase {
  _HeldDatabase() : super.forTesting(NativeDatabase.memory());
  final gate = Completer<void>();
  bool waiting = false;
  @override
  Future<int> addRecording(RecordingsCompanion entry) async {
    if (!waiting) {
      waiting = true;
      await gate.future;
    }
    return super.addRecording(entry);
  }
}

void main() {
  group('files', () {
    late Directory root;
    late Directory recordings;
    late AppDatabase db;
    late File wav;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('openphon_unfinished_');
      recordings = await Directory(p.join(root.path, 'recordings')).create();
      wav = await File(p.join(root.path, 'a.wav')).writeAsString('audio');
      db = AppDatabase.forTesting(NativeDatabase.memory());
    });
    tearDown(() async {
      await db.close();
      await root.delete(recursive: true);
    });

    RestorableRecording recording(String name, {File? audio, File? grid}) =>
        RestorableRecording(
          name: name,
          createdAt: DateTime.utc(2026),
          sampleRate: 16000,
          channels: 1,
          durationMs: 1000,
          settings: const AnalysisSettings(),
          wav: audio ?? wav,
          textGrid: grid,
        );
    Future<int> restore(List<RestorableRecording> all) => restoreLibraryArchive(
      archive: ValidatedLibraryArchive(root, all),
      database: db,
      libraryDirectory: root,
    );
    Future<void> clear() =>
        clearUnfinishedRestores(database: db, libraryDirectory: root);
    List<Directory> folders() =>
        recordings.listSync().whereType<Directory>().toList();
    List<String> names(Directory folder) =>
        [for (final f in folder.listSync()) p.basename(f.path)]..sort();

    /// Leaves the folder of a restore that was cut short.
    Future<Directory> cutShort() async {
      final before = folders().map((f) => f.path).toSet();
      unawaited(
        restore([
          recording('Señal', grid: wav),
          recording('second', audio: _EndlessFile()),
        ]),
      );
      bool started(Directory f) =>
          !before.contains(f.path) &&
          File(p.join(f.path, 'second.wav')).existsSync();
      while (!folders().any(started)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      return folders().firstWhere(started);
    }

    test('of a restore that was cut short are deleted', () async {
      final folder = await cutShort();
      expect(names(folder), containsAll(['Señal.wav', 'Señal.TextGrid']));
      await clear();
      expect(folder.existsSync(), isFalse);
      expect(recordings.existsSync(), isTrue);
    });

    test('of a finished restore are kept', () async {
      expect(await restore([recording('take', grid: wav)]), 1);
      final folder = folders().single;
      expect(names(folder), ['take.TextGrid', 'take.wav']);
      await clear();
      expect(names(folder), ['take.TextGrid', 'take.wav']);
    });

    test('of a restore closed after its last entry are kept', () async {
      final folder = await cutShort();
      await db.addRecording(
        RecordingsCompanion.insert(
          name: 'Señal',
          relativePath: p.join('recordings', p.basename(folder.path), 'S.wav'),
          createdAt: DateTime(2026),
          sampleRate: 16000,
        ),
      );
      for (var i = 0; i < 2; i++) {
        await clear();
        expect(names(folder), ['Señal.TextGrid', 'Señal.wav', 'second.wav']);
        await db.delete(db.recordings).go();
      }
    });

    test('that no restore wrote are kept', () async {
      final mixed = await cutShort();
      await wav.copy(p.join(mixed.path, 'only copy.wav'));
      // As the earlier versions left them.
      final unlisted = await Directory(
        p.join(recordings.path, 'restored_old'),
      ).create();
      await wav.copy(p.join(unlisted.path, 'take.wav'));
      final other = await (await cutShort()).rename(
        p.join(recordings.path, 'mine'),
      );
      await clear();
      for (final (folder, file) in [
        (mixed, 'only copy.wav'),
        (mixed, 'Señal.wav'),
        (unlisted, 'take.wav'),
        (other, 'Señal.wav'),
      ]) {
        expect(File(p.join(folder.path, file)).existsSync(), isTrue);
      }
    });
  });

  group('home', () {
    final home = HomeHarness();

    testWidgets('a restore waits until the start-up recovery ends', (
      tester,
    ) async {
      final held = _HeldDatabase();
      final zip = File(home.lib('out/backup.zip'));
      Directory(home.lib('tmp')).createSync();
      await tester.runAsync(() async {
        await home.db.close();
        final wav = await File(
          home.lib('out/take.wav'),
        ).writeAsBytes(silentWav(frames: 3200));
        await writeLibraryArchive(
          output: zip,
          items: [
            BackupItem(
              recording: Recording(
                id: 1,
                name: 'restored take',
                relativePath: 'recordings/take.wav',
                createdAt: DateTime(2026),
                durationMs: 200,
                sampleRate: 16000,
                channels: 1,
              ),
              wavPath: wav.path,
              stem: 'take',
            ),
          ],
          defaultSettings: const AnalysisSettings(),
          softwareVersion: 'test',
          probeWav: probeWavHeader,
          validateTextGrid: (_) async {},
          validatePitchEdits: (_) async {},
        );
        // A take to recover.
        await File(
          home.lib('recordings/rec_2026-12-22T10-00-00.000000.wav'),
        ).writeAsBytes(silentWav());
      });
      home.db = held;
      home.picker.pick = () => [XFile(zip.path)];
      await home.start(tester, platform: TargetPlatform.linux);
      await pumpUntil(tester, () => held.waiting);
      await home.menu(tester, 'Restore library backup…');
      await pumpUntil(
        tester,
        () => Directory(home.lib('tmp'))
            .listSync(recursive: true)
            .any((f) => p.basename(f.path) == 'audio.wav'),
      );
      for (var i = 0; i < 4; i++) {
        await home.settleIo(tester);
      }
      Iterable<Directory> folders() =>
          Directory(home.lib('recordings')).listSync().whereType<Directory>();
      expect(folders(), isEmpty);
      held.gate.complete();
      await home.waitFor(tester, 'restored take');
      await pumpUntil(
        tester,
        () => find.byType(AlertDialog).evaluate().isEmpty,
      );
      await tester.pumpAndSettle();
      expect(folders(), hasLength(1));
      expect(await home.rows(tester), hasLength(2));
      await home.finish(tester);
    });
  });
}
