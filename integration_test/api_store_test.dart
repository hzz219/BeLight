import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as path;
import 'package:pure_deficit/database.dart';
import 'package:sqflite/sqflite.dart';

import 'upgrade_test.dart' show legacySchema;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('unreadable legacy credentials leave the offline ledger usable', (
    tester,
  ) async {
    for (final raw in ['{', '{"base":17,"key":["bad"]}']) {
      FlutterSecureStorage.setMockInitialValues({'api_key': raw});
      final name = 'qa-corrupt-${DateTime.now().microsecondsSinceEpoch}.db';
      final file = path.join(await getDatabasesPath(), name);
      final store = await LocalDb.open(filename: name);
      try {
        expect(await store.apis.list(), isEmpty);
        expect(await store.db.query('food_library'), hasLength(45));
        expect(await const FlutterSecureStorage().read(key: 'api_key'), raw);
      } finally {
        await store.db.close();
        await deleteDatabase(file);
      }
    }
  });

  testWidgets('v2 upgrade and secure configuration migration are repeatable', (
    tester,
  ) async {
    const base = 'https://legacy.invalid/v1', key = 'synthetic-test-credential';
    FlutterSecureStorage.setMockInitialValues({
      'api_key': jsonEncode({'base': base, 'key': key}),
    });
    final filename = 'qa-store-${DateTime.now().microsecondsSinceEpoch}.db';
    final file = path.join(await getDatabasesPath(), filename);
    final old = await openDatabase(
      file,
      version: 2,
      onCreate: (db, _) async {
        for (final sql in legacySchema) {
          await db.execute(sql);
        }
        await LocalDb.upgrade(db, 1, 2);
      },
    );
    await old.insert('profiles', {
      'id': 11,
      'name': '旧角色',
      'sex': '女',
      'age': 30,
      'height': 165,
      'start': 75,
      'target': 66,
      'days': null,
      'activity': 1.2,
      'diet': '',
      'limits': '',
      'began': '2026-07-01',
    });
    await old.insert('days', {
      'profile_id': 11,
      'logical_date': '2026-07-01',
      'style': 'calm',
      'budget': 1630,
      'base': 2000,
    });
    await old.insert('meal_logs', {
      'id': 4,
      'profile_id': 11,
      'logical_date': '2026-07-01',
      'category': '早餐',
      'name': '豆浆',
      'kcal': 80,
      'comment': '',
      'warning': 0,
      'created': '2026-07-01T08:20:00',
    });
    await old.insert('prefs', {'key': 'url', 'value': base});
    await old.insert('prefs', {'key': 'model', 'value': 'legacy-model'});
    final oldBackup = jsonEncode({
      'format': 'PureDeficit',
      'version': 2,
      for (final table in LocalDb.tables) table: await old.query(table),
    });
    await old.close();
    var store = await LocalDb.open(filename: filename);
    addTearDown(() async {
      await store.db.close();
      await deleteDatabase(file);
    });
    for (var i = 0; i < 2; i++) {
      await LocalDb.upgrade(store.db, 1, LocalDb.version);
      await store.apis.migrateLegacy();
      final provider = (await store.apis.list()).single;
      expect(provider.name, '默认 API');
      expect(provider.modelName, 'legacy-model');
      expect(provider.baseUrl, base);
      expect(provider.isActive, isTrue);
      expect(await store.apis.keyFor(provider.id), key);
      expect(
        await store.apis.keyFor(provider.id, baseUrl: 'https://other.invalid'),
        isEmpty,
      );
      expect(await const FlutterSecureStorage().read(key: 'api_key'), isNull);
      final day = (await store.db.query('days')).single;
      expect(day['adviceByStyleJson'], '{}');
      expect(day['lastAutoRefreshAt'], isNull);
      expect(day['lastAdviceDataSignature'], isNull);
      expect(day['planAdviceRevision'], 0);
      expect(day['planAdvicePending'], 0);
      expect((await store.db.query('meal_logs')).single['kcal'], 80);
      expect(await store.exportJson(), isNot(contains(key)));
      expect(
        jsonEncode(await store.db.query('api_providers')),
        isNot(contains(key)),
      );
      await store.importJson(oldBackup);
      await store.db.close();
      store = await LocalDb.open(filename: filename);
    }
    await store.db.update('days', {
      'adviceByStyleJson': '{"calm":"测试建议"}',
      'lastAutoRefreshAt': 1234,
      'lastAdviceDataSignature': '80|0|1',
      'planAdviceRevision': 7,
      'planAdvicePending': 1,
    });
    final currentBackup = await store.exportJson();
    final v2 = jsonDecode(oldBackup);
    final v1Backup = jsonEncode({
      'format': 'PureDeficit',
      'version': 1,
      for (final table in LocalDb.legacyTables)
        table: table == 'entries' ? v2['meal_logs'] : v2[table],
    });
    for (final backup in [v1Backup, oldBackup]) {
      await store.importJson(backup);
      final day = (await store.db.query('days')).single;
      expect(day['planAdviceRevision'], 0);
      expect(day['planAdvicePending'], 0);
      expect((await store.db.query('meal_logs')).single['kcal'], 80);
    }
    await store.importJson(currentBackup);
    expect(await store.exportJson(), currentBackup);
    expect(jsonDecode(currentBackup)['version'], LocalDb.version);
    for (final (field, invalid) in [
      ('planAdviceRevision', -1),
      ('planAdviceRevision', 1.5),
      ('planAdvicePending', 2),
      ('planAdvicePending', '1'),
    ]) {
      final broken = jsonDecode(currentBackup);
      broken['days'][0][field] = invalid;
      await expectLater(
        store.importJson(jsonEncode(broken)),
        throwsFormatException,
      );
      expect(await store.exportJson(), currentBackup);
    }
    for (final badCache in ['{', '[]', '{"fire":15}', '{"unknown":"value"}']) {
      final broken = jsonDecode(currentBackup);
      broken['days'][0]['adviceByStyleJson'] = badCache;
      await expectLater(
        store.importJson(jsonEncode(broken)),
        throwsFormatException,
      );
      expect(await store.exportJson(), currentBackup);
    }
    final id = (await store.apis.active())!.id;
    await store.apis.remove(id);
    await store.apis.migrateLegacy();
    expect(await store.apis.active(), isNull);
    expect(await const FlutterSecureStorage().read(key: 'api_key_$id'), isNull);
  });

  testWidgets(
    'v3 upgrade and backup preserve cached advice, providers and usage',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final filename = 'qa-v3-plan-${DateTime.now().microsecondsSinceEpoch}.db';
      final file = path.join(await getDatabasesPath(), filename);
      final old = await openDatabase(
        file,
        version: 3,
        onCreate: (db, _) async {
          for (final sql in legacySchema) {
            await db.execute(sql);
          }
          await LocalDb.upgrade(db, 1, 3);
        },
      );
      await old.rawInsert(
        "INSERT INTO profiles(id,name,sex,age,height,start,target,activity,diet,limits,began) VALUES(1,'测试','女',30,165,75,66,1.2,'','','2026-12-01')",
      );
      final oldDay = {
        'profile_id': 1,
        'logical_date': '2026-12-01',
        'style': 'calm',
        'budget': 1600,
        'base': 2000,
        'adviceByStyleJson': '{"calm":"原建议"}',
        'lastAutoRefreshAt': 2345,
        'lastAdviceDataSignature': '0|0|0',
      };
      await old.insert('days', oldDay);
      final v3Backup = jsonEncode({
        'format': 'PureDeficit',
        'version': 3,
        for (final table in LocalDb.tables) table: await old.query(table),
      });
      final apis = ApiStore(old);
      await apis.save(
        name: '保留的 API',
        baseUrl: 'https://local.invalid/v1',
        modelName: 'model',
        key: 'synthetic',
      );
      final provider = (await apis.active())!;
      await old.insert('api_usage_logs', {
        'provider_id': provider.id,
        'logical_date': '2026-12-01',
        'request_type': 'test',
        'model_name': 'model',
        'prompt_tokens': 3,
        'completion_tokens': 2,
        'total_tokens': 5,
        'is_estimated': 0,
        'latency_ms': 1,
        'is_success': 1,
        'created_at': 2345,
      });
      await old.close();
      final store = await LocalDb.open(filename: filename);
      addTearDown(() async {
        await store.db.close();
        await deleteDatabase(file);
      });
      expect(await store.db.getVersion(), LocalDb.version);
      await LocalDb.upgrade(store.db, 3, 4);
      final migrated = {
        ...oldDay,
        'planAdviceRevision': 0,
        'planAdvicePending': 0,
      };
      expect((await store.db.query('days')).single, migrated);
      await store.db.update('days', {
        'planAdviceRevision': 5,
        'planAdvicePending': 1,
      });
      await LocalDb.upgrade(store.db, 3, 4);
      expect((await store.db.query('days')).single['planAdviceRevision'], 5);
      await store.importJson(v3Backup);
      expect((await store.db.query('days')).single, migrated);
      expect((await store.apis.active())!.id, provider.id);
      expect(await store.apis.keyFor(provider.id), 'synthetic');
      expect((await store.apis.stats()).totalTokens, 5);
    },
  );

  testWidgets(
    'active fallback, provider deletion, logical day and usage totals',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final filename = 'qa-usage-${DateTime.now().microsecondsSinceEpoch}.db';
      final store = await LocalDb.open(filename: filename), apis = store.apis;
      addTearDown(() async {
        await store.db.close();
        await deleteDatabase(path.join(await getDatabasesPath(), filename));
      });
      expect(await apis.list(), isEmpty);
      for (final name in ['A', 'B', 'C']) {
        await apis.save(
          name: name,
          baseUrl: 'https://$name.invalid/v1',
          modelName: 'model-$name',
          key: 'key-$name',
        );
      }
      final ids = (await apis.list()).map((p) => p.id).toList();
      expect((await apis.active())!.id, ids[0]);
      await Future.wait([apis.activate(ids[1]), apis.activate(ids[2])]);
      expect((await apis.list()).where((p) => p.isActive), hasLength(1));
      await apis.activate(ids[2]);
      await expectLater(apis.activate('missing-id'), throwsFormatException);
      expect((await apis.active())!.id, ids[2]);
      await apis.save(
        id: ids[1],
        name: 'B2',
        baseUrl: 'https://new.invalid',
        modelName: 'new-model',
        key: 'new-key',
      );
      expect((await apis.find(ids[1]))!.name, 'B2');
      expect(await apis.keyFor(ids[1]), 'new-key');
      expect(
        await apis.keyFor(ids[1], baseUrl: 'https://B.invalid/v1'),
        isNot('new-key'),
      );
      Future<void> log(
        String id,
        String day,
        int input,
        int output, {
        bool ok = true,
      }) => store.db.insert('api_usage_logs', {
        'provider_id': id,
        'logical_date': day,
        'request_type': 'test',
        'model_name': 'used-model',
        'prompt_tokens': input,
        'completion_tokens': output,
        'total_tokens': input + output,
        'is_estimated': 0,
        'latency_ms': 6,
        'is_success': ok ? 1 : 0,
        'created_at': 1,
      });
      await log(ids[0], '2026-11-29', 20, 3);
      await log(ids[2], '2026-11-30', 2, 4);
      await apis.remove(ids[2]);
      expect((await apis.active())!.id, ids[0]);
      await log(ids[2], '2026-11-30', 10, 0, ok: false);
      await log(ids[1], '2026-10-01', 40, 1);
      final stats = await apis.stats(now: DateTime(2026, 12, 1, 3, 59));
      expect(stats.todayTokens, 16);
      expect(stats.todayRequests, 2);
      expect(stats.totalTokens, 80);
      expect(stats.days.length, 7);
      expect(stats.days.keys.first, '2026-11-24');
      expect(stats.days.values.toList(), [0, 0, 0, 0, 0, 23, 16]);
      final deleted = stats.providers.singleWhere((p) => p.deleted);
      expect(deleted.todayPrompt, 12);
      expect(deleted.todayCompletion, 4);
      expect(deleted.totalRequests, 2);
      expect(deleted.modelName, 'used-model');
      expect((await apis.stats(now: DateTime(2026, 12, 1, 4))).todayTokens, 0);
      await apis.clearUsage();
      expect((await apis.stats()).totalTokens, 0);
      expect(await apis.list(), hasLength(2));
      expect(await apis.keyFor(ids[1]), 'new-key');
      await apis.remove(ids[0]);
      expect((await apis.active())!.id, ids[1]);
      await apis.remove(ids[1]);
      expect(await apis.active(), isNull);
    },
  );
}
