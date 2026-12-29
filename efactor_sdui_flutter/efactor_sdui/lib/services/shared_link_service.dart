import 'dart:async';

import 'package:app_links/app_links.dart';

import '../grid_sdui/grid_in_app_webview_page.dart';
import '../grid_sdui/grid_schema_repository.dart';
import 'json_http.dart';
import 'push_notification_bootstrap.dart';

/// Opens Grid-One (Professional Space) and Grid-Chat (Circle Connect) links
/// shared outside the app (Android App Links / iOS Universal Links).
///
/// Which domain and paths open the app is decided by the platform setup
/// (AndroidManifest intent filter + iOS associated domains) and verified by
/// the site's assetlinks.json / apple-app-site-association. This service
/// holds no domain or path list of its own: every web link the platform
/// hands over is opened in the existing in-app Grid WebView.
///
/// - Custom schemes (e.g. the Alexa OAuth callback) are ignored here; they
///   belong to their own handlers.
/// - A link that arrives before sign-in waits until the session is attached.
/// - On a cold start the link also waits for Firebase.initializeApp() (the
///   Grid page uses Firebase Messaging), bounded by [_stepTimeout].
/// - One link opens one Grid page, with the signed-in token and user id.
/// - `grid_sso` is added through [GridSchemaRepository.resolveAuthenticatedUri],
///   which keeps the full path and query string (and sets redirect_url to
///   them), so /grid-chat/channels/12 opens that exact channel.
class SharedLinkService {
  SharedLinkService._();

  static final SharedLinkService instance = SharedLinkService._();

  /// Test seams. Production uses app_links, the Grid repository and the
  /// in-app Grid WebView.
  Stream<Uri> Function()? linkStreamOverride;
  Future<Uri> Function(Uri uri, {required String accessToken, int? userId})?
      resolverOverride;
  Future<bool> Function(String url)? openerOverride;
  Future<void> Function()? readyOverride;

  /// Upper bound for each wait (Firebase ready, grid_sso resolve, navigator).
  /// Same value the grid_sso resolve already used.
  static const Duration _stepTimeout = Duration(seconds: 8);

  StreamSubscription<Uri>? _subscription;
  Uri? _pending;
  String _accessToken = '';
  int? _userId;
  String? _lastOpened;
  DateTime? _lastOpenedAt;

  bool get _hasSession => _accessToken.isNotEmpty;

  /// Start listening. Call once, early, so the cold-start link is caught.
  void start() {
    if (_subscription != null) return;
    final stream = linkStreamOverride?.call() ?? AppLinks().uriLinkStream;
    _subscription = stream.listen(
      handleLink,
      onError: (Object error) =>
          logDebug('[SharedLink] link stream error: $error'),
    );
  }

  /// The signed-in session. Opens a link that arrived before sign-in.
  void attachSession({required String accessToken, int? userId}) {
    _accessToken = accessToken.trim();
    _userId = userId;
    // Push taps open GRID targets with the same signed-in session.
    GridInAppWebViewPage.attachSession(accessToken: _accessToken, userId: userId);
    final pending = _pending;
    if (_hasSession && pending != null) {
      _pending = null;
      unawaited(_open(pending));
    }
  }

  /// Signed out: later links wait for the next sign-in.
  void detachSession() {
    _accessToken = '';
    _userId = null;
    _pending = null;
    GridInAppWebViewPage.detachSession();
  }

  /// Handles one link from the platform.
  void handleLink(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'https' && scheme != 'http') return;
    if (!_hasSession) {
      _pending = uri;
      logDebug('[SharedLink] held until sign-in: ${uri.path}');
      return;
    }
    unawaited(_open(uri));
  }

  Future<void> _open(Uri uri) async {
    // The same link can be delivered twice in a row (initial link + stream
    // replay on some devices); open it once.
    final key = uri.toString();
    final now = DateTime.now();
    if (_lastOpened == key &&
        _lastOpenedAt != null &&
        now.difference(_lastOpenedAt!) < const Duration(seconds: 2)) {
      return;
    }
    _lastOpened = key;
    _lastOpenedAt = now;

    await _waitForAppReady();

    var target = uri;
    try {
      target = await _resolve(uri);
    } catch (error) {
      logDebug('[SharedLink] grid_sso resolve failed, opening as is: $error');
    }
    logDebug('[SharedLink] open ${target.path}');
    final opener = openerOverride;
    if (opener != null) {
      await opener(target.toString());
      return;
    }
    await GridInAppWebViewPage.openSharedLink(
      target.toString(),
      accessToken: _accessToken,
      userId: _userId,
      navigatorWait: _stepTimeout,
    );
  }

  /// Waits until Firebase is initialized so the Grid page never touches
  /// Firebase Messaging too early. Opens anyway after [_stepTimeout] so the
  /// link is never lost.
  Future<void> _waitForAppReady() async {
    final override = readyOverride;
    try {
      await (override != null
              ? override()
              : PushNotificationBootstrap.instance.firebaseReady)
          .timeout(_stepTimeout);
    } catch (error) {
      logDebug('[SharedLink] app not ready, opening anyway: $error');
    }
  }

  Future<Uri> _resolve(Uri uri) async {
    final override = resolverOverride;
    if (override != null) {
      return override(uri, accessToken: _accessToken, userId: _userId);
    }
    final repo = GridSchemaRepository(
      accessToken: _accessToken,
      userId: _userId,
    );
    try {
      return await repo
          .resolveAuthenticatedUri(uri)
          .timeout(_stepTimeout);
    } finally {
      repo.dispose();
    }
  }

  /// Test only: back to the initial state.
  Future<void> resetForTest() async {
    await _subscription?.cancel();
    _subscription = null;
    _pending = null;
    _accessToken = '';
    _userId = null;
    _lastOpened = null;
    _lastOpenedAt = null;
    linkStreamOverride = null;
    resolverOverride = null;
    openerOverride = null;
    readyOverride = null;
  }
}
