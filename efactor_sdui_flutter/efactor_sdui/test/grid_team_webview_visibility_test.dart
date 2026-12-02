import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:efactor_sdui/grid_sdui/grid_in_app_webview_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Professional Space / Team URL & visibility detection tests', () {
    test('Identifies Professional Space root and Team URLs correctly', () {
      final profRootUri = Uri.parse('https://efactor.tech/index.php/grid');
      final profTeamUri = Uri.parse('https://efactor.tech/grid/team');
      final profTeamSubUri = Uri.parse('https://efactor.tech/index.php/grid/team');
      final circleConnectUri = Uri.parse('https://efactor.tech/grid-chat');

      // Professional Space Root
      expect(GridInAppWebViewPage.isProfessionalSpaceRootUrl(profRootUri), isTrue);
      expect(GridInAppWebViewPage.isProfessionalSpaceRootUrl(circleConnectUri), isFalse);

      // Verify widget creation with various Professional Space and Team configurations
      final teamPage = GridInAppWebViewPage(
        uri: profTeamUri,
        title: 'Team',
        userId: 177,
        accessToken: 'test_token',
      );
      expect(teamPage.uri.path.contains('/team'), isTrue);

      final profSpacePage = GridInAppWebViewPage(
        uri: profTeamSubUri,
        title: 'Professional Space',
        userId: 177,
        accessToken: 'test_token',
      );
      expect(profSpacePage.uri.toString().contains('team'), isTrue);
    });

    test('isProfessionalSpaceExitUrl detects exit parameters', () {
      final exitUri1 = Uri.parse('https://efactor.tech/index.php/grid?app=exit');
      final exitUri2 = Uri.parse('https://efactor.tech/grid?app=exit');
      final normalUri = Uri.parse('https://efactor.tech/grid/team');

      expect(GridInAppWebViewPage.isProfessionalSpaceExitUrl(exitUri1), isTrue);
      expect(GridInAppWebViewPage.isProfessionalSpaceExitUrl(exitUri2), isTrue);
      expect(GridInAppWebViewPage.isProfessionalSpaceExitUrl(normalUri), isFalse);
    });

    test('revealSignal transitions trigger visibility state changes correctly', () {
      final revealSignal = ValueNotifier<bool>(false);
      final widget = GridInAppWebViewPage(
        uri: Uri.parse('https://efactor.tech/grid/team'),
        title: 'Team',
        revealSignal: revealSignal,
        userId: 177,
      );

      expect(widget.revealSignal, isNotNull);
      expect(widget.revealSignal!.value, isFalse);

      // Simulate revealing Team view
      revealSignal.value = true;
      expect(widget.revealSignal!.value, isTrue);

      // Simulate hiding Team view
      revealSignal.value = false;
      expect(widget.revealSignal!.value, isFalse);
    });

    test('connectivity transitions emit idempotent lost/restored events without reloading healthy WebView', () {
      final tracker = GridConnectivityTracker();
      tracker.seed(true);

      // 1. Connected -> Disconnected dispatches efactor-network-lost once.
      final lost = evaluateGridConnectivityChange(
        tracker,
        const <ConnectivityResult>[ConnectivityResult.none],
        isProfessionalSpace: true,
        isEffectiveVisible: true,
        error: null,
        showingSnapshot: false,
      );
      expect(lost.isConnected, isFalse);
      expect(lost.events, equals(const <String>['efactor-network-lost']));
      expect(lost.shouldForceVisible, isFalse);
      expect(lost.shouldReload, isFalse);

      // 2. Repeated identical offline update produces no duplicate event.
      final repeatLost = evaluateGridConnectivityChange(
        tracker,
        const <ConnectivityResult>[ConnectivityResult.none],
        isProfessionalSpace: true,
        isEffectiveVisible: true,
        error: null,
        showingSnapshot: false,
      );
      expect(repeatLost.events, isEmpty);
      expect(repeatLost.shouldReload, isFalse);

      // 3. Disconnected -> Connected dispatches efactor-network-restored + visible,
      // and never triggers _retry() on a healthy live page.
      final restored = evaluateGridConnectivityChange(
        tracker,
        const <ConnectivityResult>[ConnectivityResult.wifi],
        isProfessionalSpace: true,
        isEffectiveVisible: true,
        error: null,
        showingSnapshot: false,
      );
      expect(restored.isConnected, isTrue);
      expect(restored.events, equals(const <String>['efactor-network-restored']));
      expect(restored.shouldForceVisible, isTrue);
      expect(restored.shouldReload, isFalse);

      // 4. Switching between Wi-Fi and Mobile while connected emits no duplicate event.
      final wifiToMobile = evaluateGridConnectivityChange(
        tracker,
        const <ConnectivityResult>[ConnectivityResult.mobile],
        isProfessionalSpace: true,
        isEffectiveVisible: true,
        error: null,
        showingSnapshot: false,
      );
      expect(wifiToMobile.events, isEmpty);
      expect(wifiToMobile.shouldForceVisible, isFalse);
      expect(wifiToMobile.shouldReload, isFalse);

      // 5. Restoring when error/snapshot is shown triggers reload.
      tracker.update(const <ConnectivityResult>[ConnectivityResult.none]);
      final restoredFromError = evaluateGridConnectivityChange(
        tracker,
        const <ConnectivityResult>[ConnectivityResult.wifi],
        isProfessionalSpace: true,
        isEffectiveVisible: false,
        error: 'offline',
        showingSnapshot: false,
      );
      expect(restoredFromError.events, equals(const <String>['efactor-network-restored']));
      expect(restoredFromError.shouldForceVisible, isFalse);
      expect(restoredFromError.shouldReload, isTrue);
    });
  });
}
