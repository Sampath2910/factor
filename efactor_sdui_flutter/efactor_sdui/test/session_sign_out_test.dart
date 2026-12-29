import 'package:efactor_sdui/services/session_sign_out.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<String> calls;
  late Set<String> failing;

  SessionSignOutSteps recordingSteps() {
    void step(String name) {
      calls.add(name);
      if (failing.contains(name)) throw StateError('$name failed');
    }

    return SessionSignOutSteps(
      detachSharedLinks: () => step('sharedLinks'),
      stopFieldTracker: () => step('fieldTracker'),
      unregisterPush: (userId, token) async =>
          step('push:$userId:${token ?? ''}'),
      disconnectCloud: () async => step('cloud'),
      clearCaches: (userId, token) async =>
          step('caches:$userId:${token ?? ''}'),
    );
  }

  setUp(() {
    calls = <String>[];
    failing = <String>{};
    sessionSignOutStepsOverride = recordingSteps();
  });

  tearDown(() => sessionSignOutStepsOverride = null);

  Future<void> signOut({bool disconnectCloud = false}) => signOutSession(
        userId: 42,
        accessToken: 'tok',
        clearSession: () async => calls.add('session'),
        disconnectCloud: disconnectCloud,
      );

  test('runs every Logout step in order, push before the session is cleared',
      () async {
    await signOut();
    expect(calls, <String>[
      'sharedLinks',
      'fieldTracker',
      'push:42:tok',
      'caches:42:tok',
      'session',
    ]);
  });

  test('session expiry on the device UI also disconnects the cloud', () async {
    await signOut(disconnectCloud: true);
    expect(calls, <String>[
      'sharedLinks',
      'fieldTracker',
      'push:42:tok',
      'cloud',
      'caches:42:tok',
      'session',
    ]);
  });

  test('a failing step (e.g. push unregister with an expired token) does not '
      'stop the rest', () async {
    failing = {'push:42:tok', 'sharedLinks'};
    await signOut();
    expect(calls, contains('caches:42:tok'));
    expect(calls.last, 'session');
  });
}
