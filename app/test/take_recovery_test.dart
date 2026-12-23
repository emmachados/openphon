import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/audio/wav_peek.dart';
import 'package:openphon/src/audio/wav_repair.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/data/take_recovery.dart';
import 'package:openphon/src/data/wav_import.dart';
import 'package:path/path.dart' as p;

import 'support/fake_rust.dart' show silentWav;

/// A picked file whose copy never ends, as when the app is closed meanwhile.
class _EndlessPick extends XFile {
  _EndlessPick(super.path);
  @override
  Future<void> saveTo(String path) async {
    File(path).writeAsBytesSync(silentWav().sublist(0, 1000));
    return Completer<void>().future;
  }
}

void main() {
  late Directory root;
  late Directory folder;
  late AppDatabase db;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('openphon_recovery_');
    folder = await Directory(p.join(root.path, 'recordings')).create();
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });
  tearDown(() async {
    await db.close();
    await root.delete(recursive: true);
  });

  File wav(String name) => File(p.join(folder.path, name));
  Uint8List samples(int bytes) =>
      Uint8List.fromList(List.generate(bytes, (i) => i % 251));
  Future<int> recover() =>
      recoverTakes(db: db, root: root, takeName: (_) => 'Recovered');

  test('a recovered take has the date of its start', () async {
    await wav('rec_2026-03-01T09-05-00.123456.wav').writeAsBytes(silentWav());
    await wav('rec_other.wav').writeAsBytes(silentWav());
    final written = DateTime(2026, 3, 1, 9, 45);
    await wav('rec_other.wav').setLastModified(written);
    final asked = <DateTime>[];
    await recoverTakes(
      db: db,
      root: root,
      takeName: (t) {
        asked.add(t);
        return 'Recovered';
      },
    );
    final began = DateTime(2026, 3, 1, 9, 5, 0, 123, 456);
    expect(asked, unorderedEquals([began, written]));
    final rows = await db.watchLibrary().first;
    expect(rows.map((r) => r.createdAt), [written, DateTime(2026, 3, 1, 9, 5)]);
  });

  group('header repair', () {
    test('44 zero bytes become a header; the audio is untouched', () async {
      final audio = samples(32000);
      final f = await wav('a.wav').writeAsBytes([...Uint8List(44), ...audio]);
      expect(
        await repairWavHeader(f.path, sampleRate: 16000, channels: 1),
        isTrue,
      );
      final bytes = await f.readAsBytes();
      expect(bytes.sublist(0, 44), silentWav(frames: 16000).sublist(0, 44));
      expect(bytes.sublist(44), audio);
      expect((await probeWavHeader(f.path)).durationS, 1);
      expect(await repairWavHeader(f.path, sampleRate: 48000), isFalse);
    });

    test('an empty data chunk gets its length', () async {
      final whole = silentWav(frames: 16000);
      final open = Uint8List.fromList(whole);
      ByteData.sublistView(open)
        ..setUint32(4, 0, Endian.little)
        ..setUint32(40, 0, Endian.little);
      final f = await wav('b.wav').writeAsBytes(open);
      expect(await repairWavHeader(f.path, sampleRate: 48000), isTrue);
      expect(await f.readAsBytes(), whole);
    });

    test('finished, foreign and empty files are left alone', () async {
      for (final bytes in <List<int>>[
        silentWav(),
        utf8.encode('not audio at all, but longer than forty-four bytes'),
        Uint8List(44),
        const [],
      ]) {
        final f = await wav('c.wav').writeAsBytes(bytes);
        expect(await repairWavHeader(f.path, sampleRate: 16000), isFalse);
        expect(await f.readAsBytes(), bytes);
      }
    });
  });

  group('incomplete files', () {
    test('of an unknown length are corrected without a warning', () async {
      final whole = silentWav();
      for (final size in [0xffffffff, 0x7fffeffe]) {
        final streamed = Uint8List.fromList(whole);
        ByteData.sublistView(streamed).setUint32(40, size, Endian.little);
        final f = await wav('s.wav').writeAsBytes(streamed);
        expect(await repairTruncatedWav(f.path), isNull);
        expect(await f.readAsBytes(), whole);
      }
    });

    test('are found behind other chunks', () async {
      final whole = silentWav();
      final list = [...ascii.encode('LIST'), 3, 0, 0, 0, 1, 2, 3, 0];
      final f = await wav('s.wav').writeAsBytes([
        ...whole.sublist(0, 36),
        ...list,
        ...whole.sublist(36, 44 + 1600),
      ]);
      expect(await repairTruncatedWav(f.path), 0.1);
      final fixed = ByteData.sublistView(await f.readAsBytes());
      expect(fixed.getUint32(36 + list.length + 4, Endian.little), 1600);
      expect(fixed.getUint32(4, Endian.little), fixed.lengthInBytes - 8);
    });

    test('are the only ones changed', () async {
      for (final bytes in <List<int>>[
        silentWav(),
        [...silentWav(), 1, 2, 3],
        utf8.encode('not audio at all, but longer than forty-four bytes'),
        const [],
      ]) {
        final f = await wav('c.wav').writeAsBytes(bytes);
        expect(await repairTruncatedWav(f.path), isNull);
        expect(await f.readAsBytes(), bytes);
      }
    });
  });

  group('recovery', () {
    test('the note of a running take gives its sample rate', () async {
      final f = await wav(
        'rec_2026-12-22T10-00-00.wav',
      ).writeAsBytes([...Uint8List(44), ...samples(16000 * 2 * 3)]);
      await noteTake(f.path, sampleRate: 16000, channels: 1);
      expect(await recover(), 1);
      final r = (await db.watchLibrary().first).single;
      expect((r.name, r.sampleRate, r.durationMs), ('Recovered', 16000, 3000));
      expect(folder.listSync().map((e) => p.basename(e.path)), [
        'rec_2026-12-22T10-00-00.wav',
      ]);
      expect(await recover(), 0);
    });

    test('listed, unreadable and empty files are not added', () async {
      await wav('known.wav').writeAsBytes(silentWav());
      await db.addRecording(
        RecordingsCompanion.insert(
          name: 'known',
          relativePath: p.join('recordings', 'known.wav'),
          createdAt: DateTime(2026),
          durationMs: const Value(100),
          sampleRate: 16000,
        ),
      );
      await wav('broken.wav').writeAsString('x' * 100);
      await wav('empty.wav').writeAsBytes(Uint8List(44));
      await wav('imported.wav').writeAsBytes(silentWav());
      expect(await recover(), 1);
      expect((await db.watchLibrary().first).map((r) => r.name).toSet(), {
        'known',
        'imported',
      });
      expect(wav('broken.wav').existsSync(), isTrue);
    });
  });

  test('an import cut short leaves neither a take nor its copy', () async {
    unawaited(
      importWav(
        _EndlessPick('interview.wav'),
        recordingsDir: folder,
        sanitizedStem: 'interview',
        probe: probeWavHeader,
      ),
    );
    while (folder.listSync().isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await wav('finished.wav').writeAsBytes(silentWav());
    expect(await recover(), 1);
    expect((await db.watchLibrary().first).single.name, 'finished');
    expect(folder.listSync().map((f) => p.basename(f.path)), ['finished.wav']);
  });

  test('an import avoids names whose annotations are still there', () async {
    await File(p.join(folder.path, 's01.TextGrid')).writeAsString('old');
    await File(p.join(folder.path, 's01 (2).pitchedits.csv')).writeAsString('');
    expect(p.basename(pickUniqueDestination(folder, 's01')), 's01 (3).wav');
  });
}
