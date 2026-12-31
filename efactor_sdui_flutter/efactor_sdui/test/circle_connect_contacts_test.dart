import 'package:efactor_sdui/grid_sdui/grid_in_app_webview_page.dart';
import 'package:efactor_sdui/services/circle_connect_contacts_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final contacts = CircleConnectContactsService.instance;
  late List<String> calls;
  Object? Function(String method, Object? args)? answer;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    contacts.resetForTesting();
    calls = <String>[];
    answer = null;
    contacts.invokeOverride = (method, [args]) async {
      calls.add(method);
      return answer?.call(method, args);
    };
  });

  group('permission', () {
    test('answers pass through; anything unknown is denied', () async {
      for (final v in <String>['granted', 'limited', 'denied', 'not_asked']) {
        answer = (_, __) => v;
        expect((await contacts.status())['permission'], v);
      }
      answer = (_, __) => 'weird';
      expect((await contacts.request())['permission'], 'denied');
      answer = (_, __) => throw Exception('no native');
      expect((await contacts.status())['permission'], 'denied');
    });
  });

  group('getPage', () {
    test('only name + numbers; contacts without either are left out', () async {
      answer = (_, __) => <String, Object?>{
            'total': 3,
            'contacts': <Object?>[
              <String, Object?>{'name': 'Ravi Office', 'phones': <Object?>['+91 98765 43210']},
              <String, Object?>{'name': '', 'phones': <Object?>['123']},
              <String, Object?>{'name': 'No Number', 'phones': <Object?>[]},
            ],
          };
      final page = await contacts.getPage(offset: 0, limit: 500);
      expect(page['total'], 3);
      expect(page['contacts'], <Map<String, Object>>[
        <String, Object>{'name': 'Ravi Office', 'phones': <String>['+91 98765 43210']},
      ]);
    });

    test('without permission: rejected with denied', () async {
      answer = (_, __) => <String, Object?>{'error': 'denied'};
      await expectLater(contacts.getPage(offset: 0, limit: 500),
          throwsA(isA<ContactsError>().having((e) => e.code, 'code', 'denied')));
    });
  });

  group('setNames', () {
    test('saved per account (GRID ID), replaced, used for lookups', () async {
      await contacts.setNames('BFGRID1', <String, Object>{'A1': 'Amma', 'B2': 'Ravi Office'});
      expect(contacts.savedNameSync('A1'), 'Amma');
      expect(await CircleConnectContactsService.savedName('B2'), 'Ravi Office');
      await contacts.setNames('BFGRID1', <String, Object>{'B2': 'Ravi'});
      expect(contacts.savedNameSync('A1'), isNull);
      expect(contacts.savedNameSync('B2'), 'Ravi');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(CircleConnectContactsService.activeAccountKey), 'BFGRID1');
    });

    test('an empty list deletes it; logout deletes every list', () async {
      await contacts.setNames('G1', <String, Object>{'A1': 'Amma'});
      await contacts.setNames('G1', <String, Object>{});
      expect(await CircleConnectContactsService.savedName('A1'), isNull);
      await contacts.setNames('G2', <String, Object>{'A1': 'Amma'});
      await contacts.clearAll();
      expect(contacts.savedNameSync('A1'), isNull);
      expect(await CircleConnectContactsService.savedName('A1'), isNull);
    });

    test('empty account id is refused', () async {
      await expectLater(contacts.setNames(' ', <String, Object>{'A1': 'x'}),
          throwsA(isA<ContactsError>()));
    });
  });

  test('changes: at most one event per 30 s', () async {
    var events = 0;
    final sub = contacts.changed.listen((_) => events++);
    contacts.noteChanged();
    contacts.noteChanged();
    contacts.noteChanged();
    await Future<void>.delayed(Duration.zero);
    expect(events, 1);
    await sub.cancel();
    contacts.resetForTesting();
  });

  group('page', () {
    test('object first, then the ready event; token inside', () {
      final js = GridInAppWebViewPage.buildCircleConnectContactsJs('tk');
      expect(js, contains('var pageToken = "tk";'));
      expect(js.indexOf('window.CircleConnectContacts = {'),
          lessThan(js.indexOf("new Event('circleconnect-contacts-ready')")));
      for (final m in <String>['status', 'request', 'getPage', 'openSettings', 'setNames']) {
        expect(js, contains('$m: function'));
      }
    });

    test('only our site, or the offline page the app loaded', () {
      bool ok(String? u, {bool offline = false}) =>
          GridInAppWebViewPage.isContactsUrlAllowed(u, offlinePageLoadedByApp: offline);
      expect(ok('https://efactor.tech/grid-chat'), isTrue);
      expect(ok('http://efactor.tech/grid-chat'), isFalse);
      expect(ok('https://evil.example/'), isFalse);
      expect(ok('about:blank'), isFalse);
      expect(ok('about:blank', offline: true), isTrue);
      expect(ok(null, offline: true), isTrue);
    });
  });
}
