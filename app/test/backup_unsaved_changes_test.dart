import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/audio/playback_service.dart';
import 'package:openphon/src/ui/analysis/tier_view.dart';

import 'analysis_harness.dart' hide FakeSound;
import 'support/fake_platforms.dart';
import 'support/fake_rust.dart';
import 'support/home_harness.dart';

class _Session extends AnalysisController {
  _Session(super.recording) : super(trackLoader: FakeTrackLoader());

  final _playback = FakePlayback();
  @override
  PlaybackService get playback => _playback;
  @override
  void requestEnvelope(int buckets) {}
  @override
  void requestSpectrogram(int px) {}
}

const _title = 'Unsaved changes are not in the backup';

void main() {
  final home = HomeHarness();
  setUpAll(() => rootBundle.loadString('pubspec.yaml'));

  late _Session session;

  File grid(String name) => File(home.lib('recordings/$name.TextGrid'));
  File draft(String name) => File(home.lib('recordings/$name.draft.TextGrid'));
  bool shown(String text) => find.textContaining(text).evaluate().isNotEmpty;

  Future<void> start(WidgetTester tester, {String language = 'en'}) async {
    home.bridge
      ..loadSound = ((_) => FakeSound())
      ..readTextGrid = ((path) =>
          textGrid(['phones'], label: File(path).readAsStringSync()))
      ..writeTextGrid = ((path, data) =>
          File(path).writeAsStringSync(data.tiers.single.texts.single));
    home.picker.saveTo = home.lib('out/backup.zip');
    await home.start(
      tester,
      size: const Size(1400, 900),
      language: language,
      platform: TargetPlatform.linux,
      controller: (r) => session = _Session(r),
    );
  }

  Future<void> add(WidgetTester tester, String name) =>
      home.add(tester, name, wav: silentWav(frames: 16000), grid: 'a');

  testWidgets('the recordings with a draft are named before the backup is '
      'saved', (tester) async {
    await add(tester, 'take');
    await add(tester, 'other');
    draft('take').writeAsStringSync('an hour of work');
    for (final answer in ['Cancel', 'Continue']) {
      await start(tester);
      await home.menu(tester, 'Back up library…');
      await home.waitFor(tester, _title);
      expect(shown('To recover them, open each recording:\n\ntake'), isTrue);
      expect(shown('could not be read'), isFalse);
      await tester.tap(find.text(answer));
      if (answer == 'Continue') {
        await home.waitFor(tester, 'Backed up 2 recordings');
      }
      await tester.pumpAndSettle();
      expect(File(home.picker.saveTo!).existsSync(), answer == 'Continue');
      expect(draft('take').readAsStringSync(), 'an hour of work');
      await home.finish(tester);
    }
  });

  testWidgets('drafts are named after what could not be read', (tester) async {
    await add(tester, 'take');
    await add(tester, 'gone');
    File(home.lib('recordings/gone.wav')).deleteSync();
    draft('take').writeAsStringSync('an hour of work');
    await start(tester, language: 'es');
    await home.menu(tester, 'Hacer copia de seguridad…');
    await home.waitFor(tester, 'Faltan grabaciones en la copia de seguridad');
    expect(
      find.text(
        'Estas no se han podido leer:\n\ngone (audio)\n\n'
        'Los cambios sin guardar en la anotación de estas grabaciones no '
        'están en la copia de seguridad. Para recuperarlos, abra cada '
        'grabación:\n\ntake',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    await home.finish(tester);
  });

  testWidgets('the open recording is saved and not named', (tester) async {
    await add(tester, 'take');
    await start(tester);
    await tester.tap(find.text('take'));
    await pumpUntil(
      tester,
      () => find.byType(TierView).evaluate().isNotEmpty && session.pitchReady,
    );
    session.annotationSetLabel(0, 0, false, 'casa');
    await tester.pump(AnalysisController.draftDelay);
    await home.settleIo(tester);
    expect(draft('take').existsSync(), isTrue);
    await home.menu(tester, 'Back up library…');
    await home.waitFor(tester, 'Backed up 1 recording');
    expect(shown(_title), isFalse);
    expect(grid('take').readAsStringSync(), 'casa');
    await home.finish(tester);
  });
}
