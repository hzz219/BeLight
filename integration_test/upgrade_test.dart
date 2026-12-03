import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/domain.dart';
import 'package:pure_deficit/ledger.dart';

// Actual V1 schema. All test records are synthetic and live in a separate database.
const legacySchema = [
  """CREATE TABLE profiles(id INTEGER PRIMARY KEY,name TEXT NOT NULL CHECK(length(trim(name))>0),sex TEXT NOT NULL CHECK(sex IN ('男','女')),age INTEGER NOT NULL CHECK(age BETWEEN 1 AND 120),height REAL NOT NULL CHECK(height>0),start REAL NOT NULL,target REAL NOT NULL CHECK(target>0 AND target<start),days INTEGER CHECK(days>0),activity REAL NOT NULL CHECK(activity IN (1.2,1.35,1.5)),diet TEXT NOT NULL,limits TEXT NOT NULL,began TEXT NOT NULL)""",
  """CREATE TABLE days(profile_id INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE, logical_date TEXT NOT NULL,style TEXT NOT NULL CHECK(style IN ('light','calm','fire')),budget INTEGER NOT NULL,base INTEGER NOT NULL,PRIMARY KEY(profile_id,logical_date))""",
  """CREATE TABLE weights(profile_id INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE, logical_date TEXT NOT NULL,kg REAL NOT NULL CHECK(kg>0),PRIMARY KEY(profile_id,logical_date))""",
  """CREATE TABLE entries(id INTEGER PRIMARY KEY,profile_id INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE, logical_date TEXT NOT NULL,category TEXT NOT NULL CHECK(category IN ('早餐','午餐','晚餐','加餐','运动')),name TEXT NOT NULL CHECK(length(trim(name))>0),kcal INTEGER NOT NULL CHECK(typeof(kcal)='integer' AND kcal>=0),comment TEXT NOT NULL,warning INTEGER NOT NULL CHECK(warning IN (0,1)),created TEXT NOT NULL)""",
  """CREATE INDEX entries_by_day ON entries(profile_id,logical_date)""",
  """CREATE TABLE prefs(key TEXT PRIMARY KEY,value TEXT NOT NULL)""",
];
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'V1 upgrade, offline checkout, AI promotion and backup round trip',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final name = 'qa-${DateTime.now().microsecondsSinceEpoch}.db',
          path = p.join(await getDatabasesPath(), name),
          day = logicalDate();
      final old = await openDatabase(
        path,
        version: 1,
        onCreate: (db, _) async {
          for (final sql in legacySchema) {
            await db.execute(sql);
          }
        },
      );
      await old.insert('profiles', {
        'id': 7,
        'name': '测试角色',
        'sex': '女',
        'age': 30,
        'height': 168,
        'start': 75,
        'target': 65,
        'days': null,
        'activity': 1.2,
        'diet': '',
        'limits': '',
        'began': day,
      });
      await old.insert('weights', {
        'profile_id': 7,
        'logical_date': day,
        'kg': 71.8,
      });
      final common = {
        'profile_id': 7,
        'logical_date': day,
        'comment': '',
        'warning': 0,
        'created': DateTime.now().toIso8601String(),
      };
      await old.insert('entries', {
        ...common,
        'id': 11,
        'category': '早餐',
        'name': '小米粥',
        'kcal': 150,
      });
      await old.insert('entries', {
        ...common,
        'id': 12,
        'category': '运动',
        'name': '快走 35 分钟',
        'kcal': 200,
      });
      await old.insert('entries', {
        ...common,
        'id': 13,
        'category': '运动',
        'name': '瑜伽',
        'kcal': 50,
      });
      await old.insert('prefs', {'key': 'model', 'value': 'my-model'});
      final v1 = {
        'format': 'PureDeficit',
        'version': 1,
        for (final t in LocalDb.legacyTables) t: await old.query(t),
      };
      await old.close();
      final store = await LocalDb.open(filename: name), l = Ledger(store);
      addTearDown(() async {
        l.dispose();
        await store.db.close();
        await deleteDatabase(path);
      });
      await l.reload();
      expect(await store.db.getVersion(), LocalDb.version);
      expect(l.profile!.id, 7);
      expect(l.kg, 71.8);
      expect(l.burned, 250);
      expect(l.eaten, 150);
      expect(await store.pref('model'), 'my-model');
      expect(l.forMeal('运动').first['duration_minutes'], 35);
      expect(l.forMeal('运动').last['duration_minutes'], null);
      Future<List<RowData>> foods(String name) =>
          store.db.query('food_library', where: 'name=?', whereArgs: [name]);
      final rice = (await foods('米饭')).single,
          egg = (await foods('水煮蛋')).single;
      expect((await store.db.query('food_library')).length, 45);
      await l.quickAdd({rice['id'] as int: 1.5, egg['id'] as int: 3}, '午餐');
      expect(l.eaten, 549);
      expect(await store.db.query('api_usage_logs'), isEmpty);
      expect((await foods('米饭')).single['use_count'], 1);
      await expectLater(
        l.quickAdd({rice['id'] as int: 1, 999999: 1}, '早餐'),
        throwsFormatException,
      );
      expect((await foods('米饭')).single['use_count'], 1);
      await l.reload();
      expect(l.eaten, 549);
      await l.add(
        [
          {'name': '香煎鲈鱼 100g', 'kcal': 130, 'ai': true},
        ],
        '晚餐',
        '',
        false,
      );
      expect(await foods('香煎鲈鱼'), isEmpty);
      await l.add(
        [
          {'name': '香煎鲈鱼（100g）', 'kcal': 140, 'ai': true},
          {'name': '手动菜', 'kcal': 20},
        ],
        '晚餐',
        '',
        false,
      );
      expect((await foods('香煎鲈鱼')).single['source'], 'ai_promoted');
      expect(await foods('手动菜'), isEmpty);
      await l.rememberBoard(1);
      await l.add(
        [
          {'name': '坚果', 'kcal': 80},
        ],
        '零食',
        '',
        false,
      );
      await l.add(
        [
          {'name': '酸奶', 'kcal': 90},
        ],
        '零食',
        '',
        false,
      );
      final backup = await store.exportJson();
      await store.importJson(jsonEncode(v1));
      await l.reload();
      expect(l.eaten, 150);
      expect(await foods('香煎鲈鱼'), isEmpty);
      expect(l.forMeal('运动').first['duration_minutes'], 35);
      await store.importJson(backup);
      await l.reload();
      expect(l.eaten, 1009);
      expect(l.forMeal('零食').map((r) => r['name']), ['坚果', '酸奶']);
      expect(l.boardPage, 1);
      expect((await foods('香煎鲈鱼')).single['kcal_per_unit'], 135.0);
      final bad = jsonDecode(backup);
      bad['food_library'][0]['kcal_per_unit'] = -1;
      await expectLater(
        store.importJson(jsonEncode(bad)),
        throwsA(isA<DatabaseException>()),
      );
      expect(await store.exportJson(), backup);
      final row = l.forMeal('运动').first;
      await l.edit(row, {'name': '快走', 'kcal': 260, 'duration_minutes': 40});
      expect(l.burned, 310);
      expect(l.forMeal('运动').first['duration_minutes'], 40);
      await l.remove(row);
      expect(l.burned, 50);
    },
  );
}
