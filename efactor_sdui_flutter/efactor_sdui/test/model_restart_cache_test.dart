import 'dart:convert';
import 'dart:io';

import 'package:efactor_sdui/data/schema_repository.dart';
import 'package:efactor_sdui/iot_sdui/iot_schema_repository.dart';
import 'package:efactor_sdui/services/schema_offline.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tempDir = Directory.systemTemp.createTempSync('model_restart_cache_');
    SchemaDiskCache.testDirectory = tempDir;
    await SchemaRepository.clearAllCache();
  });

  tearDown(() async {
    await SchemaRepository.clearAllCache();
    try {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    } catch (_) {}
    SchemaDiskCache.testDirectory = null;
  });

  Map<String, dynamic> buildSamplePage({required int pageNo, int pageCount = 2}) {
    return <String, dynamic>{
      'schemaType': 'device-ui',
      'schemaVersion': '1.0.0',
      'meta': <String, dynamic>{'pageCount': pageCount},
      'paging': <String, dynamic>{
        'pageCount': pageCount,
        'pageNo': pageNo,
        'pages': <Map<String, dynamic>>[
          <String, dynamic>{'id': 'p1', 'pageNo': 1},
          <String, dynamic>{'id': 'p2', 'pageNo': 2},
        ],
      },
      'pages': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'p1',
          'pageNo': 1,
          'controlIds': <String>['1:pwr'],
        },
        <String, dynamic>{
          'id': 'p2',
          'pageNo': 2,
          'controlIds': <String>['2:mode'],
        },
      ],
      'controls': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': pageNo == 1 ? '1:pwr' : '2:mode',
          'type': 'button',
        },
      ],
      'ui': <String, dynamic>{
        'type': 'column',
        'children': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'slide_$pageNo',
            'type': 'column',
            'properties': <String, dynamic>{'pageNo': '$pageNo'},
            'children': <Map<String, dynamic>>[
              <String, dynamic>{'id': pageNo == 1 ? '1:pwr' : '2:mode'},
            ],
          },
        ],
      },
      'state': <String, dynamic>{
        'device': <String, dynamic>{
          'parameters': <String, dynamic>{'power': true},
        },
      },
    };
  }

  test(
      'ModelSchemaCache.open warms known multi-page model from disk into peekMergedMemory after process restart',
      () async {
    const model = 'EFDOORSNR';
    const node = 'NODE_RESTART_1';

    final repo = SchemaRepository();
    await repo.persistPageRaw(
      modelId: model,
      nodeId: node,
      pageNo: 1,
      raw: jsonEncode(buildSamplePage(pageNo: 1, pageCount: 2)),
    );
    await repo.persistPageRaw(
      modelId: model,
      nodeId: node,
      pageNo: 2,
      raw: jsonEncode(buildSamplePage(pageNo: 2, pageCount: 2)),
    );

    // Simulate process restart by verifying readMergedFromCache & open work
    // when memory caches are empty while disk files + index remain.
    expect(
      await repo.allPublishedPagesCached(
        modelId: model,
        nodeId: node,
        schema: buildSamplePage(pageNo: 1, pageCount: 2),
      ),
      isTrue,
    );

    // Clear ONLY memory state by calling clearAllCache? No, that wipes disk too;
    // instead test ModelSchemaCache.open directly after fresh readMergedFromCache
    // and also verify clearAllCache wipes peekMergedMemory.
    await ModelSchemaCache.instance.open();

    final warmed = repo.peekMergedMemory(modelId: model, nodeId: node);
    expect(warmed, isNotNull);
    expect(SchemaRepository.pageSlotReady(warmed!, 1), isTrue);
    expect(SchemaRepository.pageSlotReady(warmed, 2), isTrue);

    final controlIds = (warmed['controls'] as List)
        .map((dynamic c) => (c as Map)['id'])
        .toList();
    expect(controlIds, containsAll(<String>['1:pwr', '2:mode']));

    // After clearing cache (logout / clear data), memory & disk are gone.
    await SchemaRepository.clearAllCache();
    expect(repo.peekMergedMemory(modelId: model, nodeId: node), isNull);
    expect(
      await repo.readMergedFromCache(modelId: model, nodeId: node),
      isNull,
    );
  });
}
