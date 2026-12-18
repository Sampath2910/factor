import 'dart:convert';
import 'dart:io';

import 'package:efactor_sdui/data/schema_repository.dart';
import 'package:efactor_sdui/services/schema_offline.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Server contract (api_schema.php): every page_no response has its own ETag;
// a matching If-None-Match returns 304 with an empty body. schemaRevision is
// in the X-Schema-Revision header and the top-level body. The app refetches
// only when the server revision is greater than the saved one.

Map<String, dynamic> _schema(String controlId) => <String, dynamic>{
      'schemaType': 'device-ui',
      'schemaVersion': '1.0.0',
      'paging': <String, dynamic>{
        'pageCount': 1,
        'pageNo': 1,
        'pages': <Map<String, dynamic>>[
          <String, dynamic>{'id': 'p1', 'pageNo': 1},
        ],
      },
      'pages': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'p1',
          'pageNo': 1,
          'controlIds': <String>[controlId],
        },
      ],
      'controls': <Map<String, dynamic>>[
        <String, dynamic>{'id': controlId, 'type': 'button'},
      ],
      'ui': <String, dynamic>{
        'type': 'column',
        'children': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'slide_1',
            'type': 'column',
            'properties': <String, dynamic>{'pageNo': '1'},
            'children': <Map<String, dynamic>>[
              <String, dynamic>{'id': controlId},
            ],
          },
        ],
      },
      'state': <String, dynamic>{
        'device': <String, dynamic>{'parameters': <String, dynamic>{}},
      },
    };

String _body(String controlId, {int? revision}) => jsonEncode(<String, dynamic>{
      'success': true,
      if (revision != null) 'schemaRevision': revision,
      'data': <String, dynamic>{'schema_json': _schema(controlId)},
    });

List<String> _controlIds(Map<String, dynamic> schema) =>
    (schema['controls'] as List).map((c) => (c as Map)['id'].toString()).toList();

class _Server {
  final List<http.Request> requests = <http.Request>[];
  late http.Response Function(http.Request request) respond;

