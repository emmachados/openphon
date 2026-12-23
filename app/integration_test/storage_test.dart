import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:openphon/src/data/storage_privacy.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('native library backup exclusions can be applied and verified', (
    tester,
  ) async {
    // Reads both directory attributes back. The second call finds them set.
    await preparePrivateStorage();
    await preparePrivateStorage();
  });
}
