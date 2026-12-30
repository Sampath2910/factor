import 'package:flutter/foundation.dart';

import 'app_cache_manager.dart';
import 'efactor_cloud_service.dart';
import 'field_tracker_integration.dart';
import 'grid_huddle_voip.dart';
import 'incoming_call_service.dart';
import 'shared_link_service.dart';

/// The steps of one sign-out. Replaced in tests.
class SessionSignOutSteps {
  const SessionSignOutSteps({
    required this.detachSharedLinks,
    required this.stopFieldTracker,
    required this.unregisterPush,
    required this.disconnectCloud,
    required this.clearCaches,
  });

  final void Function() detachSharedLinks;
  final void Function() stopFieldTracker;
  final Future<void> Function(int? userId, String? accessToken) unregisterPush;
  final Future<void> Function() disconnectCloud;
  final Future<void> Function(int? userId, String? accessToken) clearCaches;

  static final SessionSignOutSteps live = SessionSignOutSteps(
    detachSharedLinks: () => SharedLinkService.instance.detachSession(),
    stopFieldTracker: () => FieldTrackerIntegration.instance.stop(),
    unregisterPush: (userId, accessToken) async {
      // GRID huddle VoIP first, while the web session cookie still exists
      // (caches / cookies are cleared in a later step).
      await GridHuddleVoip.unregister();
      await IncomingCallService.instance.unregisterDeviceTokenOnLogout(
        userId: userId?.toString(),
        accessToken: accessToken,
      );
    },
    disconnectCloud: () => EfactorCloudService.instance.disconnect(),
    clearCaches: (userId, accessToken) => AppCacheManager.clearAllOnLogout(
      userId: userId,
      accessToken: accessToken,
    ),
  );
}

/// One sign-out for Logout and for every session-expiry path (a 401 whose
/// token refresh also failed), so an expired session cleans up exactly like
/// a Logout: shared-link session detached, GPS tracking stopped, push token
/// unregistered and deleted (no more pushes for that account on this phone),
/// caches cleared, then the session cleared.
///
/// Each step runs even if an earlier one fails. With an expired token the
/// server unregister can fail, but [IncomingCallService] always deletes the
/// local FCM token, so pushes stop either way.
@visibleForTesting
SessionSignOutSteps? sessionSignOutStepsOverride;

Future<void> signOutSession({
  required int? userId,
  required String? accessToken,
  required Future<void> Function() clearSession,
  bool disconnectCloud = false,
}) async {
  final steps = sessionSignOutStepsOverride ?? SessionSignOutSteps.live;

  Future<void> run(String name, Future<void> Function() step) async {
    try {
      await step();
    } catch (e) {
      debugPrint('[SignOut] $name failed: $e');
    }
  }

  await run('shared links', () async => steps.detachSharedLinks());
  await run('field tracker', () async => steps.stopFieldTracker());
  await run('push', () => steps.unregisterPush(userId, accessToken));
  if (disconnectCloud) {
    await run('cloud', steps.disconnectCloud);
  }
  await run('caches', () => steps.clearCaches(userId, accessToken));
  await run('session', clearSession);
}
