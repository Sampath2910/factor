import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../grid_sdui/dynamic_grid_sdui_page.dart';
import '../grid_sdui/grid_in_app_webview_page.dart';
import '../iot_sdui/dynamic_iot_sdui_page.dart';
import '../iot_sdui/iot_schema_repository.dart';
import '../sdui/schema_pull_to_refresh.dart';
import '../services/efactor_cloud_service.dart';
import '../services/json_http.dart';
import '../services/schema_invalidation_event.dart';
import '../services/schema_prefetch.dart';
import 'home_schema_repository.dart';
import 'home_sdui_renderer.dart';
import 'home_sdui_state.dart';
import '../core/theme_controller.dart';
import '../services/call_pip.dart';
import '../services/ongoing_call_service.dart';

/// Rebuilding Home replaces what is mounted under it, including a Circle
/// Connect page that is holding a live call; closing that page ends the call
/// (seen on iPhone 30 Dec 2026: the 60 s Home refresh dropped an answered
/// call). So while a call is connected, a Home update (60 s refresh, resume,
/// server invalidation, manual refresh) is held back and only the newest one
/// is applied shortly after the call ends. The first load is never held.
class DynamicHomeSduiPageCallGuard {
  const DynamicHomeSduiPageCallGuard._();

  static bool shouldDefer({
    required bool hasCurrentState,
    required bool callActive,
  }) =>
      hasCurrentState && callActive;
}

class DynamicHomeSduiPage extends StatefulWidget {
  const DynamicHomeSduiPage({
    super.key,
    required this.accessToken,
    this.refreshToken,
    this.userId,
    this.email,
    this.username,
    this.roles,
    this.onLogout,
    this.onOpenIot,
    this.onOpenGrid,
    this.onOpenDevice,
    this.onAuthenticationFailure,
    this.enableAutoRefresh = true,
    this.initialSchema,
  });

  /// Optional host recovery for an expired session (401), passed to the
  /// embedded IoT page. Null keeps the previous behaviour.
  final Future<void> Function()? onAuthenticationFailure;

  final bool enableAutoRefresh;
  final Map<String, dynamic>? initialSchema;

  final String accessToken;
  final String? refreshToken;
  final int? userId;
  final String? email;
  final String? username;
  final List<String>? roles;
  final Future<void> Function()? onLogout;

  /// Existing authenticated host callback supplied by lib/main.dart.
  ///
  /// Home SDUI does not create its own IoT token/session/navigation path.
  /// The schema host-action `open-iot` delegates to this callback so the
  /// authoritative app host can open IoT with the current AuthState token.
  final Future<void> Function()? onOpenIot;

  /// Opens the live Grid SDUI document. Home does not render Grid itself.
  final Future<void> Function()? onOpenGrid;

  /// Host bridge for a schema-selected device. The schema must supply the
  /// selected live item's node/model values; Flutter never invents them.
  final Future<void> Function({
    required String modelId,
    required String nodeId,
    String? deviceName,
    bool? online,
  })? onOpenDevice;

  @override
  State<DynamicHomeSduiPage> createState() => DynamicHomeSduiPageState();
}

