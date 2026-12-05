import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
// Reuse the field-tracker package's GPS source: it already runs the Android
// foreground service + iOS background location updates, so fixes keep arriving
// while the app is backgrounded/locked. Everything else here is HRMS-specific.
import 'package:efactor_field_tracker/efactor_field_tracker.dart'
    show GpsSource, GeolocatorGpsSource, GpsFix;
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

/// Formats a timestamp as the HRMS Tracking API's `"YYYY-MM-DD HH:MM:SS"`
/// (device wall-clock; the field is `captured_at_device`/`sent_at_device`).
/// shortcut: sends device-local time with no timezone; confirm the server reads
/// it as device-local (not UTC) if cross-timezone reporting is ever needed.
String formatDeviceTime(DateTime d) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)} '
      '${two(d.hour)}:${two(d.minute)}:${two(d.second)}';
}

/// One buffered GPS point in the HRMS `location.php` shape.
@immutable
class HrmsTrackPoint {
  const HrmsTrackPoint({
    required this.seq,
    required this.lat,
    required this.lng,
    required this.capturedAt,
    required this.appState,
    this.accuracyM,
    this.speedMps,
    this.heading,
  });

  final int seq;
  final double lat;
  final double lng;
  final DateTime capturedAt;
  final String appState;
  final double? accuracyM;
  final double? speedMps;
  final double? heading;

  /// Body shape for `points[]` in `location.php?action=batch`.
  Map<String, dynamic> toApiJson() => <String, dynamic>{
        'latitude': lat,
        'longitude': lng,
        if (accuracyM != null) 'accuracy_meters': accuracyM,
        if (speedMps != null) 'speed_mps': speedMps,
        if (heading != null) 'heading': heading,
        'captured_at_device': formatDeviceTime(capturedAt),
        'sequence_no': seq,
        'app_state': appState,
        'provider': 'native_gps',
      };

  Map<String, dynamic> _store() => <String, dynamic>{
        'seq': seq,
        'lat': lat,
        'lng': lng,
        'cap': capturedAt.toIso8601String(),
        'app': appState,
        if (accuracyM != null) 'acc': accuracyM,
        if (speedMps != null) 'spd': speedMps,
        if (heading != null) 'hdg': heading,
      };

  static HrmsTrackPoint? _restore(Map<String, dynamic> m) {
    final lat = (m['lat'] as num?)?.toDouble();
    final lng = (m['lng'] as num?)?.toDouble();
    final cap = DateTime.tryParse(m['cap']?.toString() ?? '');
    if (lat == null || lng == null || cap == null) return null;
    return HrmsTrackPoint(
      seq: (m['seq'] as num?)?.toInt() ?? 0,
      lat: lat,
      lng: lng,
      capturedAt: cap,
      appState: m['app']?.toString() ?? 'foreground',
      accuracyM: (m['acc'] as num?)?.toDouble(),
      speedMps: (m['spd'] as num?)?.toDouble(),
      heading: (m['hdg'] as num?)?.toDouble(),
    );
  }
}

enum _PostResult { ok, auth, transient }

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
  static const String _persistKey = 'efactor.hrms_tracker.buffer_v1';

  int? _sessionId;
  String? _baseUrl;
  Future<String> Function()? _cookieProvider;
  void Function(HrmsTrackerStatus status, {String? message, String? code})?
      _onStatus;

  StreamSubscription<GpsFix>? _gpsSub;
  Timer? _flushTimer;
  Timer? _heartbeatTimer;
  final List<HrmsTrackPoint> _buffer = <HrmsTrackPoint>[];
  int _seq = 0;
  bool _running = false;
  bool _authExpired = false;
  bool _flushing = false;
  String _appState = 'foreground';
  String _permState = 'granted';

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

    final available = await _ensurePermission();
    if (!available) {
      _emit(HrmsTrackerStatus.failed,
          message: 'Location permission or service unavailable', code: 'no_location');
      return;
    }

    if (!_running) {
      WidgetsBinding.instance.addObserver(this);
      _running = true;
    }
    _appState = _currentAppState();
    _startGps();
    _flushTimer?.cancel();
    _flushTimer = Timer.periodic(_flushInterval, (_) => unawaited(_flush()));
    _heartbeatTimer?.cancel();
    _heartbeatTimer =
        Timer.periodic(_heartbeatInterval, (_) => unawaited(_heartbeat()));
    _emit(HrmsTrackerStatus.active);
    unawaited(_heartbeat()); // immediate first heartbeat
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
    await _flush(); // best-effort final upload
    if (_running) {
      WidgetsBinding.instance.removeObserver(this);
      _running = false;
    }
    final hadSession = _sessionId != null;
    _sessionId = null;
    if (hadSession) _emit(HrmsTrackerStatus.stopped);
  }

  void _startGps() {
    _gpsSub?.cancel();
    _gpsSub = gps
        .fixStream(intervalSeconds: _locationInterval.inSeconds)
        .listen(_onFix, onError: (Object e) {
      debugPrint('[HrmsFieldTracker] gps error: $e');
    });
  }

  void _onFix(GpsFix fix) {
    _buffer.add(HrmsTrackPoint(
      seq: ++_seq,
      lat: fix.lat,
      lng: fix.lng,
      capturedAt: fix.recordedAt ?? DateTime.now(),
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

  Future<void> _flush() async {
    if (_flushing || _buffer.isEmpty || _sessionId == null) return;
    _flushing = true;
    try {
      final batch = _buffer.take(_maxBatch).toList(growable: false);
      final result = await _postBatch(batch);
      switch (result) {
        case _PostResult.ok:
          // Remove only on success → never re-send accepted points (the server
          // does not dedupe). shortcut: a 2xx lost in transit after the server
          // saved can still duplicate; acceptable until server-side idempotency.
          _buffer.removeRange(0, batch.length);
          await _persist();
          _clearAuthExpired();
        case _PostResult.auth:
          _markAuthExpired();
        case _PostResult.transient:
          break; // keep buffered, retry next tick
      }
    } finally {
      _flushing = false;
    }
  }

  Future<_PostResult> _postBatch(List<HrmsTrackPoint> pts) async {
    final cookie = await _cookie();
    if (cookie.isEmpty) return _PostResult.auth;
    final body = jsonEncode(<String, dynamic>{
      'session_id': _sessionId,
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
      if (r.statusCode == 401) return _PostResult.auth;
      if (r.statusCode >= 200 && r.statusCode < 300) return _PostResult.ok;
      return _PostResult.transient;
    } catch (_) {
      return _PostResult.transient;
    }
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
      'sent_at_device': formatDeviceTime(DateTime.now()),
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

  /// Requests location permission; returns false only when tracking can't run
  /// at all. Signals [HrmsTrackerStatus.backgroundPermissionNeeded] when only
  /// whileInUse is granted (foreground works, background needs "Always").
  Future<bool> _ensurePermission() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        _permState = 'denied';
        return false;
      }
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) {
        p = await Geolocator.requestPermission();
      }
      if (p == LocationPermission.denied ||
          p == LocationPermission.deniedForever) {
        _permState = 'denied';
        return false;
      }
      _permState = 'granted';
      if (p != LocationPermission.always) {
        // whileInUse: foreground tracking works, but locked/background needs
        // the user to grant "Allow all the time". Tell the web so it can guide.
        _emit(HrmsTrackerStatus.backgroundPermissionNeeded);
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