  MockClient get client => MockClient((request) async {
        requests.add(request);
        return respond(request);
      });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  var seq = 0;
  late String model;
  late String node;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tempDir = Directory.systemTemp.createTempSync('schema_etag_test_');
    SchemaDiskCache.testDirectory = tempDir;
    // Unique ids per test: the repository's memory cache is static.
    seq++;
    model = 'ETAG_MODEL_$seq';
    node = 'ETAG_NODE_$seq';
  });

  tearDown(() {
    try {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    } catch (_) {}
    SchemaDiskCache.testDirectory = null;
  });

  Future<Map<String, dynamic>> refresh(SchemaRepository repo) =>
      repo.loadSchemaPage(
        modelId: model,
        nodeId: node,
        pageNo: 1,
        forceRefresh: true,
      );

  test('first download: gzip only, no validator; then 304 keeps saved copy',
      () async {
    final server = _Server()
      ..respond = (_) => http.Response(_body('1:pwr'), 200, headers: {
            'content-type': 'application/json',
            'etag': '"aaaabbbbccccddddeeeeffff00001111"',
            'x-schema-revision': '5',
          });
    final repo = SchemaRepository(client: server.client);

    final first = await refresh(repo);
    expect(_controlIds(first), <String>['1:pwr']);
    expect(server.requests.single.headers['Accept-Encoding'], 'gzip');
    expect(server.requests.single.headers.containsKey('If-None-Match'),
        isFalse);

    server.respond = (request) => request.headers['If-None-Match'] ==
            '"aaaabbbbccccddddeeeeffff00001111"'
        ? http.Response('', 304)
        : http.Response(_body('9:other'), 200,
            headers: {'content-type': 'application/json'});
    final second = await refresh(repo);
    expect(server.requests.last.headers['If-None-Match'],
        '"aaaabbbbccccddddeeeeffff00001111"');
    expect(_controlIds(second), <String>['1:pwr']);
    expect(second['_clientSchemaCacheHit'], isTrue);
  });

  test('200 whose X-Schema-Revision is not newer keeps the saved copy',
      () async {
    final server = _Server()
      ..respond = (_) => http.Response(_body('1:pwr'), 200, headers: {
            'content-type': 'application/json',
            'etag': '"tag-1"',
            'x-schema-revision': '5',
          });
    final repo = SchemaRepository(client: server.client);
    await refresh(repo);

    server.respond = (_) => http.Response(_body('9:other'), 200, headers: {
          'content-type': 'application/json',
          'etag': '"tag-2"',
          'x-schema-revision': '5',
        });
    expect(_controlIds(await refresh(repo)), <String>['1:pwr']);
  });

  test('body-level schemaRevision is used when the header is missing',
      () async {
    final server = _Server()
      ..respond = (_) => http.Response(_body('1:pwr', revision: 7), 200,
          headers: {'content-type': 'application/json'});
    final repo = SchemaRepository(client: server.client);
    await refresh(repo);

    server.respond = (_) => http.Response(_body('9:other', revision: 7), 200,
        headers: {'content-type': 'application/json'});
    expect(_controlIds(await refresh(repo)), <String>['1:pwr']);
  });

  test('a greater revision downloads, saves and becomes the new baseline',
      () async {
    final server = _Server()
      ..respond = (_) => http.Response(_body('1:pwr'), 200, headers: {
            'content-type': 'application/json',
            'etag': '"tag-1"',
            'x-schema-revision': '5',
          });
    final repo = SchemaRepository(client: server.client);
    await refresh(repo);

    server.respond = (_) => http.Response(_body('2:new'), 200, headers: {
          'content-type': 'application/json',
          'etag': '"tag-2"',
          'x-schema-revision': '6',
        });
    expect(_controlIds(await refresh(repo)), <String>['2:new']);

    // The new copy is saved: a normal (non-forced) open uses it, no request.
    final before = server.requests.length;
    final saved = await repo.loadSchemaPage(
      modelId: model,
      nodeId: node,
      pageNo: 1,
    );
    expect(_controlIds(saved), <String>['2:new']);
    expect(server.requests.length, before);

    // And the next check sends the new ETag.
    server.respond = (_) => http.Response('', 304);
    await refresh(repo);
    expect(server.requests.last.headers['If-None-Match'], '"tag-2"');
  });

  test('no saved copy on disk: no If-None-Match is sent', () async {
    final server = _Server()
      ..respond = (_) => http.Response(_body('1:pwr'), 200, headers: {
            'content-type': 'application/json',
            'etag': '"tag-1"',
            'x-schema-revision': '5',
          });
    final repo = SchemaRepository(client: server.client);
    await refresh(repo);

    // The saved page file is gone (e.g. storage cleared).
    for (final f in tempDir.listSync(recursive: true).whereType<File>()) {
      f.deleteSync();
    }
    server.respond = (_) => http.Response(_body('3:fresh'), 200, headers: {
          'content-type': 'application/json',
          'x-schema-revision': '5',
        });
    expect(_controlIds(await refresh(repo)), <String>['3:fresh']);
    expect(server.requests.last.headers.containsKey('If-None-Match'), isFalse);
  });

  test('old server without ETag / revision behaves exactly as before',
      () async {
    final server = _Server()
      ..respond = (_) => http.Response(_body('1:pwr'), 200,
          headers: {'content-type': 'application/json'});
    final repo = SchemaRepository(client: server.client);
    await refresh(repo);

    server.respond = (_) => http.Response(_body('4:changed'), 200,
        headers: {'content-type': 'application/json'});
    expect(_controlIds(await refresh(repo)), <String>['4:changed']);
    expect(server.requests.last.headers.containsKey('If-None-Match'), isFalse);
  });
}
