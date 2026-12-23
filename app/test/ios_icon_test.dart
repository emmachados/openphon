import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the iOS icon is the one of openphon', (tester) async {
    Future<Uint8List> pixels(String path) async {
      final image = await decodeImageFromList(await File(path).readAsBytes());
      return (await image.toByteData())!.buffer.asUint8List();
    }

    const icons = 'ios/Runner/Assets.xcassets/AppIcon.appiconset';
    await tester.runAsync(() async {
      final ours = await pixels('assets/icon/icon.png');
      final ios = await pixels('$icons/Icon-App-1024x1024@1x.png');
      expect(ios, hasLength(ours.length));
      var most = 0;
      for (var i = 0; i < ours.length; i++) {
        final off = (ours[i] - ios[i]).abs();
        if (off > most) most = off;
      }
      expect(most, lessThan(8));
    });
  });
}
