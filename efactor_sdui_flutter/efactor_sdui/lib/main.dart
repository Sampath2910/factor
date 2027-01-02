import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'core/app_theme.dart';
import 'core/theme_controller.dart';
import 'auth_sdui/auth_gate.dart';
import 'auth_sdui/auth_state.dart';
import 'home_sdui/dynamic_home_sdui_page.dart';
import 'iot_sdui/dynamic_iot_sdui_page.dart';
import 'iot_sdui/iot_schema_repository.dart';
import 'grid_sdui/dynamic_grid_sdui_page.dart';
import 'grid_sdui/grid_in_app_webview_page.dart';
import 'grid_sdui/grid_offline_outbox_service.dart';
import 'device_sdui/device_ui_screen.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker_android/image_picker_android.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';

import 'services/call_permission_helper.dart';
import 'services/circle_connect_contacts_service.dart';
import 'services/crash_reporting.dart';
import 'services/efactor_cloud_service.dart';
import 'services/field_tracker_integration.dart';
import 'services/fresh_install_guard.dart';
import 'services/grid_chat_message_notification.dart';
import 'services/incoming_call_service.dart';
import 'services/location_startup_gate.dart';
import 'services/push_notification_bootstrap.dart';
import 'services/json_http.dart' show redactSecrets;
import 'services/schema_prefetch.dart';
import 'services/shared_link_service.dart';
import 'services/session_sign_out.dart';
import 'services/user_location_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Crash reporting first, so start-up crashes are recorded too (release
  // builds only; see CrashReporting).
  await CrashReporting.init();
  // Saved contact names for the incoming-call screen (Circle Connect No. 5).
  unawaited(CircleConnectContactsService.instance.loadCache());
  // Before anything reads the saved sign-in: a reinstalled iPhone app must not
  // open as the previous install's user (the Keychain survives an uninstall).
  await FreshInstallGuard.run();
  // Use Android's system Photo Picker (ACTION_PICK_IMAGES) for image_picker
  // instead of the ACTION_GET_CONTENT fallback, which opened the DocumentsUI
  // file manager on some devices (e.g. iQOO/Vivo, Android 14). Applies to the
  // openGallery bridge and the image/video <input type=file> path.
  if (defaultTargetPlatform == TargetPlatform.android) {
    final imagePickerImpl = ImagePickerPlatform.instance;
    if (imagePickerImpl is ImagePickerAndroid) {
      imagePickerImpl.useAndroidPhotoPicker = true;
    }
  }
  // Bound image memory cache to prevent unbounded RAM growth during scrolling:
  // both a byte ceiling (100 MB) and an object-count ceiling. The default count
  // limit is 1000 live images, which can fragment the heap on lower-memory
  // Android devices; 300 is ample for a feed while keeping the count bounded.
  PaintingBinding.instance.imageCache.maximumSizeBytes = 100 << 20;
  PaintingBinding.instance.imageCache.maximumSize = 300;
  // Load the persisted theme choice (defaults to dark) before the first frame
  // so there is no flash of the wrong theme at startup.
  await ThemeController.instance.load();
  if (kDebugMode) {
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null) {
        // Debug logs get shared while testing: hide sign-in codes, tokens
        // and keys (e.g. page URLs from onPageStarted / onPageFinished).
        // ignore: avoid_print
        print(redactSecrets(message));
      }
    };
    // ignore: avoid_print
    print('[Efactor] MAIN_STARTED_AUTH_INTEGRATED_BUILD');
  } else {
    debugPrint = (String? message, {int? wrapWidth}) {};
  }
  EfactorCloudService.instance.configureLogs();

  await IncomingCallService.instance.restorePendingAnswer();
  await GridChatMessageNotifications.instance.restorePendingOpen();
  await PushNotificationBootstrap.instance.captureColdStartAnswer();

  Map<String, dynamic>? initialAuthSchema;
  AuthState? initialAuthState;
  final pendingHandoff =
      IncomingCallService.instance.pendingAnswer != null ||
      IncomingCallService.instance.pendingRing != null ||
      GridChatMessageNotifications.instance.pendingOpen != null ||
      GridInAppWebViewPage.pendingTargetUrl != null;
  if (!pendingHandoff) {
    try {
      final schema = await SchemaLoadQueue.instance.loadAuth();
      initialAuthSchema = schema;
      initialAuthState = AuthState(schema);
      await initialAuthState.restoreSession();
      if (initialAuthState.isAuthenticated) {
        try {
          await LocationStartupGate.prewarm().timeout(
            const Duration(seconds: 2),
          );
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('[Main] Startup prewarm error: $e');
    }
  }

  runApp(
    AuthUiGate(
      authenticatedBuilder: _buildAuthenticatedFlow,
      initialSchema: initialAuthSchema,
      initialState: initialAuthState,
    ),
  );

  // Shared Grid-One / Grid-Chat links (App Links / Universal Links). Started
  // early so the cold-start link is caught; it opens after sign-in.
  SharedLinkService.instance.start();

  // Initialize push notifications and offline outbox sync asynchronously.
  unawaited(PushNotificationBootstrap.instance.initialize());
  unawaited(GridOfflineOutboxService.instance.initialize());
}

Widget _buildAuthenticatedFlow(BuildContext context, AuthState authState) {
  return AnswerFirstShell(authState: authState);
}

/// Cold-start Answer shows GRID Chat as the first screen. The home dashboard
/// stays unbuilt until there is no pending Answer.
class AnswerFirstShell extends StatefulWidget {
  const AnswerFirstShell({super.key, required this.authState});

  final AuthState authState;

  @override
  State<AnswerFirstShell> createState() => _AnswerFirstShellState();
}

class _AnswerFirstShellState extends State<AnswerFirstShell> {
  PendingCallAnswer? _latched;
  IncomingCallData? _latchedRing;
  PendingChatOpen? _latchedChat;
  String? _latchedTargetUrl;

  /// Call id whose handoff page the user already left. Its pending answer
  /// may still be set until delivered; it must not re-open the page.
  String? _exitedCallId;
  final IncomingCallService _calls = IncomingCallService.instance;
  final GridChatMessageNotifications _messages =
      GridChatMessageNotifications.instance;

  @override
  void initState() {
    super.initState();
    _calls.answerHandoffOwnedByShell = true;
    _adoptPending();
    _calls.pendingAnswerListenable.addListener(_onPending);
    _calls.pendingRingListenable.addListener(_onPending);
    _messages.pendingOpenListenable.addListener(_onPending);
    GridInAppWebViewPage.pendingTargetUrlListenable.addListener(_onPending);
  }

  @override
  void didUpdateWidget(covariant AnswerFirstShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    _adoptPending();
  }

  @override
  void dispose() {
    _calls.pendingAnswerListenable.removeListener(_onPending);
    _calls.pendingRingListenable.removeListener(_onPending);
    _messages.pendingOpenListenable.removeListener(_onPending);
    GridInAppWebViewPage.pendingTargetUrlListenable.removeListener(_onPending);
    if (_calls.answerHandoffOwnedByShell) {
      _calls.answerHandoffOwnedByShell = false;
    }
    super.dispose();
  }

  void _onPending() {
    if (!mounted) return;
    final beforeCall = _latched?.callId;
    final beforeRing = _latchedRing?.callId;
    final beforeChat = _latchedChat?.conversationId;
    final beforeCompose = _latchedChat?.compose;
    final beforeTarget = _latchedTargetUrl;
    _adoptPending();
    if (_latched?.callId != beforeCall ||
        _latchedRing?.callId != beforeRing ||
        _latchedChat?.conversationId != beforeChat ||
        _latchedChat?.compose != beforeCompose ||
        _latchedTargetUrl != beforeTarget) {
      setState(() {});
    }
  }

  void _adoptPending() {
    final token = widget.authState.accessToken?.trim();
    if (token != null && token.isNotEmpty) {
      _calls.activeAccessToken = token;
    }
    _calls.activeUserId = _userId();

    final pending = _calls.pendingAnswer;
    if (pending != null &&
        !_calls.navigatorCovered &&
        pending.callId != _exitedCallId) {
      if (_latched?.callId != pending.callId) {
        _latched = pending;
        _calls.logGridChatNavigation(pending.callId);
      }
      // Answer wins over a still-latched ring for the same/other call.
      _latchedRing = null;
      return;
    }
    if (_latched != null) return;

    // Full-screen ring (a call rang while the app was closed/locked and its
    // full-screen intent launched us). Shown until answered / declined / cancelled.
    final ring = _calls.pendingRing;
    if (ring != null && !_calls.navigatorCovered) {
      if (_latchedRing?.callId != ring.callId) {
        _latchedRing = ring;
        // Show the full-screen ring over the keyguard + turn the screen on.
        unawaited(CallPermissionHelper.wakeAndUnlock());
      }
      return;
    }
    if (_calls.pendingRing == null) _latchedRing = null;
    if (_latchedRing != null) return;

    final chat = _messages.pendingOpen;
    if (chat != null && !chat.needsJs && !_calls.navigatorCovered) {
      if (_latchedChat?.conversationId != chat.conversationId ||
          _latchedChat?.compose != chat.compose) {
        _latchedChat = chat;
        GridChatMessageNotifications.chatTrace(
          'GRID Chat navigation started',
          chat.conversationId,
          '',
        );
        unawaited(_messages.clearPendingOpen(reason: 'navigated'));
      }
      return;
    }
    if (_latchedChat != null) return;

    final pendingTarget = GridInAppWebViewPage.pendingTargetUrl;
    if (pendingTarget != null &&
        pendingTarget.isNotEmpty &&
        !_calls.navigatorCovered) {
      if (_latchedTargetUrl != pendingTarget) {
        _latchedTargetUrl = pendingTarget;
      }
      GridInAppWebViewPage.clearPendingTargetUrl();
      return;
    }
  }

  /// The handoff page was left (back button / edge swipe / web exit). The
  /// page is this shell's root widget, so there is no route to pop: clear the
  /// handoff and show Home, instead of the page replacing the whole signed-in
  /// shell with the Grid page.
  void _exitHandoff() {
    if (!mounted) return;
    setState(() {
      _exitedCallId = _latched?.callId ?? _exitedCallId;
      _latched = null;
      _latchedChat = null;
      _latchedTargetUrl = null;
    });
  }

  int? _userId() {
    final rawCandidates = <dynamic>[
      widget.authState.read('auth.userId'),
      widget.authState.read('auth.user_id'),
      widget.authState.read('auth.id'),
    ];
    for (final raw in rawCandidates) {
      if (raw is num) return raw.toInt();
      final parsed = int.tryParse(raw?.toString().trim() ?? '');
      if (parsed != null) return parsed;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final latched = _latched;
    if (latched != null) {
      return GridInAppWebViewPage(
        key: ValueKey<String>('answer-handoff-${latched.callId}'),
        uri: IncomingCallService.answerGridChatUri(latched),
        title: 'Circle Connect',
        showAppBar: false,
        accessToken: widget.authState.accessToken,
        userId: _userId(),
        onExit: _exitHandoff,
      );
    }
    final ring = _latchedRing;
    if (ring != null) {
      return IncomingCallScreen(
        key: ValueKey<String>('ring-${ring.callId}'),
        call: ring,
        onAccept: () {
          // Records the answer; this shell then rebuilds into the Circle
          // Connect WebView (answerHandoffOwnedByShell).
          unawaited(_calls.answerCall(ring, context: context));
          _calls.clearPendingRing();
        },
        onDecline: () async {
          await _calls.declineCall(ring);
          _calls.clearPendingRing();
          // The app was launched only for this ring (over the lock screen);
          // declining returns to the lock screen rather than revealing Home.
          await SystemNavigator.pop();
        },
      );
    }
    final chat = _latchedChat;
    if (chat != null) {
      return GridInAppWebViewPage(
        key: ValueKey<String>(
          'chat-handoff-${chat.conversationId}-${chat.compose}',
        ),
        uri: GridChatMessageNotifications.conversationUri(
          chat.conversationId,
          compose: chat.compose,
        ),
        title: 'Circle Connect',
        showAppBar: false,
        accessToken: widget.authState.accessToken,
        userId: _userId(),
        onExit: _exitHandoff,
      );
    }
    final targetUrl = _latchedTargetUrl;
    if (targetUrl != null && targetUrl.isNotEmpty) {
      return GridInAppWebViewPage(
        key: ValueKey<String>('target-handoff-$targetUrl'),
        uri: Uri.parse(targetUrl),
        title: 'Professional Space',
        showAppBar: false,
        accessToken: widget.authState.accessToken,
        userId: _userId(),
        onExit: _exitHandoff,
        authenticateTarget: true,
      );
    }
    return LocationStartupGate(
      initialReady: LocationStartupGate.isReady,
      child: AuthenticatedHomeGate(authState: widget.authState),
    );
  }
}

/// Temporary post-authentication bridge:
/// Home -> selected model -> existing DeviceConnectionGate -> dynamic SDUI.
class AuthenticatedHomeGate extends StatefulWidget {
  const AuthenticatedHomeGate({super.key, required this.authState});

  final AuthState authState;

  @override
  State<AuthenticatedHomeGate> createState() => _AuthenticatedHomeGateState();
}

class _AuthenticatedHomeGateState extends State<AuthenticatedHomeGate> {
  String? _initializedToken;

  @override
  void initState() {
    super.initState();
    _syncAuthenticatedServices();
  }

  @override
  void didUpdateWidget(covariant AuthenticatedHomeGate oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.authState.accessToken != widget.authState.accessToken) {
      _syncAuthenticatedServices();
    }
  }

  Future<void> _syncAuthenticatedServices() async {
    final token = widget.authState.accessToken?.trim() ?? '';

    if (token.isEmpty || token == _initializedToken) {
      return;
    }

    final email = widget.authState.read('auth.email')?.toString().trim();

    final username = widget.authState.read('auth.username')?.toString().trim();

    final identity = email != null && email.isNotEmpty ? email : username;

    if (!mounted) return;

    _initializedToken = token;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_startAuthenticatedBackground(token, identity));
      if (mounted) {
        unawaited(CallPermissionHelper.checkAndPromptIfNeeded(context));
      }
    });
  }

  Future<void> _startAuthenticatedBackground(
    String token,
    String? identity,
  ) async {
    final uid = _authenticatedUserId()?.toString() ?? '';
    // A shared Grid link tapped before / during sign-in opens now.
    SharedLinkService.instance.attachSession(
      accessToken: token,
      userId: _authenticatedUserId(),
    );
    if (uid.isNotEmpty) {
      // Prioritize push token registration immediately upon authentication
      // so backend has device token ready without waiting for schema prefetches.
      unawaited(
        PushNotificationBootstrap.instance.ensureTokenSynced(
          userId: uid,
          accessToken: token,
        ),
      );
    }

    // GPS field tracking — OPT-IN, gated OFF by default (no effect unless built
    // with --dart-define=ENABLE_FIELD_TRACKER=true). Started early and
    // independently so it never depends on cloud-init / schema prefetch.
    unawaited(
      FieldTrackerIntegration.instance.maybeStart(
        tokenProvider: () => widget.authState.accessToken ?? '',
        userId: uid,
        tenantId: widget.authState.read('auth.tenant_id')?.toString(),
      ),
    );

    await EfactorCloudService.instance.initialize(
      accessToken: token,
      username: identity,
    );
    await prefetchAuthenticatedSchemas(
      accessToken: token,
      userId: _authenticatedUserId(),
    );

    // Report current user location and device metadata on session establishment.
    unawaited(
      UserLocationService.instance.sendCurrentLocation(
        force: true,
        accessToken: token,
        userId: uid.isNotEmpty ? uid : null,
        email: identity?.contains('@') == true ? identity : null,
        username: identity?.contains('@') == false ? identity : null,
      ),
    );
  }

  int? _authenticatedUserId() {
    final rawCandidates = <dynamic>[
      widget.authState.read('auth.userId'),
      widget.authState.read('auth.user_id'),
      widget.authState.read('auth.id'),
    ];

    for (final raw in rawCandidates) {
      if (raw is num) {
        return raw.toInt();
      }

      final parsed = int.tryParse(raw?.toString().trim() ?? '');

      if (parsed != null) {
        return parsed;
      }
    }

    return null;
  }

  List<String>? _authenticatedRoles() {
    final rawCandidates = <dynamic>[
      widget.authState.read('auth.roles'),
      widget.authState.read('auth.role'),
      widget.authState.read('auth.userType'),
      widget.authState.read('auth.user_type'),
    ];

    for (final raw in rawCandidates) {
      if (raw is List) {
        final roles = raw
            .map((value) => value.toString().trim())
            .where((value) => value.isNotEmpty)
            .toList(growable: false);

        if (roles.isNotEmpty) {
          return roles;
        }
      }

      final single = raw?.toString().trim();

      if (single != null && single.isNotEmpty) {
        return <String>[single.toLowerCase()];
      }
    }

    return null;
  }

  String? _authenticatedEmail() {
    final raw = widget.authState.read('auth.email')?.toString().trim();

    return raw == null || raw.isEmpty ? null : raw;
  }

  String? _authenticatedUsername() {
    final raw = widget.authState.read('auth.username')?.toString().trim();

    return raw == null || raw.isEmpty ? null : raw;
  }

  /// 401 recovery for the IoT pages (e.g. Google Home status). Same steps as
  /// the device screens' onAuthenticationFailure: refresh the token first and
  /// only clear the session if the refresh also fails.
  Future<void> _recoverIotSessionAfter401() async {
    if (await widget.authState.refreshSession()) {
      return;
    }
    await _signOut();
  }

  /// Logout and every session-expiry path sign out the same way (push token
  /// unregistered, GPS stopped, shared-link session detached, caches and
  /// session cleared). See [signOutSession].
  Future<void> _signOut({bool disconnectCloud = false}) {
    return signOutSession(
      userId: _authenticatedUserId(),
      accessToken: widget.authState.accessToken,
      clearSession: () => widget.authState.clearSession(),
      disconnectCloud: disconnectCloud,
    );
  }

  @override
  Widget build(BuildContext context) {
    final currentUserId = _authenticatedUserId();
    final currentToken = widget.authState.accessToken ?? '';
    return DynamicHomeSduiPage(
          key: ValueKey<String>('home_user_${currentUserId ?? 0}_$currentToken'),
          accessToken: currentToken,
          refreshToken: widget.authState.refreshToken,
          userId: currentUserId,
          email: _authenticatedEmail(),
          username: _authenticatedUsername(),
          roles: _authenticatedRoles(),
          onAuthenticationFailure: _recoverIotSessionAfter401,
          onLogout: _signOut,
          onOpenDevice: ({
            required String modelId,
            required String nodeId,
            String? deviceName,
            bool? online,
          }) async {
            SchemaLoadQueue.instance.prioritizeDevice(
              modelId: modelId,
              nodeId: nodeId,
            );
            await Navigator.of(context).push<void>(
              MaterialPageRoute<void>(
                builder: (deviceContext) => DeviceUiScreen(
                  modelId: modelId,
                  nodeId: nodeId,
                  deviceName: deviceName,
                  accessToken: widget.authState.accessToken ?? '',
                  initialOnline: online,
                  onAuthenticationFailure: () async {
                    // Recover with a token refresh before logging out; only
                    // clear the session if the refresh also fails.
                    if (await widget.authState.refreshSession()) {
                      return;
                    }
                    await _signOut();
                  },
                  onDisconnect: () {
                    if (Navigator.of(deviceContext).canPop()) {
                      Navigator.of(deviceContext).pop();
                    }
                  },
                ),
              ),
            );
          },
          onOpenGrid: () async {
            final token = widget.authState.accessToken?.trim() ?? '';
            if (token.isEmpty) {
              throw StateError(
                'Cannot open Grid because the authenticated access token is empty.',
              );
            }
            SchemaLoadQueue.instance.prioritizeGrid(
              accessToken: token,
              userId: _authenticatedUserId(),
            );

            await Navigator.of(context).push<void>(
              MaterialPageRoute<void>(
                builder: (_) => DynamicGridSduiPage(
                  accessToken: token,
                  userId: _authenticatedUserId(),
                ),
              ),
            );
          },
          onOpenIot: () async {
            final token = widget.authState.accessToken?.trim() ?? '';
            if (token.isEmpty) {
              throw StateError(
                'Cannot open IoT because the authenticated access token is empty.',
              );
            }
            SchemaLoadQueue.instance.prioritizeIot(accessToken: token);

            await Navigator.of(context).push<void>(
              MaterialPageRoute<void>(
                builder: (_) => DynamicIotSduiPage(
                  accessToken: token,
                  source: IotSchemaSource.fromEnvironment(),
                  onAuthenticationFailure: _recoverIotSessionAfter401,
                  onOpenDevice: ({
                    required String modelId,
                    required String nodeId,
                    String? deviceName,
                    bool? online,
                  }) async {
                    SchemaLoadQueue.instance.prioritizeDevice(
                      modelId: modelId,
                      nodeId: nodeId,
                    );
                    await Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(
                        builder: (deviceContext) => DeviceUiScreen(
                          modelId: modelId,
                          nodeId: nodeId,
                          deviceName: deviceName,
                          accessToken: widget.authState.accessToken ?? '',
                          initialOnline: online,
                          onAuthenticationFailure: () async {
                            // Recover with a token refresh before logging out;
                            // only clear the session if the refresh also fails.
                            if (await widget.authState.refreshSession()) {
                              return;
                            }
                            await _signOut(disconnectCloud: true);
                          },
                          onDisconnect: () {
                            if (Navigator.of(deviceContext).canPop()) {
                              Navigator.of(deviceContext).pop();
                            }
                          },
                        ),
                      ),
                    );
                  },
                ),
              ),
            );
          },
    );
  }
}

