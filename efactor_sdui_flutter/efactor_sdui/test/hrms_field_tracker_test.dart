import 'package:efactor_sdui/services/hrms_field_tracker.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('formatDeviceTime', () {
    test('formats as YYYY-MM-DD HH:MM:SS with zero padding', () {
      expect(
        formatDeviceTime(DateTime(2026, 1, 5, 9, 7, 3)),
        '2026-01-05 09:07:03',
      );
      expect(
        formatDeviceTime(DateTime(2026, 12, 25, 23, 59, 59)),
        '2026-12-25 23:59:59',
      );
    });
  });

  group('HrmsTrackPoint.toApiJson', () {
    test('includes required fields + native provider, omits null optionals', () {
      final p = HrmsTrackPoint(
        seq: 7,
        lat: 19.0765,
        lng: 72.8780,
        capturedAt: DateTime(2026, 12, 5, 10, 50, 30),
        appState: 'background',
        accuracyM: 15,
      );
      final j = p.toApiJson();
      expect(j['latitude'], 19.0765);
      expect(j['longitude'], 72.8780);
      expect(j['accuracy_meters'], 15);
      expect(j['sequence_no'], 7);
      expect(j['app_state'], 'background');
      expect(j['provider'], 'native_gps');
      expect(j['captured_at_device'], '2026-12-05 10:50:30');
      expect(j.containsKey('speed_mps'), isFalse);
      expect(j.containsKey('heading'), isFalse);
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