class DynamicHomeSduiPageState extends State<DynamicHomeSduiPage>
    with WidgetsBindingObserver {
  final HomeSchemaRepository _repository = HomeSchemaRepository();

  static const Duration _resumeRefreshAfter = Duration(seconds: 30);
  static const Duration _schemaEventDebounce = Duration(milliseconds: 250);
  // Fallback-only poll. Live device online/power status arrives via the
  // nodeStatusUpdates WebSocket, and schema edits via the schemaInvalidations
  // push, so this timer is just a safety net when the socket is down. Kept long
  // to avoid the data/flash churn of re-downloading the full Home schema every
  // few seconds (was 10s).
  static const Duration _autoRefreshInterval = Duration(seconds: 60);

  DateTime? _lastSchemaLoadAt;
  bool _schemaRefreshInProgress = false;
  String? _activeSchemaFingerprint;
  StreamSubscription<SchemaInvalidationEvent>? _schemaInvalidationSubscription;
  StreamSubscription<bool>? _cloudConnectionSubscription;
  StreamSubscription<Map<String, dynamic>>? _nodeStatusSubscription;
  Timer? _schemaEventDebounceTimer;
  Timer? _autoRefreshTimer;
  bool _cloudDisconnectedAfterConnect = false;
  int _loadGeneration = 0;
  int _homeRenderEpoch = 0;

  HomeSduiState? _state;
  HomeSduiRenderer? _renderer;
  String? _error;
  bool _loading = true;
  bool _routeGuardScheduled = false;
  bool _isHandlingBack = false;
  bool _iotSurfaceOpened = false;
  bool _gridSurfaceOpened = false;

  /// True while the Grid tab's kept-alive Professional Space host is revealed.
  /// When true the shell hides its app bar + bottom navigation so Professional
  /// Space is fullscreen (matching the pre-keep-alive pushed-route appearance),
  /// without disposing the warm WebView. Driven by the Grid page via
  /// [DynamicGridSduiPage.onFullscreenChanged].
  bool _professionalSpaceFullscreen = false;
  bool _iotWasEmbedded = false;
  bool _gridWasEmbedded = false;
  int _iotRefreshEpoch = 0;
  int _gridRefreshEpoch = 0;

  bool get _hostAuthenticated => widget.accessToken.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    OngoingCallService.instance.callActive.addListener(_onCallActiveChanged);
    // Small call window (call / huddle): only the WebView may show in it.
    CallPip.inPip.addListener(_onPipChanged);
    // The Home palette is chosen by the app-wide Appearance switch (resolving
    // `system` against the OS). Rebuild when that choice changes.
    ThemeController.instance.addListener(_onAppearanceChanged);
    _subscribeToSchemaInvalidations();
    if (widget.enableAutoRefresh) {
      _startAutoRefreshTimer();
    }
    if (widget.initialSchema != null) {
      _applyHomeSchema(
        widget.initialSchema!,
        fingerprint: _schemaFingerprint(widget.initialSchema!),
      );
      _loading = false;
    } else {
      _load(forceRefresh: false);
    }
  }

  void _startAutoRefreshTimer() {
    _autoRefreshTimer?.cancel();
    _autoRefreshTimer = Timer.periodic(_autoRefreshInterval, (_) {
      if (!mounted || !_hostAuthenticated || _state == null) return;
      // Do not poll if currently inside embedded IoT or Grid sub-surface
      if (_state?.shouldEmbedLiveIot() == true ||
          _state?.shouldEmbedLiveGrid() == true) {
        return;
      }
      _refreshLiveSchema(showFeedback: false, forceFull: false);
    });
  }

  void _subscribeToSchemaInvalidations() {
    _schemaInvalidationSubscription ??= EfactorCloudService
        .instance.schemaInvalidations
        .listen(_onSchemaInvalidation);
    _cloudConnectionSubscription ??= EfactorCloudService
        .instance.connectionChanges
        .listen(_onCloudConnectionChanged);
    _nodeStatusSubscription ??= EfactorCloudService.instance.nodeStatusUpdates
        .listen((_) {
      if (mounted && _state != null) {
        _state!.applyLiveNodes(EfactorCloudService.instance.liveNodes.value);
      }
    });
  }

  void _onSchemaInvalidation(SchemaInvalidationEvent event) {
    if (!mounted || !_hostAuthenticated || _state == null) return;

    final currentSchemaId = _schemaId(_state!.schema);
    final matches =
        event.matchesScope('home') || event.matchesSchemaId(currentSchemaId);
    if (!matches) return;

    final currentRevision = _schemaRevision(_state!.schema);
    if (event.revision != null &&
        currentRevision != null &&
        event.revision! <= currentRevision) {
      return;
    }

    _schemaEventDebounceTimer?.cancel();
    _schemaEventDebounceTimer = Timer(_schemaEventDebounce, () {
      if (mounted) {
        logDebug(
          '[HOME_SDUI][SCHEMA_CHANGED] '
          'revision=${event.revision ?? '-'} -> HTTPS revalidate',
        );
        _refreshLiveSchema();
      }
    });
  }

  void _onCloudConnectionChanged(bool connected) {
    if (!connected) {
      if (EfactorCloudService.instance.libraryInitialized) {
        _cloudDisconnectedAfterConnect = true;
      }
      return;
    }

    if (_cloudDisconnectedAfterConnect && mounted && _state != null) {
      _cloudDisconnectedAfterConnect = false;
      // Recovery for a schema_changed event that may have been missed while
      // the authenticated Cloud socket was disconnected. The current backend
      // schemas do not yet expose one cross-schema manifest in Flutter, so the
      // active Home scope performs one authoritative HTTPS revalidation.
      _refreshLiveSchema();
    }
  }

  String? _schemaId(Map<String, dynamic> schema) {
    for (final value in <dynamic>[
      schema['schemaId'],
      schema['schema_id'],
      schema['id'],
    ]) {
      final text = value?.toString().trim();
      if (text != null && text.isNotEmpty) return text;
    }
    return null;
  }

  int? _schemaRevision(Map<String, dynamic> schema) {
    final value = schema['revision'] ?? schema['schemaRevision'];
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString().trim() ?? '');
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Resume the background schema poll that was paused while backgrounded.
      if (widget.enableAutoRefresh) {
        _startAutoRefreshTimer();
      }
      if (_schemaIsStaleForResume) {
        // Foreground recovery is intentionally low-frequency. Normal live schema
        // invalidation is driven by the existing Efactor Cloud WebSocket.
        _refreshLiveSchema();
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      // Stop the 10s api_creation.php poll while the app is not visible, to
      // save battery and mobile data. Re-armed on resume above.
      _autoRefreshTimer?.cancel();
    }
  }

  @override
  void didChangePlatformBrightness() {
    // In "System default" mode the active preset is resolved from the OS
    // brightness, so a brightness flip must repaint Home immediately.
    if (mounted && ThemeController.instance.mode == AppThemeMode.system) {
      setState(() {});
    }
  }

  /// The Profile → Appearance switch changed; repaint Home with the preset
  /// that matches the new light/dark/system choice.
  void _onAppearanceChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  bool get _schemaIsStaleForResume {
    final last = _lastSchemaLoadAt;
    if (last == null) return true;
    return DateTime.now().difference(last) >= _resumeRefreshAfter;
  }

  @override
  void didUpdateWidget(covariant DynamicHomeSduiPage oldWidget) {
    super.didUpdateWidget(oldWidget);

    final sessionChanged = oldWidget.accessToken != widget.accessToken ||
        oldWidget.refreshToken != widget.refreshToken ||
        oldWidget.userId != widget.userId ||
        oldWidget.email != widget.email ||
        !listEquals(oldWidget.roles, widget.roles);

    if (sessionChanged) {
      HomeSchemaRepository.clearMemoryCache(userId: oldWidget.userId);
      _load(forceRefresh: true);
    }
  }

  String _schemaFingerprint(Map<String, dynamic> schema) {
    return schemaFingerprint(schema);
  }

  /// Reads the account appearance from the Home schema and applies it to the
  /// app-wide ThemeController. Source (per backend): `state.global.themeMode`,
  /// falling back to `themes.activeMode`. Absent/empty is left to the default.
  void _syncAppearanceFromSchema(Map<String, dynamic> schema) {
    final state = schema['state'];
    final global = (state is Map && state['global'] is Map)
        ? state['global'] as Map
        : const <dynamic, dynamic>{};
    final themes = schema['themes'] is Map
        ? schema['themes'] as Map
        : const <dynamic, dynamic>{};

    // Honor the "follow OS" flags only when the user has not explicitly picked
    // Light/Dark in Profile -> Appearance (prevents a stale cached schema from
    // reverting an explicit Dark/Light preference back to system).
    final followSystem = themes['followSystem'] == true ||
        global['themeFollowSystem'] == true ||
        global['watchOsAppearance'] == true;
    if (followSystem) {
      if (!ThemeController.instance.userOverride) {
        unawaited(ThemeController.instance.applyServerMode('system'));
      }
      return;
    }

    // Source of truth: state.global.themeMode, then themes.activeMode.
    // Skip cached schemas when an explicit local override is already active so
    // an older disk snapshot cannot flicker or overwrite the user's choice.
    if (schema['_clientHomeSchemaCacheHit'] == true &&
        ThemeController.instance.userOverride) {
      return;
    }
    var raw = global['themeMode']?.toString().trim();
    if (raw == null || raw.isEmpty) {
      raw = themes['activeMode']?.toString().trim();
    }
    if (raw != null && raw.isNotEmpty) {
      unawaited(ThemeController.instance.applyServerMode(raw));
    }
  }

  /// A Home schema update that arrived during a call, applied when it ends.
  Map<String, dynamic>? _deferredSchema;
  String? _deferredFingerprint;
  Timer? _deferredApplyTimer;

  void _onPipChanged() {
    if (mounted) setState(() {});
  }

  void _onCallActiveChanged() {
    if (OngoingCallService.instance.callActive.value) return;
    if (_deferredSchema == null) return;
    _deferredApplyTimer?.cancel();
    // Let the call's end screen settle before Home is rebuilt.
    _deferredApplyTimer = Timer(const Duration(seconds: 2), () {
      final schema = _deferredSchema;
      final fingerprint = _deferredFingerprint;
      _deferredSchema = null;
      _deferredFingerprint = null;
      if (!mounted || schema == null || fingerprint == null) return;
      if (OngoingCallService.instance.callActive.value) {
        // A new call started meanwhile: keep waiting.
        _deferredSchema = schema;
        _deferredFingerprint = fingerprint;
        return;
      }
      logDebug('[HOME_SDUI][CALL_GUARD] call ended: applying the held Home update');
      unawaited(_applyHomeSchema(schema, fingerprint: fingerprint));
    });
  }

  Future<void> _applyHomeSchema(
    Map<String, dynamic> schema, {
    required String fingerprint,
  }) async {
    if (DynamicHomeSduiPageCallGuard.shouldDefer(
      hasCurrentState: _state != null,
      callActive: OngoingCallService.instance.callActive.value,
    )) {
      _deferredSchema = schema;
      _deferredFingerprint = fingerprint;
      logDebug('[HOME_SDUI][CALL_GUARD] call in progress: Home update held '
          '(hash=$fingerprint)');
      return;
    }
    _deferredApplyTimer?.cancel();
    _deferredSchema = null;
    _deferredFingerprint = null;
    _activeSchemaFingerprint = fingerprint;

    final next = HomeSduiState(
      schema: schema,
      accessToken: widget.accessToken,
      refreshToken: widget.refreshToken,
      userId: widget.userId,
      email: widget.email,
      username: widget.username,
      roles: widget.roles,
    );

    if (_hostAuthenticated) {
      next.writeSecureState(
        'session.accessToken',
        widget.accessToken,
        notify: false,
      );
      next.writeSecureState(
        'session.iotAccessToken',
        widget.accessToken,
        notify: false,
      );
      next.writeState('session.authenticated', true, notify: false);
    }

    next.presentationHandler = _present;
    next.hostActionHandler = _handleHostAction;

    // The backend serves the account appearance (default "system"). Seed the
    // app-wide ThemeController from it so a choice made in web Profile applies
    // on mobile and all tabs stay in sync; a fresh in-app change is protected.
    _syncAppearanceFromSchema(schema);

    final renderer = HomeSduiRenderer(next);

    final oldState = _state;
    // Keep the user on the section they were using across a live schema
    // refresh. A fresh HomeSduiState defaults to the schema's initialRouteId,
    // which would otherwise snap the IndexedStack shell back to Home and eject
    // the user from Circle Connect / another tab when the backend schema hash
    // changes mid-session. No-op on first load (oldState == null) or if the
    // route no longer exists in the new schema.
    final previousRouteId = oldState?.activeRouteId;
    _state = next;
    _renderer = renderer;
    _homeRenderEpoch++;

    if (previousRouteId != null && previousRouteId.isNotEmpty) {
      next.restoreActiveRoute(previousRouteId);
    }

    oldState?.dispose();

    setState(() {
      _error = null;
      _loading = false;
    });

    await _guardAuthenticatedRoute(next);
    await next.loadRouteData();
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _refreshLiveSchema({
    bool showFeedback = false,
    bool forceFull = false,
  }) async {
    if (!mounted || _schemaRefreshInProgress) {
      return;
    }
    if (!_hostAuthenticated) {
      logDebug(
        '[HOME_SDUI][DIRECT_UPDATE] Skipped: authenticated access token is empty.',
      );
      return;
    }

    _schemaRefreshInProgress = true;

    try {
      // Direct live fetch for Home page: loads, parses, validates, and
      // normalizes the authoritative server schema silently in the background
      // without showing full-screen spinners or interrupting user interaction.
      final incoming = await _repository.load(
        forceRefresh: true,
        accessToken: widget.accessToken,
        userId: widget.userId,
      );
      if (!mounted) return;

      _lastSchemaLoadAt = DateTime.now();
      final fingerprint = _schemaFingerprint(incoming);
      final hasChanged = fingerprint != _activeSchemaFingerprint;

      logDebug(
        '[HOME_SDUI][DIRECT_UPDATE] Checked schema: '
        'changed=$hasChanged forced=$forceFull '
        'previousHash=$_activeSchemaFingerprint incomingHash=$fingerprint',
      );

      if (hasChanged || forceFull || _state == null) {
        logDebug(
          '[HOME_SDUI][DIRECT_UPDATE] Home schema changed, updating (held during a call) '
          'reason=${hasChanged ? "schema-hash-changed" : (forceFull ? "manual-forced-refresh" : "initial")}',
        );
        await _applyHomeSchema(incoming, fingerprint: fingerprint);
      } else {
        logDebug('[HOME_SDUI][DIRECT_UPDATE] Schema unchanged ($fingerprint)');
      }
    } catch (error, stackTrace) {
      logDebug('[HOME_SDUI][DIRECT_UPDATE_ERROR] $error');
      if (kDebugMode) debugPrintStack(stackTrace: stackTrace);

      if (showFeedback && mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Home refresh failed: $error')));
      }
    } finally {
      _schemaRefreshInProgress = false;
    }
  }

  Future<void> _load({required bool forceRefresh}) async {
    final generation = ++_loadGeneration;
    try {
      Map<String, dynamic>? schema;
      if (!forceRefresh) {
        schema = HomeSchemaRepository.peekMemory(userId: widget.userId) ??
            await _repository.readFromCache(userId: widget.userId);
      }
      schema ??= await SchemaLoadQueue.instance.loadHome(
        forceRefresh: forceRefresh,
        accessToken: widget.accessToken,
        userId: widget.userId,
      );
      if (!mounted || generation != _loadGeneration) return;

      _lastSchemaLoadAt = DateTime.now();
      final fingerprint = _schemaFingerprint(schema);
      if (_state != null &&
          fingerprint == _activeSchemaFingerprint &&
          !forceRefresh) {
        setState(() {
          _loading = false;
          _error = null;
        });
        return;
      }

      await _applyHomeSchema(schema, fingerprint: fingerprint);

      if (schema['_clientHomeSchemaCacheHit'] == true && mounted) {
        _refreshLiveSchema();
      }
    } catch (error, stackTrace) {
      logDebug('[HOME_SDUI][LOAD_ERROR] $error');
      if (kDebugMode) debugPrintStack(stackTrace: stackTrace);

      if (!mounted) return;

      setState(() {
        _error = error.toString();
        _loading = false;
      });
    }
  }

  /// Maps a schema appearance/theme string to the app-wide [AppThemeMode].
  AppThemeMode? _appThemeModeFromActionString(String value) {
    switch (value.trim().toLowerCase()) {
      case 'light':
        return AppThemeMode.light;
      case 'dark':
        return AppThemeMode.dark;
      case 'system':
      case 'auto':
        return AppThemeMode.system;
      default:
        return null;
    }
  }

  Future<void> _handleHostAction(
    String actionId,
    Map<String, dynamic> action,
  ) async {
    switch (actionId) {
      case 'open-iot':
        final state = _state;
        if (state != null && !state.replaceOnNestedSchema) {
          final routeId = state.routeIdForHostAction('open-iot');
          if (routeId != null && routeId.isNotEmpty) {
            await state.navigate(routeId);
            return;
          }
        }
        final handler = widget.onOpenIot;
        if (handler == null) {
          throw StateError(
            'Home schema requested open-iot but the authenticated host '
            'did not provide onOpenIot.',
          );
        }
        await handler();
        return;

      case 'open-grid':
      case 'open-grid-module':
        final gridState = _state;
        if (gridState != null && !gridState.replaceOnNestedSchema) {
          final routeId = gridState.routeIdForHostAction('open-grid') ??
              (action['routeId']?.toString().trim().isNotEmpty == true
                  ? action['routeId'].toString()
                  : 'grid');
          await gridState.navigate(routeId);
          return;
        }
        final gridHandler = widget.onOpenGrid;
        if (gridHandler == null) {
          throw StateError(
            'Home schema requested open-grid but the authenticated host '
            'did not provide onOpenGrid.',
          );
        }
        await gridHandler();
        return;

      case 'open-device':
      case 'open-device-sdui':
        final parameters = action['parameters'];
        final params = parameters is Map
            ? Map<String, dynamic>.from(parameters.cast<dynamic, dynamic>())
            : const <String, dynamic>{};
        String first(List<String> keys) {
          for (final key in keys) {
            final value = params[key]?.toString().trim() ?? '';
            if (value.isNotEmpty) return value;
          }
          return '';
        }

        final nodeId = first(<String>['nodeId', 'node_id', 'controlId']);
        final modelId = first(<String>[
          'modelNo',
          'model_no',
          'modelNumber',
          'model_number',
          'modelId',
        ]);
        if (nodeId.isEmpty || modelId.isEmpty) {
          throw StateError(
            'Home schema open-device action must provide selected device '
            'nodeId/node_id and modelNo/model_no/modelNumber.',
          );
        }
        final handler = widget.onOpenDevice;
        if (handler == null) {
          throw StateError('No Home Device SDUI host callback is registered.');
        }
        final devName = (params['deviceName'] ??
                params['device_name'] ??
                params['name'])
            ?.toString();
        await handler(
          modelId: modelId,
          nodeId: nodeId,
          deviceName: devName,
          online: _asBool(params['online'] ?? params['isOnline']),
        );
        return;

      case 'external-navigate':
        final rawUrl = action['url']?.toString().trim() ?? '';
        final uri = Uri.tryParse(rawUrl);
        if (uri == null || !uri.hasScheme) {
          throw StateError('Home schema external URL is invalid.');
        }
        final opened = await launchUrl(
          uri,
          mode: LaunchMode.externalApplication,
        );
        if (!opened) {
          throw StateError('Unable to open the schema-declared external URL.');
        }
        return;

      case 'open-url':
        final destination = action['destination'] is Map
            ? Map<String, dynamic>.from(
                (action['destination'] as Map).cast<dynamic, dynamic>(),
              )
            : null;
        final rawUrl = (action['url'] ??
                action['route'] ??
                destination?['url'])
            ?.toString()
            .trim() ??
            '';
        if (rawUrl.isEmpty) {
          throw StateError('Home schema open-url action must provide a URL.');
        }
        var uri = Uri.tryParse(rawUrl);
        if (uri == null || !uri.hasScheme) {
          final withHttps = Uri.tryParse('https://$rawUrl');
          if (withHttps != null && withHttps.hasScheme) {
            uri = withHttps;
          } else {
            throw StateError('Home schema open-url URL is invalid: "$rawUrl".');
          }
        }

        final openIn = (action['openIn'] ?? destination?['openIn'])
            ?.toString()
            .trim();
        final rawTitle = action['title'] ?? destination?['title'];
        final title = rawTitle?.toString().trim();

        if (openIn == 'inAppWebView' ||
            openIn?.toLowerCase() == 'inappwebview' ||
            openIn == 'in_app_webview' ||
            openIn == 'in-app-webview') {
          if (!mounted) return;
          await Navigator.of(context).push<void>(
            MaterialPageRoute<void>(
              builder: (_) => GridInAppWebViewPage(
                uri: uri!,
                title: (title != null && title.isNotEmpty) ? title : null,
                showAppBar: action['showAppBar'] == true || destination?['showAppBar'] == true,
                accessToken: widget.accessToken,
                userId: widget.userId,
              ),
            ),
          );
          if (mounted) {
            final aId = (action['actionId'] ?? actionId).toString().toLowerCase();
            final path = uri.path.toLowerCase();
            if (aId.contains('profile-photo') ||
                aId.contains('avatar') ||
                path.contains('profile-photo') ||
                path.contains('avatar')) {
              await _load(forceRefresh: true);
            }
          }
          return;
        }

        final opened = await launchUrl(
          uri,
          mode: LaunchMode.externalApplication,
        );
        if (!opened) {
          throw StateError('Unable to open the external URL: "$rawUrl".');
        }
        if (mounted) {
          final aId = (action['actionId'] ?? actionId).toString().toLowerCase();
          final path = uri.path.toLowerCase();
          if (aId.contains('profile-photo') ||
              aId.contains('avatar') ||
              path.contains('profile-photo') ||
              path.contains('avatar')) {
            await _load(forceRefresh: true);
          }
        }
        return;

      case 'logout':
        if (mounted &&
            (action['actionId'] == 'session-expired' ||
                action['statusCode'] == '401' ||
                action['reason'] == '401')) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Session expired. Please log in again.'),
              duration: Duration(seconds: 3),
            ),
          );
        }
        final handler = widget.onLogout;
        if (handler != null) {
          await handler();
        }
        return;

      case 'apply-theme-preset':
        // The schema's preceding set-state actions already updated
        // global.themeMode/global.themePreset. The renderer observes state and
        // resolves themes.presets dynamically. No theme value is hardcoded.
        return;

      case 'save-profile-preferences':
        // Host-side persistence hook fired by the profile preference sequences
        // (appearance + notifications). A sibling HTTP action in the same
        // sequence already persists to the server; here we apply the
        // host-local part. For appearance that means driving the app-wide
        // ThemeController so every surface follows the chosen light/dark/system
        // mode. Unknown preferences (e.g. notifications) are a safe no-op.
        final params = action['parameters'];
        final map = params is Map ? params : const <String, dynamic>{};
        final rawMode =
            (map['themeMode'] ?? map['appearance'])?.toString().trim();
        final mode = rawMode == null ? null : _appThemeModeFromActionString(rawMode);
        if (mode != null) {
          await ThemeController.instance.setMode(mode);
        }
        return;
      default:
        throw StateError('Unsupported Home host action "$actionId".');
    }
  }

  @visibleForTesting
  Future<void> handleHostActionForTest(
    String actionId,
    Map<String, dynamic> action,
  ) =>
      _handleHostAction(actionId, action);

  /// Prevents a server Home schema from displaying a second login screen after
  /// AuthUiGate has already authenticated the user.
  ///
  /// This is capability-driven:
  /// - no route name such as "login" is hardcoded;
  /// - if the active route is public while the host has a valid token, the
  ///   schema's own initial/default protected route is restored.
  Future<void> _guardAuthenticatedRoute(HomeSduiState state) async {
    if (!_hostAuthenticated) return;

    state.writeSecureState(
      'session.accessToken',
      widget.accessToken,
      notify: false,
    );
    state.writeSecureState(
      'session.iotAccessToken',
      widget.accessToken,
      notify: false,
    );
    state.writeState('session.authenticated', true, notify: false);

    final active = state.route(state.activeRouteId);
    if (active == null) return;

    final activeIsPublic = active['public'] == true;
    if (!activeIsPublic) return;

    final preferred = _preferredAuthenticatedRoute(state);
    if (preferred == null || preferred == state.activeRouteId) return;

    logDebug(
      '[HOME_SDUI][AUTH_GUARD] '
      'host session is authenticated; restoring protected route "$preferred".',
    );

    await state.navigate(preferred);
  }

  String? _preferredAuthenticatedRoute(HomeSduiState state) {
    final candidates = <dynamic>[
      state.schema['navigation']?['initialRouteId'],
      state.schema['meta']?['defaultRouteId'],
      state.readState('navigation.activeRouteId'),
    ];

    for (final raw in candidates) {
      final id = raw?.toString().trim() ?? '';
      if (id.isEmpty) continue;

      final definition = state.route(id);
      if (definition != null && definition['public'] != true) {
        return id;
      }
    }

    final routes = state.schema['routes'];
    if (routes is Map) {
      for (final entry in routes.entries) {
        final definition = entry.value;
        if (definition is Map && definition['public'] != true) {
          return entry.key.toString();
        }
      }
    }

    return null;
  }

  void _scheduleRouteGuard(HomeSduiState state) {
    if (!_hostAuthenticated || _routeGuardScheduled) return;

    final active = state.route(state.activeRouteId);
    if (active == null || active['public'] != true) return;

    _routeGuardScheduled = true;

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        await _guardAuthenticatedRoute(state);
      } finally {
        _routeGuardScheduled = false;
      }
    });
  }

  Future<void> _present(
    Map<String, dynamic> action, {
    Map<String, dynamic>? event,
    Map<String, dynamic>? item,
  }) async {
    if (!mounted) return;

    final type = action['type']?.toString();

    if (type == 'show-snackbar') {
      final message = _state
              ?.resolve(action['message'], event: event, item: item)
              ?.toString() ??
          '';

      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
      return;
    }

    if (type == 'show-dialog') {
      final title = _state
              ?.resolve(action['title'], event: event, item: item)
              ?.toString() ??
          '';

      final message = _state
              ?.resolve(action['message'], event: event, item: item)
              ?.toString() ??
          '';

      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }

    if (type == 'show-bottom-sheet') {
      final id = action['componentId']?.toString();
      if (id == null || _renderer == null) return;

      Map<String, dynamic>? effectiveItem = item;

      if (effectiveItem == null && event?['componentId'] != null) {
        final sourceId = event!['componentId'].toString();
        final source = _state?.component(sourceId);
        if (source != null) {
          effectiveItem = <String, dynamic>{
            'id': sourceId,
            'faces': source['faces'],
          };
        }
      }

      await showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (sheetContext) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: _renderer!.buildComponent(
              sheetContext,
              id,
              item: effectiveItem,
              event: event,
            ),
          ),
        ),
      );
    }
  }

  @override
  void dispose() {
    _loadGeneration++;
    OngoingCallService.instance.callActive.removeListener(_onCallActiveChanged);
    CallPip.inPip.removeListener(_onPipChanged);
    _deferredApplyTimer?.cancel();
    _autoRefreshTimer?.cancel();
    _schemaEventDebounceTimer?.cancel();
    _schemaInvalidationSubscription?.cancel();
    _cloudConnectionSubscription?.cancel();
    _nodeStatusSubscription?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    ThemeController.instance.removeListener(_onAppearanceChanged);
    _state?.dispose();
    _repository.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _state == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    if (_error != null && _state == null) {
      return Scaffold(
        body: SafeArea(
          child: SchemaPullToRefresh(
            fillViewport: true,
            onRefresh: () async {
              setState(() => _loading = true);
              await _load(forceRefresh: true);
            },
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    const Icon(Icons.schema_outlined, size: 44),
                    const SizedBox(height: 12),
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: () {
                        setState(() => _loading = true);
                        _load(forceRefresh: true);
                      },
                      icon: const Icon(Icons.refresh),
                      label: const Text('Retry'),
                    ),
                    if (widget.onLogout != null &&
                        (_error!.contains('401') ||
                            _error!.contains('token') ||
                            _error!.contains('Unauthorized') ||
                            _error!.contains('session'))) ...[
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: () => widget.onLogout!(),
                        icon: const Icon(Icons.logout),
                        label: const Text('Log In Again'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    final state = _state!;
    final renderer = _renderer!;

    if (_hostAuthenticated) {
      state.writeSecureState(
        'session.accessToken',
        widget.accessToken,
        notify: false,
      );
      state.writeSecureState(
        'session.iotAccessToken',
        widget.accessToken,
        notify: false,
      );
      state.writeState('session.authenticated', true, notify: false);
      _scheduleRouteGuard(state);
    }

    return AnimatedBuilder(
      animation: state,
      builder: (context, _) {
        final activeRoute = state.route(state.activeRouteId);

        if (_hostAuthenticated && activeRoute?['public'] == true) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        final page = state.pageForRoute(state.activeRouteId);

        if (page == null) {
          return const Scaffold(
            body: Center(child: Text('Active route has no page.')),
          );
        }

        final rootId = page['rootComponentId']?.toString();

        if (rootId == null || rootId.trim().isEmpty) {
          return const Scaffold(
            body: Center(child: Text('Page rootComponentId is missing.')),
          );
        }

        final shell = state.schema['appShell'];

        final bottomId = state.shouldShowBottomNavigation()
            ? (page['bottomNavigationComponentId']?.toString() ??
                  (shell is Map
                      ? shell['bottomNavigationComponentId']?.toString()
                      : null))
            : null;

        final fabId = shell is Map
            ? shell['floatingActionComponentId']?.toString()
            : null;

        final background = renderer.tokenColor('colors.pageBackground');
        final navBackground = bottomId != null
            ? (renderer.tokenColor('colors.surface') ?? background)
            : background;
        final homeStatusDark =
            background != null && background.computeLuminance() < 0.5;
        final homeNavDark =
            navBackground != null && navBackground.computeLuminance() < 0.5;
        final homeOverlayStyle = SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness:
              homeStatusDark ? Brightness.light : Brightness.dark,
          statusBarBrightness:
              homeStatusDark ? Brightness.dark : Brightness.light,
          systemNavigationBarColor: navBackground,
          systemNavigationBarDividerColor: Colors.transparent,
          systemNavigationBarIconBrightness:
              homeNavDark ? Brightness.light : Brightness.dark,
          systemNavigationBarContrastEnforced: false,
        );
        final textScale = renderer.schemaTextScaleRange();

        final history = state.readState('navigation.history');
        final hasHistory = history is List && history.isNotEmpty;
        final onPageBackground =
            renderer.tokenColor('colors.textPrimary') ??
            renderer.tokenColor('colors.text') ??
            const Color(0xFF0F172A);

        final inPip = CallPip.inPip.value;
        final PreferredSizeWidget? appBar = hasHistory && !inPip
            ? AppBar(
                backgroundColor: background,
                foregroundColor: onPageBackground,
                elevation: 0,
                scrolledUnderElevation: 0.5,
                leading: IconButton(
                  icon: const Icon(Icons.arrow_back),
                  tooltip: 'Back',
                  onPressed: () async {
                    if (_isHandlingBack) return;
                    _isHandlingBack = true;
                    try {
                      final handled = await state.back();
                      if (!handled && context.mounted) {
                        if (Navigator.of(context).canPop()) {
                          Navigator.of(context).pop();
                        }
                      }
                    } finally {
                      if (mounted) {
                        _isHandlingBack = false;
                      }
                    }
                  },
                ),
              )
            : null;

        // Only honor the Grid's fullscreen-hide while the Grid tab is actually
        // the active embedded surface. The embedded Grid webview stays alive in
        // the IndexedStack while other tabs are shown and can keep firing
        // reveal/fullscreen events (web-driven auto-reopen of Professional Space
        // / Circle Connect); without this gate those would strand the host bar
        // on Home/IoT/Explore/Profile too.
        final chromeHiddenForGrid =
            _professionalSpaceFullscreen && state.shouldEmbedLiveGrid();
        Widget homeShell = PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) async {
            if (didPop || _isHandlingBack) return;
            // A fullscreen keep-alive WebView (Professional Space / Circle Connect) owns back.
            if (chromeHiddenForGrid) return;
            _isHandlingBack = true;
            try {
              final handled = await state.back();
              if (!handled && context.mounted) {
                if (Navigator.of(context).canPop()) {
                  Navigator.of(context).pop();
                } else {
                  await SystemNavigator.pop();
                }
              }
            } finally {
              if (mounted) {
                _isHandlingBack = false;
              }
            }
          },
          child: Scaffold(
            backgroundColor: background,
            // While the Grid tab's kept-alive WebView is fullscreen, that page
            // handles the keyboard itself (Professional Space resizes once to
            // the final keyboard height; Circle Connect keeps its own resize).
            resizeToAvoidBottomInset: chromeHiddenForGrid ? false : null,
            // Hide the shell chrome while the Grid tab's kept-alive Professional
            // Space host is fullscreen, so it covers the whole screen (no top
            // back bar, no bottom nav) exactly like the old pushed-route did —
            // the warm WebView stays mounted/alive underneath.
            appBar: chromeHiddenForGrid ? null : appBar,
            body: TabSwipeDetector(
              // Swipe only while the bottom bar is shown (bottomId != null),
              // never in Grid fullscreen, and never on a non-tab surface
              // (activeTabIndex == -1, e.g. a pushed device-detail page).
              // Card taps are safe: the recognizer only claims a drag past
              // _swipeTouchSlop, well after a tap has won or been cancelled.
              enabled: !chromeHiddenForGrid &&
                  bottomId != null &&
                  state.activeTabIndex != -1,
              state: state,
              child: _buildShellBody(
                context,
                state: state,
                renderer: renderer,
                rootId: rootId,
                topSafeArea: !hasHistory,
              ),
            ),
            bottomNavigationBar:
                chromeHiddenForGrid || bottomId == null || inPip
                    ? null
                    : renderer.buildComponent(context, bottomId),
            floatingActionButton:
                chromeHiddenForGrid || fabId == null || inPip
                    ? null
                    : renderer.buildComponent(context, fabId),
          ),
        );

        homeShell = AnnotatedRegion<SystemUiOverlayStyle>(
          sized: false,
          value: homeOverlayStyle,
          child: homeShell,
        );

        if (textScale != null) {
          final media = MediaQuery.of(context);
          homeShell = MediaQuery(
            data: media.copyWith(
              textScaler: media.textScaler.clamp(
                minScaleFactor: textScale.$1,
                maxScaleFactor: textScale.$2,
              ),
            ),
            child: homeShell,
          );
        }

        return homeShell;
      },
    );
  }

  Widget _buildShellBody(
    BuildContext context, {
    required HomeSduiState state,
    required HomeSduiRenderer renderer,
    required String rootId,
    required bool topSafeArea,
  }) {
    final embedIot = state.shouldEmbedLiveIot();
    final embedGrid = state.shouldEmbedLiveGrid();
    final returningToIot =
        embedIot && !_iotWasEmbedded && _iotSurfaceOpened;
    final returningToGrid =
        embedGrid && !_gridWasEmbedded && _gridSurfaceOpened;
    if (embedIot) _iotSurfaceOpened = true;
    if (embedGrid) _gridSurfaceOpened = true;
    if (returningToIot) _iotRefreshEpoch++;
    if (returningToGrid) _gridRefreshEpoch++;
    _iotWasEmbedded = embedIot;
    _gridWasEmbedded = embedGrid;

    // Only attach Home pull-to-refresh when Home is the visible tab so
    // embedded IoT/Grid own their own live schema pull indicators.
    final homeContent = KeyedSubtree(
      key: ValueKey<String>('home-shell-epoch-$_homeRenderEpoch'),
      child: renderer.buildComponent(context, rootId),
    );
    final rootComponent = state.component(rootId);
    String? rootType = rootComponent?['type']?.toString();
    if (rootType == null || rootType.isEmpty) {
      final presetId = rootComponent?['presetId']?.toString();
      final presets = state.schema['componentPresets'];
      if (presetId != null && presets is Map) {
        final preset = presets[presetId];
        if (preset is Map) {
          rootType = preset['type']?.toString();
        }
      }
    }
    final isScrollableRoot = rootType == 'scrollPage';
    final showingHome = !embedIot && !embedGrid;
    final homeBody = showingHome
        ? SchemaPullToRefresh(
            fillViewport: !isScrollableRoot,
            // Pull-to-refresh reloads the LIVE Home schema itself,
            // and refreshes the current route's dynamic data sources.
            onRefresh: () async {
              HomeSchemaRepository.clearMemoryCache(userId: widget.userId);
              await _refreshLiveSchema(
                showFeedback: true,
                forceFull: true,
              );
            },
            child: homeContent,
          )
        : homeContent;

    final homeSafeBody = SafeArea(
      bottom: false,
      top: topSafeArea,
      child: homeBody,
    );

    if (!_iotSurfaceOpened && !_gridSurfaceOpened) {
      return homeSafeBody;
    }

    return IndexedStack(
      index: embedIot
          ? 1
          : embedGrid
          ? 2
          : 0,
      sizing: StackFit.expand,
      children: <Widget>[
        TickerMode(
          enabled: showingHome,
          child: homeSafeBody,
        ),
        _iotSurfaceOpened
            ? TickerMode(
                enabled: embedIot,
                child: SafeArea(
                  bottom: false,
                  top: topSafeArea,
                  child: DynamicIotSduiPage(
                    key: const ValueKey<String>('home-host-iot'),
                    accessToken: widget.accessToken,
                    source: IotSchemaSource.fromEnvironment(),
                    embedInHostShell: true,
                    isActive: embedIot,
                    schemaRefreshEpoch: _iotRefreshEpoch,
                    onAuthenticationFailure: widget.onAuthenticationFailure,
                    onOpenDevice: ({
                      required String modelId,
                      required String nodeId,
                      String? deviceName,
                      bool? online,
                    }) async {
                      final handler = widget.onOpenDevice;
                      if (handler == null) {
                        throw StateError(
                          'No Home Device SDUI host callback is registered.',
                        );
                      }
                      await handler(
                        modelId: modelId,
                        nodeId: nodeId,
                        deviceName: deviceName,
                        online: online,
                      );
                    },
                  ),
                ),
              )
            : const SizedBox.shrink(),
        _gridSurfaceOpened
            ? TickerMode(
                enabled: embedGrid,
                child: DynamicGridSduiPage(
                  key: const ValueKey<String>('home-host-grid'),
                  accessToken: widget.accessToken,
                  userId: widget.userId,
                  embedInHostShell: true,
                  isActive: embedGrid,
                  includeTopSafeArea: topSafeArea,
                  schemaRefreshEpoch: _gridRefreshEpoch,
                  onFullscreenChanged: _onGridFullscreenChanged,
                ),
              )
            : const SizedBox.shrink(),
      ],
    );
  }

  void _onGridFullscreenChanged(bool fullscreen) {
    if (!mounted || _professionalSpaceFullscreen == fullscreen) return;
    setState(() => _professionalSpaceFullscreen = fullscreen);
  }

  bool? _asBool(dynamic value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    final text = value?.toString().trim().toLowerCase();
    if (text == 'true' || text == '1' || text == 'online' || text == 'on') {
      return true;
    }
    if (text == 'false' || text == '0' || text == 'offline' || text == 'off') {
      return false;
    }
    return null;
  }
}

/// Translates a horizontal fling into a bottom-nav tab change, reusing the exact
/// tap path (`HomeSduiState.selectTab` → `dispatchAction`/`navigate`).
///
/// Why a gesture layer over the existing shell instead of a 4-page PageView:
/// the four tabs are not four parallel widgets. Home and Profile share the home
/// render surface, and IoT/Grid are lazily mounted embedded pages with
/// TickerMode + refresh-epoch gating so off-screen live schemas pause. Hosting
/// them side by side in a PageView would force both live surfaces to mount and
/// run at once. Driving the same `selectTab` a tap uses keeps every bit of that
/// machinery, and the active-tab highlight stays in sync automatically because
/// the bottom bar reads `navigation.activeRouteId`.
///
/// Gesture safety: this is an ancestor horizontal-drag recognizer, so inner
/// horizontal scrollers (carousels, device pagers) win the gesture arena and
/// keep working; vertical scrolling is a different axis and is untouched.
@visibleForTesting
class TabSwipeDetector extends StatefulWidget {
  const TabSwipeDetector({
    super.key,
    required this.enabled,
    required this.state,
    required this.child,
  });

  final bool enabled;
  final HomeSduiState state;
  final Widget child;

  @override
  State<TabSwipeDetector> createState() => _TabSwipeDetectorState();
}

class _TabSwipeDetectorState extends State<TabSwipeDetector> {
  // Minimum horizontal fling speed (logical px/s) that counts as a tab swipe.
  static const double _velocityThreshold = 320;
  bool _switching = false;

  Future<void> _handleDragEnd(DragEndDetails details) async {
    if (!widget.enabled || _switching) return;
    final velocity = details.primaryVelocity ?? 0;
    if (velocity.abs() < _velocityThreshold) return;

    final current = widget.state.activeTabIndex;
    if (current < 0) return;

    // Swipe left (negative velocity) → next tab; swipe right → previous tab.
    // Null at the ends, so there is no wrap past Home / Profile.
    final target =
        widget.state.swipeTargetFrom(current, forward: velocity < 0);
    if (target == null) return;

    _switching = true;
    try {
      await widget.state.selectTab(target);
    } finally {
      if (mounted) _switching = false;
    }
  }

  // Horizontal travel (logical px) required before the swipe claims the gesture
  // arena. Well above kTouchSlop (~18) so a card tap's micro-drift and vertical
  // scrolls never get claimed — the child InkWell.onTap / scrollable wins — and
  // only a deliberate sideways swipe switches tabs.
  static const double _swipeTouchSlop = 40;

  @override
  Widget build(BuildContext context) {
    // Keep the same tree when disabled: dropping the detector would remount the
    // child and reload the live IoT/Grid surfaces (e.g. on Grid fullscreen).
    return RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      gestures: <Type, GestureRecognizerFactory>{
        if (widget.enabled) HorizontalDragGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<
                HorizontalDragGestureRecognizer>(
          () => HorizontalDragGestureRecognizer(),
          (HorizontalDragGestureRecognizer instance) {
            instance
              ..onEnd = _handleDragEnd
              ..gestureSettings =
                  const DeviceGestureSettings(touchSlop: _swipeTouchSlop);
          },
        ),
      },
      child: widget.child,
    );
  }
}