/// First screen shown before the dynamic Device SDUI.
///
/// The model can now be prefilled by the temporary Home.
/// NODE_ID is still entered here because no node-selection backend contract
/// has been supplied yet.
class DeviceConnectionGate extends StatefulWidget {
  const DeviceConnectionGate({
    super.key,
    this.initialModelId = '',
    required this.accessToken,
    required this.onAuthenticationFailure,
    this.onBackToHome,
  });

  final String initialModelId;
  final String accessToken;
  final Future<void> Function() onAuthenticationFailure;
  final VoidCallback? onBackToHome;

  @override
  State<DeviceConnectionGate> createState() => _DeviceConnectionGateState();
}

class _DeviceConnectionGateState extends State<DeviceConnectionGate> {
  String? _modelId;
  String? _nodeId;

  void _connect({required String modelId, required String nodeId}) {
    if (widget.accessToken.isNotEmpty &&
        !EfactorCloudService.instance.cloudConnected) {
      unawaited(
        EfactorCloudService.instance.initialize(
          accessToken: widget.accessToken,
        ),
      );
    }
    setState(() {
      _modelId = modelId.trim();
      _nodeId = nodeId.trim();
    });
  }

  void _disconnect() {
    setState(() {
      _modelId = null;
      _nodeId = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final modelId = _modelId;
    final nodeId = _nodeId;

    if (modelId == null || nodeId == null) {
      return ConnectionEntryApp(
        initialModelId: modelId ?? widget.initialModelId,
        initialNodeId: nodeId ?? '',
        onConnect: _connect,
        onBack: widget.onBackToHome,
      );
    }

    return DeviceUiScreen(
      modelId: modelId,
      nodeId: nodeId,
      accessToken: widget.accessToken,
      onAuthenticationFailure: widget.onAuthenticationFailure,
      onDisconnect: _disconnect,
    );
  }
}

class ConnectionEntryApp extends StatelessWidget {
  const ConnectionEntryApp({
    super.key,
    required this.initialModelId,
    required this.initialNodeId,
    required this.onConnect,
    this.onBack,
  });

  final String initialModelId;
  final String initialNodeId;
  final void Function({required String modelId, required String nodeId})
      onConnect;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: ThemeController.instance,
      builder: (context, _) => MaterialApp(
        title: 'Device Connection',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light.copyWith(
          textTheme:
              GoogleFonts.poppinsTextTheme(AppTheme.light.textTheme),
        ),
        darkTheme: AppTheme.dark.copyWith(
          textTheme: GoogleFonts.poppinsTextTheme(AppTheme.dark.textTheme),
        ),
        themeMode: ThemeController.instance.materialThemeMode,
        home: ConnectionEntryScreen(
          initialModelId: initialModelId,
          initialNodeId: initialNodeId,
          onConnect: onConnect,
          onBack: onBack,
        ),
      ),
    );
  }
}

