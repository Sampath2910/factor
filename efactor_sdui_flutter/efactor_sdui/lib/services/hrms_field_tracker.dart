import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:connectivity_plus/connectivity_plus.dart';
// Reuse the field-tracker package's GPS source: it already runs the Android
// foreground service + iOS background location updates, so fixes keep arriving
// while the app is backgrounded/locked. Everything else here is HRMS-specific.
import 'package:efactor_field_tracker/efactor_field_tracker.dart'
    show GpsSource, GeolocatorGpsSource, GpsFix;
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/widgets.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Status reported back to the HRMS web page (mirrors the agreed
/// `efactor-field-tracker` event `status` enum).
enum HrmsTrackerStatus {
  active,
  backgroundPermissionNeeded,
  stopped,
  failed,
  authExpired,
}

/// Wire value for [HrmsTrackerStatus].
String hrmsTrackerStatusWire(HrmsTrackerStatus s) {
  switch (s) {
    case HrmsTrackerStatus.active:
      return 'active';
    case HrmsTrackerStatus.backgroundPermissionNeeded:
      return 'background_permission_needed';
    case HrmsTrackerStatus.stopped:
      return 'stopped';
    case HrmsTrackerStatus.failed:
      return 'failed';
    case HrmsTrackerStatus.authExpired:
      return 'auth_expired';
  }
}

/// Formats a timestamp as UTC ISO 8601 with a `Z` suffix (e.g.
/// `2026-12-07T14:17:00.000Z`) for `captured_at_device`/`sent_at_device`.
/// The server normalizes timestamps itself and reads naive wall-clock as UTC,
/// so we always send an explicit zone.
String formatUtcIso(DateTime d) => d.toUtc().toIso8601String();

/// RFC 4122 v4 UUID (no `uuid` package; a few lines of `Random.secure`).
String _uuidV4() {
  final r = Random.secure();
  final b = List<int>.generate(16, (_) => r.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40; // version 4
  b[8] = (b[8] & 0x3f) | 0x80; // variant 1
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
      '${h.substring(16, 20)}-${h.substring(20)}';
}

/// One buffered GPS point in the HRMS `location.php` shape. [clientUuid] is the
/// server's idempotency key — generated once and repeated verbatim on retries.
class HrmsTrackPoint {
  HrmsTrackPoint({
    required this.clientUuid,
    required this.sessionId,
    required this.seq,
    required this.lat,
    required this.lng,
    required this.capturedAt,
    required this.appState,
    this.accuracyM,
    this.speedMps,
    this.heading,
  });

  final String clientUuid;
  final int sessionId;
  final int seq;
  final double lat;
  final double lng;
  final DateTime capturedAt;
  final String appState;
  final double? accuracyM;
  final double? speedMps;
  final double? heading;

  /// Permanently rejected by the server (e.g. capture outside session): kept in
  /// the buffer for later review but never resent. Late sync of closed sessions
  /// is a pending joint contract.
  bool parked = false;
  String? failReason;

  /// Body shape for `points[]` in `location.php?action=batch`. Each point
  /// carries its own [sessionId]; the server rejects mismatched/reassigned ones.
  Map<String, dynamic> toApiJson() => <String, dynamic>{
        'session_id': sessionId,
        'client_uuid': clientUuid,
        'latitude': lat,
        'longitude': lng,
        if (accuracyM != null) 'accuracy_meters': accuracyM,
        // shortcut: Geolocator reports 0.0 when stationary with no "unknown"
        // signal, so we omit (→ null) only when the platform gives null.
        if (speedMps != null) 'speed_mps': speedMps,
        if (heading != null) 'heading': heading,
        'captured_at_device': formatUtcIso(capturedAt),
        'sequence_no': seq, // diagnostic only; dedup is by client_uuid
        'app_state': appState,
        'provider': 'native_gps',
      };

  Map<String, dynamic> _store() => <String, dynamic>{
        'uid': clientUuid,
        'sid': sessionId,
        'seq': seq,
        'lat': lat,
        'lng': lng,
        'cap': capturedAt.toUtc().toIso8601String(),
        'app': appState,
        if (accuracyM != null) 'acc': accuracyM,
        if (speedMps != null) 'spd': speedMps,
        if (heading != null) 'hdg': heading,
        if (parked) 'parked': true,
        if (failReason != null) 'reason': failReason,
      };

  static HrmsTrackPoint? _restore(Map<String, dynamic> m) {
    final uid = m['uid']?.toString();
    final sid = (m['sid'] as num?)?.toInt();
    final lat = (m['lat'] as num?)?.toDouble();
    final lng = (m['lng'] as num?)?.toDouble();
    final cap = DateTime.tryParse(m['cap']?.toString() ?? '');
    if (uid == null || sid == null || lat == null || lng == null || cap == null) {
      return null;
    }
    return HrmsTrackPoint(
      clientUuid: uid,
      sessionId: sid,
      seq: (m['seq'] as num?)?.toInt() ?? 0,
      lat: lat,
      lng: lng,
      capturedAt: cap,
      appState: m['app']?.toString() ?? 'foreground',
      accuracyM: (m['acc'] as num?)?.toDouble(),
      speedMps: (m['spd'] as num?)?.toDouble(),
      heading: (m['hdg'] as num?)?.toDouble(),
    )
      ..parked = m['parked'] == true
      ..failReason = m['reason']?.toString();
  }
}

enum _PostResult { ok, auth, transient }

/// Outcome of one batch POST. For [_PostResult.ok], [acked] are the client_uuids
/// the server stored (including duplicate retries) and [failed] maps permanently
/// rejected client_uuids to their reason.
class _BatchResult {
  _BatchResult(this.outcome, {this.acked = const {}, this.failed = const {}});
  final _PostResult outcome;
  final Set<String> acked;
  final Map<String, String> failed;
}

/// Parses a `location.php?action=batch` 2xx body. [hasAcks] is true when the
/// response carries per-point `data.acknowledgments[]` (HRMS V2.1): then [acked]
/// are stored client_uuids (incl. duplicates) and [failed] maps permanently
/// rejected ones to their reason/message. When false (a not-yet-upgraded
/// endpoint), callers must fall back to the `data.saved`/`data.failed` counts.
@visibleForTesting
({
  bool hasAcks,
  Set<String> acked,
  Map<String, String> failed,
  int? savedCount,
  int? failedCount,
}) parseBatchAcks(String respBody) {
  final acked = <String>{};
  final failed = <String, String>{};
  try {
    final j = jsonDecode(respBody);
    final data = j is Map ? j['data'] : null;
    final savedCount = data is Map ? (data['saved'] as num?)?.toInt() : null;
    final failedCount = data is Map ? (data['failed'] as num?)?.toInt() : null;
    final acks = data is Map ? data['acknowledgments'] : null;
    if (acks is List) {
      for (final a in acks) {
        if (a is! Map) continue;
        final uid = a['client_uuid']?.toString();
        if (uid == null) continue;
        if (a['success'] == true) {
          acked.add(uid); // includes duplicate:true retries
        } else {
          // Some backend paths still return a descriptive message, not a code.
          failed[uid] = a['reason']?.toString() ??
              a['message']?.toString() ??
              'rejected';
        }
      }
      return (
        hasAcks: true,
        acked: acked,
        failed: failed,
        savedCount: savedCount,
        failedCount: failedCount,
      );
    }
    return (
      hasAcks: false,
      acked: acked,
      failed: failed,
      savedCount: savedCount,
      failedCount: failedCount,
    );
  } catch (_) {/* malformed → treat as legacy with unknown counts */}
  return (
    hasAcks: false,
    acked: acked,
    failed: failed,
    savedCount: null,
    failedCount: null,
  );
}

/// Native background GPS tracker for HRMS Field Operations (Phase 1).
///
/// The HRMS web page owns the session lifecycle (start/stop + link-secure) and
/// hands us the `session_id` + base URL via the WebView bridge. We then sample
/// GPS continuously — including while backgrounded/locked — and POST batches to
/// `location.php?action=batch` plus periodic `heartbeat.php`, authenticating
/// with the WebView's `ci_session` cookie (supplied by [cookieProvider]).
///
/// No FCM here (Phase 2). Cookie expiry (~2h idle, server doesn't renew on
/// tracking posts) surfaces as [HrmsTrackerStatus.authExpired]: we keep
/// buffering, tell the web, and auto-resume once a post succeeds again.
class HrmsFieldTracker with WidgetsBindingObserver {
  HrmsFieldTracker._();
  static final HrmsFieldTracker instance = HrmsFieldTracker._();

  @visibleForTesting
  GpsSource gps = const GeolocatorGpsSource();

  static const Duration _locationInterval = Duration(seconds: 30);
  static const Duration _flushInterval = Duration(seconds: 60);
  static const Duration _heartbeatInterval = Duration(seconds: 60);
  static const int _maxBatch = 500; // server hard cap
  static const int _maxBuffer = 5000; // cap offline backlog
  static const Duration _maxFixAge = Duration(minutes: 2); // drop stale fixes
  // Exponential backoff for transient upload failures (timeout/5xx/429): the
  // same points+UUIDs are retried after 60s·2^n, capped at 15 min.
  static const Duration _backoffBase = Duration(seconds: 60);
  static const Duration _backoffMax = Duration(minutes: 15);
  // v2: points now carry client_uuid + session_id; v1 rows (no uuid, naive-tz
  // timestamps) can't be sent under the new contract, so they're abandoned.
  static const String _persistKey = 'efactor.hrms_tracker.buffer_v2';

  int? _sessionId;
  String? _baseUrl;
  Future<String> Function()? _cookieProvider;
  void Function(HrmsTrackerStatus status, {String? message, String? code})?
      _onStatus;

  StreamSubscription<GpsFix>? _gpsSub;
  StreamSubscription<ServiceStatus>? _svcSub;
  Timer? _flushTimer;
  Timer? _heartbeatTimer;
  final List<HrmsTrackPoint> _buffer = <HrmsTrackPoint>[];
  int _seq = 0;
  bool _running = false;
  bool _authExpired = false;
  bool _flushing = false;
  DateTime? _backoffUntil;
  int _transientStreak = 0;
  String _appState = 'foreground';
  String _permState = 'granted';

  /// True while the OS location service is OFF during an active session. The
  /// WebView host listens to this to show/hide a blocking "turn on location"
  /// screen; tracking resumes automatically once the service is re-enabled.
  final ValueNotifier<bool> locationBlocked = ValueNotifier<bool>(false);

  bool get isRunning => _running;

  /// Starts background tracking for [sessionId]. Safe to call again with a new
  /// session (restarts). [cookieProvider] returns the current `ci_session`
  /// cookie string (e.g. from the WebView cookie store).
  Future<void> start({
    required int sessionId,
    required String baseUrl,
    required Future<String> Function() cookieProvider,
    required void Function(HrmsTrackerStatus status, {String? message, String? code})
        onStatus,
  }) async {
    _onStatus = onStatus;
    _cookieProvider = cookieProvider;
    _baseUrl = baseUrl.replaceAll(RegExp(r'/+$'), '');
    _sessionId = sessionId;
    _authExpired = false;

    // Keep any points buffered from a previous run so they aren't lost.
    await _loadPersisted();

    // Permission (not the location toggle) must be granted to run at all. A
    // disabled location *service* is recoverable — we keep the session and the
    // service monitor re-arms GPS when the user turns it back on — so it does
    // not fail the start.
    final permOk = await _ensurePermissionGranted();
    if (!permOk) {
      _emit(HrmsTrackerStatus.failed,
          message: 'Location permission denied', code: 'no_permission');
      return;
    }

    if (!_running) {
      WidgetsBinding.instance.addObserver(this);
      _running = true;
    }
    _appState = _currentAppState();
    _startServiceMonitor(); // watch the location toggle for the whole session
    _flushTimer?.cancel();
    _flushTimer = Timer.periodic(_flushInterval, (_) => unawaited(_flush()));
    _heartbeatTimer?.cancel();
    _heartbeatTimer =
        Timer.periodic(_heartbeatInterval, (_) => unawaited(_heartbeat()));

    if (await _serviceEnabled()) {
      locationBlocked.value = false;
      _permState = 'granted';
      _startGps();
      _emit(HrmsTrackerStatus.active);
    } else {
      // Location is off right now: show the screen, keep buffering/heartbeat,
      // and let the service monitor start GPS the moment it comes back on.
      _onLocationServiceOff();
    }
    unawaited(_heartbeat()); // immediate first heartbeat
  }

  /// Reacts to the OS location service being turned OFF during a session: raise
  /// the blocking screen, stop the (now-erroring) GPS stream, and report it.
  void _onLocationServiceOff() {
    _permState = 'disabled';
    locationBlocked.value = true;
    _gpsSub?.cancel();
    _gpsSub = null;
    _emit(HrmsTrackerStatus.backgroundPermissionNeeded,
        code: 'location_off',
        message: 'Location is turned off. Turn it on to keep tracking your '
            'visit.');
  }

  /// Subscribes to location on/off changes for the lifetime of the session so
  /// tracking survives the user toggling location mid-travel.
  void _startServiceMonitor() {
    _svcSub?.cancel();
    _svcSub = Geolocator.getServiceStatusStream().listen((status) {
      if (_sessionId == null) return;
      if (status == ServiceStatus.enabled) {
        locationBlocked.value = false;
        _permState = 'granted';
        _startGps();
        _emit(HrmsTrackerStatus.active);
        unawaited(_flush()); // push anything buffered while it was off
      } else {
        _onLocationServiceOff();
      }
    }, onError: (Object _) {/* transient platform-channel hiccup */});
  }

  Future<bool> _serviceEnabled() async {
    try {
      return await Geolocator.isLocationServiceEnabled();
    } catch (_) {
      return false;
    }
  }

  /// Stops tracking and flushes anything still buffered.
  Future<void> stop() async {
    if (!_running && _sessionId == null) return;
    _flushTimer?.cancel();
    _flushTimer = null;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    await _gpsSub?.cancel();
    _gpsSub = null;
    await _svcSub?.cancel();
    _svcSub = null;
    locationBlocked.value = false; // tear down the "turn on location" screen
    await _flush(); // best-effort final upload
    if (_running) {
      WidgetsBinding.instance.removeObserver(this);
      _running = false;
    }
    final hadSession = _sessionId != null;
    _sessionId = null;
    if (hadSession) _emit(HrmsTrackerStatus.stopped);
  }

  /// Opens the OS app-settings page so the user can grant "Allow all the time".
  /// Wired to HRMS's background-permission guide / "Retry native GPS" button via
  /// the bridge `{action:'open_settings'}` message (Android 11+ can only grant
  /// background location from Settings, not a prompt).
  Future<void> openLocationSettings() async {
    try {
      await Geolocator.openAppSettings();
    } catch (_) {/* best-effort */}
  }

  /// Opens the OS *location services* screen (the master on/off toggle), used by
  /// the "turn on location" screen when the service itself is disabled — this is
  /// different from [openLocationSettings], which opens the app's permission page.
  Future<void> openDeviceLocationSettings() async {
    try {
      await Geolocator.openLocationSettings();
    } catch (_) {/* best-effort */}
  }

  void _startGps() {
    _gpsSub?.cancel();
    _gpsSub = gps
        .fixStream(intervalSeconds: _locationInterval.inSeconds)
        .listen(_onFix, onError: (Object e) {
      debugPrint('[HrmsFieldTracker] gps error: $e');
      unawaited(_onGpsStreamError());
    });
  }

  /// The position stream errored/ended (commonly because the user turned
  /// location off — Geolocator terminates the stream). Distinguish a disabled
  /// service (raise the screen; the monitor resumes on re-enable) from a
  /// transient error (re-subscribe after a short delay so tracking self-heals).
  Future<void> _onGpsStreamError() async {
    if (_sessionId == null) return;
    _gpsSub = null;
    if (!await _serviceEnabled()) {
      _onLocationServiceOff();
      return;
    }
    Future<void>.delayed(const Duration(seconds: 10), () {
      if (_sessionId != null && _gpsSub == null && !locationBlocked.value) {
        _startGps();
      }
    });
  }

  void _onFix(GpsFix fix) {
    final sid = _sessionId;
    if (sid == null) return;
    final recorded = fix.recordedAt ?? DateTime.now();
    // #7: reject stale cached fixes (e.g. a last-known location replayed late);
    // the server also rejects captures >60s in the future / before session start.
    if (DateTime.now().difference(recorded).abs() > _maxFixAge) return;
    _buffer.add(HrmsTrackPoint(
      clientUuid: _uuidV4(),
      sessionId: sid,
      seq: ++_seq,
      lat: fix.lat,
      lng: fix.lng,
      capturedAt: recorded,
      appState: _appState,
      accuracyM: fix.accuracyM,
      speedMps: fix.speedMps,
      heading: fix.heading,
    ));
    if (_buffer.length > _maxBuffer) {
      _buffer.removeRange(0, _buffer.length - _maxBuffer); // drop oldest
    }
    unawaited(_persist());
    if (_buffer.length >= _maxBatch) unawaited(_flush());
  }

  /// Head run of sendable points sharing one session_id (never mix sessions in
  /// one batch; parked points are skipped, not sent).
  List<HrmsTrackPoint> _nextBatch() {
    final out = <HrmsTrackPoint>[];
    int? session;
    for (final p in _buffer) {
      if (p.parked) continue;
      session ??= p.sessionId;
      if (p.sessionId != session) break;
      out.add(p);
      if (out.length >= _maxBatch) break;
    }
    return out;
  }

  Future<void> _flush() async {
    if (_flushing || _sessionId == null) return;
    if (_backoffUntil != null && DateTime.now().isBefore(_backoffUntil!)) return;
    _flushing = true;
    try {
      final batch = _nextBatch();
      if (batch.isEmpty) return;
      final res = await _postBatch(batch);
      switch (res.outcome) {
        case _PostResult.ok:
          // Remove only individually acknowledged points; park permanent
          // failures (kept for review, never resent); leave anything neither
          // acked nor failed to retry next tick.
          _buffer.removeWhere((p) => res.acked.contains(p.clientUuid));
          for (final p in _buffer) {
            final reason = res.failed[p.clientUuid];
            if (reason != null) {
              p.parked = true;
              p.failReason = reason;
            }
          }
          _transientStreak = 0;
          _backoffUntil = null;
          await _persist();
          _clearAuthExpired();
        case _PostResult.auth:
          _markAuthExpired(); // auth recovery, not backoff
        case _PostResult.transient:
          _scheduleBackoff(); // keep buffered + same UUIDs, retry later
      }
    } finally {
      _flushing = false;
    }
  }

  void _scheduleBackoff() {
    _transientStreak++;
    // Clamp the shift (cap is reached by ~n=4 anyway) so the multiply can't
    // overflow on a long outage.
    final shift = (_transientStreak - 1).clamp(0, 16);
    final delay = _backoffBase * (1 << shift);
    _backoffUntil =
        DateTime.now().add(delay > _backoffMax ? _backoffMax : delay);
  }

  Future<_BatchResult> _postBatch(List<HrmsTrackPoint> pts) async {
    final cookie = await _cookie();
    if (cookie.isEmpty) return _BatchResult(_PostResult.auth);
    final body = jsonEncode(<String, dynamic>{
      'session_id': pts.first.sessionId,
      'batch_id': 'NAT-${DateTime.now().millisecondsSinceEpoch}-${pts.first.seq}',
      'points': pts.map((p) => p.toApiJson()).toList(),
    });
    try {
      final r = await http
          .post(
            Uri.parse('$_baseUrl/API/V1/Tracking/location.php?action=batch'),
            headers: _headers(cookie),
            body: body,
          )
          .timeout(const Duration(seconds: 20));
      if (r.statusCode == 401) return _BatchResult(_PostResult.auth);
      if (r.statusCode >= 200 && r.statusCode < 300) {
        return _parseAcks(r.body, pts);
      }
      return _BatchResult(_PostResult.transient);
    } catch (_) {
      return _BatchResult(_PostResult.transient);
    }
  }

  /// Turns a 2xx batch response into removals/parks. With per-point acks we use
  /// them directly. Without them (legacy endpoint), we accept the whole batch as
  /// synced ONLY when the server reports every submitted point saved and none
  /// failed (HRMS V2.1 rule); otherwise we keep the points and retry, since a
  /// legacy 2xx can hide partial success.
  _BatchResult _parseAcks(String respBody, List<HrmsTrackPoint> pts) {
    final a = parseBatchAcks(respBody);
    if (a.hasAcks) {
      return _BatchResult(_PostResult.ok, acked: a.acked, failed: a.failed);
    }
    if (a.savedCount == pts.length && (a.failedCount ?? 0) == 0) {
      return _BatchResult(_PostResult.ok,
          acked: pts.map((p) => p.clientUuid).toSet());
    }
    return _BatchResult(_PostResult.transient); // partial/unknown → retry
  }

  Future<void> _heartbeat() async {
    if (_sessionId == null) return;
    final cookie = await _cookie();
    if (cookie.isEmpty) {
      _markAuthExpired();
      return;
    }
    bool online = true;
    try {
      final c = await Connectivity().checkConnectivity();
      online = !c.contains(ConnectivityResult.none);
    } catch (_) {}
    final body = jsonEncode(<String, dynamic>{
      'session_id': _sessionId,
      'app_state': _appState,
      'network_state': online ? 'online' : 'offline',
      'gps_permission_state': _permState,
      'location_permission_state': _permState,
      'sent_at_device': formatUtcIso(DateTime.now()),
    });
    try {
      final r = await http
          .post(
            Uri.parse('$_baseUrl/API/V1/Tracking/heartbeat.php'),
            headers: _headers(cookie),
            body: body,
          )
          .timeout(const Duration(seconds: 20));
      if (r.statusCode == 401) {
        _markAuthExpired();
      } else if (r.statusCode >= 200 && r.statusCode < 300) {
        _clearAuthExpired();
      }
    } catch (_) {/* transient; next tick retries */}
  }

  Map<String, String> _headers(String cookie) => <String, String>{
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        'Cookie': cookie,
      };

  Future<String> _cookie() async {
    try {
      return (await _cookieProvider?.call() ?? '').trim();
    } catch (_) {
      return '';
    }
  }

  void _markAuthExpired() {
    if (_authExpired) return;
    _authExpired = true;
    _emit(HrmsTrackerStatus.authExpired,
        message: 'Session expired — reopen HRMS or log in again',
        code: '401');
  }

  void _clearAuthExpired() {
    if (!_authExpired) return;
    _authExpired = false;
    _emit(HrmsTrackerStatus.active);
  }

  void _emit(HrmsTrackerStatus s, {String? message, String? code}) {
    debugPrint('[HrmsFieldTracker] status=${hrmsTrackerStatusWire(s)} '
        'session=$_sessionId buffer=${_buffer.length}');
    _onStatus?.call(s, message: message, code: code);
  }

  /// Requests location *permission* (not the service toggle; that's handled by
  /// the service monitor). Returns false only when permission is denied so
  /// tracking can't run at all. Signals [HrmsTrackerStatus.backgroundPermissionNeeded]
  /// when only whileInUse is granted (foreground works, background needs "Always").
  Future<bool> _ensurePermissionGranted() async {
    try {
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) {
        p = await Geolocator.requestPermission();
      }
      if (p == LocationPermission.denied ||
          p == LocationPermission.deniedForever) {
        _permState = 'denied';
        return false;
      }
      if (p != LocationPermission.always) {
        // Foreground is granted; background/locked GPS needs "Always". On iOS a
        // second request surfaces the "Allow all the time" prompt, so it's worth
        // trying. On Android 11+ it can't prompt (only Settings grants it) and
        // some OEMs route a second request straight to Settings, which is the
        // inconsistent jump users see — so we don't re-request there; the
        // open_settings guide handles the upgrade instead.
        if (defaultTargetPlatform == TargetPlatform.iOS) {
          p = await Geolocator.requestPermission();
        }
        if (p != LocationPermission.always) {
          _emit(HrmsTrackerStatus.backgroundPermissionNeeded,
              code: 'needs_always');
        }
      }
      return true;
    } catch (e) {
      debugPrint('[HrmsFieldTracker] permission check failed: $e');
      _permState = 'denied';
      return false;
    }
  }

  String _currentAppState() {
    final s = WidgetsBinding.instance.lifecycleState;
    return s == AppLifecycleState.resumed ? 'foreground' : 'background';
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // shortcut: 'locked' isn't reliably distinguishable from 'background' on
    // Android; report foreground/background only.
    _appState = state == AppLifecycleState.resumed ? 'foreground' : 'background';
  }

  Future<void> _persist() async {
    try {
      final p = await SharedPreferences.getInstance();
      final rows = _buffer.map((e) => jsonEncode(e._store())).toList();
      await p.setStringList(_persistKey, rows);
    } catch (_) {}
  }

  Future<void> _loadPersisted() async {
    if (_buffer.isNotEmpty) return;
    try {
      final p = await SharedPreferences.getInstance();
      final rows = p.getStringList(_persistKey) ?? const <String>[];
      for (final row in rows) {
        final m = jsonDecode(row);
        if (m is Map<String, dynamic>) {
          final pt = HrmsTrackPoint._restore(m);
          if (pt != null) {
            _buffer.add(pt);
            if (pt.seq > _seq) _seq = pt.seq;
          }
        }
      }
    } catch (_) {}
  }

  @visibleForTesting
  List<HrmsTrackPoint> debugBuffer() => List.unmodifiable(_buffer);
}
