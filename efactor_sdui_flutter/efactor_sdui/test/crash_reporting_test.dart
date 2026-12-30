import 'package:efactor_sdui/services/crash_reporting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('collection is off outside release builds (tests run in debug)', () {
    expect(CrashReporting.collectionEnabled, isFalse);
  });

  test('without Firebase, init fails quietly and the app keeps running',
      () async {
    // No Firebase in unit tests: initializeApp throws. init() must swallow
    // it and leave the error handlers untouched.
    await CrashReporting.init();
    expect(CrashReporting.isInstalled, isFalse);
  });
}