class ConnectionEntryScreen extends StatefulWidget {
  const ConnectionEntryScreen({
    super.key,
    required this.initialModelId,
    required this.initialNodeId,
    required this.onConnect,
    this.onBack,
  });

  final String initialModelId;
  final String initialNodeId;
  final void Function({required String modelId, required String nodeId})
      onConnect;
  final VoidCallback? onBack;

  @override
  State<ConnectionEntryScreen> createState() => _ConnectionEntryScreenState();
}

class _ConnectionEntryScreenState extends State<ConnectionEntryScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _modelController;
  late final TextEditingController _nodeController;

  @override
  void initState() {
    super.initState();
    _modelController = TextEditingController(text: widget.initialModelId);
    _nodeController = TextEditingController(text: widget.initialNodeId);
  }

  @override
  void dispose() {
    _modelController.dispose();
    _nodeController.dispose();
    super.dispose();
  }

  String? _requiredValue(String? value, String fieldName) {
    if (value == null || value.trim().isEmpty) {
      return '$fieldName is required';
    }
    return null;
  }

  void _submit() {
    FocusScope.of(context).unfocus();

    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }

    widget.onConnect(
      modelId: _modelController.text,
      nodeId: _nodeController.text,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: scheme.surface,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: Card(
                elevation: 0,
                color: scheme.surfaceContainerLowest,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(24),
                  side: BorderSide(color: scheme.outlineVariant),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (widget.onBack != null) ...[
                          Align(
                            alignment: Alignment.centerLeft,
                            child: IconButton(
                              tooltip: 'Back to Home',
                              onPressed: widget.onBack,
                              icon: const Icon(Icons.arrow_back_rounded),
                            ),
                          ),
                          const SizedBox(height: 6),
                        ],
                        Icon(
                          Icons.hub_outlined,
                          size: 54,
                          color: scheme.primary,
                        ),
                        const SizedBox(height: 18),
                        Text(
                          'Connect Device',
                          textAlign: TextAlign.center,
                          style: Theme.of(context)
                              .textTheme
                              .headlineSmall
                              ?.copyWith(fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Enter the model and node identifiers '
                          'to load the live schema.',
                          textAlign: TextAlign.center,
                          style: Theme.of(context)
                              .textTheme
                              .bodyMedium
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                        const SizedBox(height: 28),
                        TextFormField(
                          controller: _modelController,
                          textInputAction: TextInputAction.next,
                          autocorrect: false,
                          enableSuggestions: false,
                          decoration: const InputDecoration(
                            labelText: 'ENTER MODEL_ID',
                            hintText: 'Model ID',
                            prefixIcon: Icon(Icons.devices_other),
                            border: OutlineInputBorder(),
                          ),
                          validator: (value) =>
                              _requiredValue(value, 'MODEL_ID'),
                        ),
                        const SizedBox(height: 16),
                        TextFormField(
                          controller: _nodeController,
                          textInputAction: TextInputAction.done,
                          autocorrect: false,
                          enableSuggestions: false,
                          decoration: const InputDecoration(
                            labelText: 'ENTER NODE_ID',
                            hintText: 'Node ID',
                            prefixIcon: Icon(Icons.memory_outlined),
                            border: OutlineInputBorder(),
                          ),
                          validator: (value) =>
                              _requiredValue(value, 'NODE_ID'),
                          onFieldSubmitted: (_) => _submit(),
                        ),
                        const SizedBox(height: 22),
                        FilledButton(
                          onPressed: _submit,
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(52),
                          ),
                          child: const Text(
                            'CONNECT',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.8,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
