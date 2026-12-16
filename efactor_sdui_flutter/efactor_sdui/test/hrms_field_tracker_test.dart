import 'package:efactor_sdui/services/hrms_field_tracker.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('formatUtcIso', () {
    test('emits UTC ISO 8601 with a Z suffix', () {
      expect(
        formatUtcIso(DateTime.utc(2026, 1, 5, 9, 7, 3)),
        '2026-01-05T09:07:03.000Z',
      );
      // A non-UTC input is converted to UTC (ends in Z, never a +offset).
      expect(formatUtcIso(DateTime(2026, 12, 25, 23, 59, 59)), endsWith('Z'));
    });
  });

  group('location-off recovery surface', () {
    test('locationBlocked starts false and is a reusable notifier', () {
      // The WebView host listens to this to show/hide the "turn on location"
      // screen; it must begin clear (no screen before a session blocks).
      expect(HrmsFieldTracker.instance.locationBlocked.value, isFalse);
    });

    test('the location_off status rides the background_permission_needed wire',
        () {
      // The efactor-field-tracker event enum is locked, so a disabled service
      // is reported on this status (differentiated by the code), and it must
      // map to a value the web whitelist accepts.
      expect(
        hrmsTrackerStatusWire(HrmsTrackerStatus.backgroundPermissionNeeded),
        'background_permission_needed',
      );
    });
  });

  group('HrmsTrackPoint.toApiJson', () {
    test('includes uuid, session, native provider; UTC time; omits nulls', () {
      final p = HrmsTrackPoint(
        clientUuid: 'c45f708c-9852-4cff-8f3b-17880d1b8449',
        sessionId: 9,
        seq: 7,
        lat: 19.0765,
        lng: 72.8780,
        capturedAt: DateTime.utc(2026, 12, 5, 10, 50, 30),
        appState: 'background',
        accuracyM: 15,
      );
      final j = p.toApiJson();
      expect(j['client_uuid'], 'c45f708c-9852-4cff-8f3b-17880d1b8449');
      expect(j['session_id'], 9);
      expect(j['latitude'], 19.0765);
      expect(j['longitude'], 72.8780);
      expect(j['accuracy_meters'], 15);
      expect(j['sequence_no'], 7);
      expect(j['app_state'], 'background');
      expect(j['provider'], 'native_gps');
      expect(j['captured_at_device'], '2026-12-05T10:50:30.000Z');
      expect(j.containsKey('speed_mps'), isFalse);
      expect(j.containsKey('heading'), isFalse);
    });
  });

  group('parseBatchAcks', () {
    test('splits acknowledged (incl. duplicates) from failed points', () {
      const body = '''
      {"success":true,"data":{"saved":2,"failed":1,"acknowledgments":[
        {"index":0,"client_uuid":"a","success":true,"duplicate":false},
        {"index":1,"client_uuid":"b","success":true,"duplicate":true},
        {"index":2,"client_uuid":"c","success":false,"reason":"capture_outside_session"}
      ]}}''';
      final r = parseBatchAcks(body);
      expect(r.hasAcks, isTrue);
      expect(r.acked, {'a', 'b'});
      expect(r.failed, {'c': 'capture_outside_session'});
    });

    test('falls back to message when a failure has no reason code', () {
      const body = '''
      {"data":{"acknowledgments":[
        {"client_uuid":"x","success":false,"message":"session closed"}
      ]}}''';
      expect(parseBatchAcks(body).failed, {'x': 'session closed'});
    });

    test('legacy response surfaces saved/failed counts, no acks', () {
      final r = parseBatchAcks('{"data":{"saved":5,"failed":0}}');
      expect(r.hasAcks, isFalse);
      expect(r.savedCount, 5);
      expect(r.failedCount, 0);
    });

    test('malformed body is treated as legacy with unknown counts', () {
      final r = parseBatchAcks('not json');
      expect(r.hasAcks, isFalse);
      expect(r.savedCount, isNull);
    });
  });

  group('hrmsTrackerStatusWire', () {
    test('maps every status to its wire value', () {
      expect(hrmsTrackerStatusWire(HrmsTrackerStatus.active), 'active');
      expect(hrmsTrackerStatusWire(HrmsTrackerStatus.backgroundPermissionNeeded),
          'background_permission_needed');
      expect(hrmsTrackerStatusWire(HrmsTrackerStatus.stopped), 'stopped');
      expect(hrmsTrackerStatusWire(HrmsTrackerStatus.failed), 'failed');
      expect(hrmsTrackerStatusWire(HrmsTrackerStatus.authExpired), 'auth_expired');
    });
  });
}
