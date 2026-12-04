import 'dart:convert';
import 'package:flutter/services.dart' show PlatformException;
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';
import 'api_store.dart';
import 'domain.dart';
import 'food_library.dart';
import 'daily_advice.dart';
export 'api_store.dart';

class LocalDb {
  final Database db;
  late final apis = ApiStore(db);
  LocalDb(this.db);
  static const version = 6;
  static const _logFields =
      'id,profile_id,logical_date,category,name,kcal,comment,warning,created';
  static const _entriesView =
      'CREATE VIEW entries AS SELECT $_logFields,NULL AS duration_minutes FROM meal_logs UNION ALL SELECT $_logFields,duration_minutes FROM exercise_logs';
  static const legacyTables = [
    'profiles',
    'days',
    'weights',
    'entries',
    'prefs',
  ];
  static const tables = [
    'profiles',
    'days',
    'weights',
    'meal_logs',
    'exercise_logs',
    'food_library',
    'ai_food_stats',
    'prefs',
  ];
  static Future<void> upgradeLogs(DatabaseExecutor tx) async {
    await tx.execute('ALTER TABLE entries RENAME TO meal_logs');
    await tx.execute(
      """CREATE TABLE exercise_logs(id INTEGER PRIMARY KEY, profile_id INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,logical_date TEXT NOT NULL,category TEXT NOT NULL CHECK(category='运动'),name TEXT NOT NULL CHECK(length(trim(name))>0),kcal INTEGER NOT NULL CHECK(typeof(kcal)='integer' AND kcal>=0),comment TEXT NOT NULL,warning INTEGER NOT NULL CHECK(warning IN(0,1)),created TEXT NOT NULL)""",
    );
    await tx.execute(
      'ALTER TABLE exercise_logs ADD COLUMN duration_minutes INTEGER CHECK(duration_minutes>0)',
    );
    await tx.execute(
      "INSERT INTO exercise_logs ($_logFields) SELECT $_logFields FROM meal_logs WHERE category='运动'",
    );
    final old = await tx.query('exercise_logs', columns: ['id', 'name']);
    for (final row in old) {
      final minutes = minutesIn(row['name'] as String);
      if (minutes != null) {
        await tx.update(
          'exercise_logs',
          {'duration_minutes': minutes},
          where: 'id=?',
          whereArgs: [row['id']],
        );
      }
    }
    await tx.execute("DELETE FROM meal_logs WHERE category='运动'");
    await tx.execute(
      'CREATE INDEX exercise_by_day ON exercise_logs(profile_id,logical_date)',
    );
    await tx.execute(_entriesView);
  }

  static Future<void> upgrade(
    Database db,
    int oldVersion,
    int newVersion,
  ) async {
    if (oldVersion < 2 && newVersion >= 2) {
      final entries = await db.rawQuery(
        "SELECT type FROM sqlite_master WHERE name='entries'",
      );
      if (entries.single['type'] == 'table') await upgradeLogs(db);
      final library = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='food_library'",
      );
      if (library.isEmpty) await FoodLibrary.create(db);
    }
    final needsAdviceCache = oldVersion < 3 && newVersion >= 3;
    final needsPlanState = oldVersion < 4 && newVersion >= 4;
    if (needsAdviceCache || needsPlanState) {
      final columns = (await db.rawQuery(
        'PRAGMA table_info(days)',
      )).map((row) => row['name']).toSet();
      final adviceColumns = {
        if (needsAdviceCache) ...{
          'adviceByStyleJson': "TEXT NOT NULL DEFAULT '{}'",
          'lastAutoRefreshAt': 'INTEGER',
          'lastAdviceDataSignature': 'TEXT',
        },
        if (needsPlanState) ...{
          'planAdviceRevision':
              "INTEGER NOT NULL DEFAULT 0 CHECK(typeof(planAdviceRevision)='integer' AND planAdviceRevision>=0)",
          'planAdvicePending':
              'INTEGER NOT NULL DEFAULT 0 CHECK(planAdvicePending IN (0,1))',
        },
      };
      for (final entry in adviceColumns.entries) {
        if (!columns.contains(entry.key)) {
          await db.execute(
            'ALTER TABLE days ADD COLUMN ${entry.key} ${entry.value}',
          );
        }
      }
      if (needsAdviceCache) await ApiStore.createTables(db);
    }
    if (oldVersion < 5 && newVersion >= 5) {
      // SQLite requires rebuilding the table to extend a CHECK constraint.
      await db.execute('''CREATE TABLE meal_logs_new(
        id INTEGER PRIMARY KEY,
        profile_id INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
        logical_date TEXT NOT NULL,
        category TEXT NOT NULL CHECK(category IN ('早餐','午餐','晚餐','加餐','零食')),
        name TEXT NOT NULL CHECK(length(trim(name))>0),
        kcal INTEGER NOT NULL CHECK(typeof(kcal)='integer' AND kcal>=0),
        comment TEXT NOT NULL, warning INTEGER NOT NULL CHECK(warning IN (0,1)),
        created TEXT NOT NULL)''');
      await db.execute(
        'INSERT INTO meal_logs_new ($_logFields) SELECT $_logFields FROM meal_logs',
      );
      await db.execute('DROP VIEW entries');
      await db.execute('DROP TABLE meal_logs');
      await db.execute('ALTER TABLE meal_logs_new RENAME TO meal_logs');
      await db.execute(
        'CREATE INDEX entries_by_day ON meal_logs(profile_id,logical_date)',
      );
      await db.execute(_entriesView);
    }
    if (oldVersion < 6 && newVersion >= 6) {
      await db.execute(
        "ALTER TABLE meal_logs ADD COLUMN note TEXT NOT NULL DEFAULT ''",
      );
      await db.execute('DROP VIEW entries');
      await db.execute(
        "CREATE VIEW entries AS SELECT $_logFields,NULL AS duration_minutes,note FROM meal_logs UNION ALL SELECT $_logFields,duration_minutes,'' AS note FROM exercise_logs",
      );
    }
  }

  static Future<LocalDb> open({String filename = 'pure_deficit.db'}) async {
    final db = await openDatabase(
      path.join(await getDatabasesPath(), filename),
      version: version,
      onUpgrade: upgrade,
      onConfigure: (db) => db.execute('PRAGMA foreign_keys=ON'),
      onCreate: (db, _) async {
        await db.execute(
          """CREATE TABLE profiles(id INTEGER PRIMARY KEY,name TEXT NOT NULL CHECK(length(trim(name))>0),sex TEXT NOT NULL CHECK(sex IN ('男','女')),age INTEGER NOT NULL CHECK(age BETWEEN 1 AND 120),height REAL NOT NULL CHECK(height>0),start REAL NOT NULL,target REAL NOT NULL CHECK(target>0 AND target<start),days INTEGER CHECK(days>0),activity REAL NOT NULL CHECK(activity IN (1.2,1.35,1.5)),diet TEXT NOT NULL,limits TEXT NOT NULL,began TEXT NOT NULL)""",
        );
        const owner =
            'profile_id INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE, logical_date TEXT NOT NULL';
        await db.execute(
          "CREATE TABLE days($owner,style TEXT NOT NULL CHECK(style IN ('light','calm','fire')),budget INTEGER NOT NULL,base INTEGER NOT NULL,PRIMARY KEY(profile_id,logical_date))",
        );
        await db.execute(
          'CREATE TABLE weights($owner,kg REAL NOT NULL CHECK(kg>0),PRIMARY KEY(profile_id,logical_date))',
        );
        await db.execute(
          """CREATE TABLE entries(id INTEGER PRIMARY KEY,$owner,category TEXT NOT NULL CHECK(category IN ('早餐','午餐','晚餐','加餐','运动')),name TEXT NOT NULL CHECK(length(trim(name))>0),kcal INTEGER NOT NULL CHECK(typeof(kcal)='integer' AND kcal>=0),comment TEXT NOT NULL,warning INTEGER NOT NULL CHECK(warning IN (0,1)),created TEXT NOT NULL)""",
        );
        await db.execute(
          'CREATE INDEX entries_by_day ON entries(profile_id,logical_date)',
        );
        await db.execute(
          'CREATE TABLE prefs(key TEXT PRIMARY KEY,value TEXT NOT NULL)',
        );
        await upgrade(db, 1, version);
      },
    );
    final store = LocalDb(db);
    try {
      await store.apis.migrateLegacy();
    } on PlatformException {
      // A temporarily locked Android keystore must not block the offline ledger.
      // The next API access retries the migration.
    }
    return store;
  }

  Future<List<MealLog>> getRecentReusableMeals({
    required int profileId,
    String? mealType,
    int days = 30,
    String? currentLogicalDate,
  }) async {
    if (days <= 0) return [];
    final filter = mealType?.trim();
    final rows = await _recentMealRows(
      profileId,
      currentLogicalDate ?? logicalDate(),
      days,
      filter == null || filter.isEmpty ? null : filter,
    );
    // One checkout writes one row per item with a shared creation timestamp.
    final batches = <(String, String, String), List<RowData>>{};
    for (final row in rows) {
      final key = (
        row['logical_date'] as String,
        row['category'] as String,
        row['created'] as String,
      );
      (batches[key] ??= []).add(row);
    }
    final latest = <String, List<RowData>>{}, counts = <String, int>{};
    for (final batch in batches.values) {
      final parts = [
        for (final item in batch)
          jsonEncode([foodKey(item['name'] as String), item['kcal']]),
      ]..sort();
      final signature = jsonEncode(parts);
      latest.putIfAbsent(signature, () => batch);
      counts.update(signature, (count) => count + 1, ifAbsent: () => 1);
    }
    return [for (final e in latest.entries) _mealLog(e.value, counts[e.key]!)];
  }

  Future<MealLog?> getLatestSameMeal({
    required int profileId,
    required String mealType,
    required String currentLogicalDate,
  }) async {
    final rows = await _recentMealRows(
      profileId,
      currentLogicalDate,
      7,
      mealType,
    );
    if (rows.isEmpty) return null;
    final first = rows.first;
    final batch = rows.takeWhile(
      (row) =>
          row['logical_date'] == first['logical_date'] &&
          row['created'] == first['created'],
    );
    return _mealLog(batch.toList(), 1);
  }

  Future<List<RowData>> _recentMealRows(
    int owner,
    String day,
    int days,
    String? meal,
  ) {
    final start = DateTime.parse(
      '${day}T00:00:00Z',
    ).subtract(Duration(days: days));
    return db.rawQuery(
      '''
      SELECT m.*, p.value AS local_image FROM meal_logs AS m
      LEFT JOIN prefs AS p ON p.key = 'meal_image:' || m.profile_id || ':' || m.id || ':' || m.created
      WHERE m.profile_id=? AND m.logical_date>=? AND m.logical_date<?
      ${meal == null ? '' : 'AND m.category=?'}
      ORDER BY m.logical_date DESC, m.created DESC, m.id ASC
    ''',
      [owner, dayKey(start), day, if (meal != null) meal],
    );
  }

  MealLog _mealLog(List<RowData> batch, int count) {
    final first = batch.first;
    return MealLog(
      profileId: first['profile_id'] as int,
      mealType: first['category'] as String,
      lastLogicalDate: first['logical_date'] as String,
      comment: first['comment'] as String,
      warning: first['warning'] == 1,
      imagePath: (first['local_image'] ?? first['image_path']) as String?,
      repeatCount: count,
      items: [
        for (final row in batch)
          {
            'name': row['name'],
            'kcal': row['kcal'],
            if ((row['note'] as String? ?? '').isNotEmpty) 'note': row['note'],
          },
      ],
    );
  }

  Future<String?> pref(String key) async =>
      (await db.query(
            'prefs',
            where: 'key=?',
            whereArgs: [key],
          )).firstOrNull?['value']
          as String?;
  Future<void> setPref(String key, String value) => db.insert('prefs', {
    'key': key,
    'value': value,
  }, conflictAlgorithm: ConflictAlgorithm.replace);
  Future<String> exportJson() => db.transaction((tx) async {
    final data = <String, Object?>{'format': 'PureDeficit', 'version': version};
    for (final t in tables) {
      data[t] = await tx.query(
        t,
        where: t == 'prefs'
            ? "key IN ('active','model','url','board_page')"
            : null,
      );
    }
    return const JsonEncoder.withIndent('  ').convert(data);
  });
  Future<void> importJson(String raw) async {
    final data = jsonDecode(raw);
    if (data is! Map ||
        data['format'] != 'PureDeficit' ||
        data['version'] is! int ||
        data['version'] < 1 ||
        data['version'] > version ||
        (data['version'] == 1 ? legacyTables : tables).any(
          (t) => data[t] is! List,
        )) {
      throw const FormatException('无法识别备份格式或版本');
    }
    if (data['version'] == 1) {
      final old = (data['entries'] as List).cast<Map>();
      data['food_library'] = [];
      data['ai_food_stats'] = [];
      data['meal_logs'] = [
        for (final row in old)
          if (row['category'] != '运动') row,
      ];
      data['exercise_logs'] = [
        for (final row in old)
          if (row['category'] == '运动')
            {...row, 'duration_minutes': minutesIn(row['name'] as String)},
      ];
    }
    await db.transaction((tx) async {
      for (final t in tables.reversed) {
        await tx.delete(
          t,
          where: t == 'prefs' ? 'key<>?' : null,
          whereArgs: t == 'prefs' ? [ApiStore.migrationPref] : null,
        );
      }
      for (final t in tables) {
        final schema = await tx.rawQuery('PRAGMA table_info($t)');
        final columns = schema.map((c) => c['name']).toSet();
        for (final item in data[t]) {
          final row = Map<String, Object?>.from(item as Map);
          if (t == 'meal_logs' && data['version'] < 6) row['note'] = '';
          if (t == 'days' && data['version'] < 3) {
            row.addAll({
              'adviceByStyleJson': '{}',
              'lastAutoRefreshAt': null,
              'lastAdviceDataSignature': null,
            });
          }
          if (t == 'days' && data['version'] < 4) {
            row['planAdviceRevision'] = 0;
            row['planAdvicePending'] = 0;
          }
          if (row.length != columns.length || !columns.containsAll(row.keys)) {
            throw const FormatException('备份字段不完整');
          }
          for (final column in schema) {
            final value = row[column['name']];
            if (t == 'days' &&
                value == null &&
                {
                  'lastAutoRefreshAt',
                  'lastAdviceDataSignature',
                }.contains(column['name'])) {
              continue;
            }
            if (t == 'profiles' && column['name'] == 'days' && value == null) {
              continue;
            }
            if (t == 'exercise_logs' &&
                column['name'] == 'duration_minutes' &&
                value == null) {
              continue;
            }
            if (t == 'food_library' &&
                column['name'] == 'last_used_at' &&
                value == null) {
              continue;
            }
            final valid = switch (column['type']) {
              'INTEGER' => value is int,
              'REAL' => value is num && value.isFinite,
              'TEXT' => value is String,
              _ => false,
            };
            if (!valid) throw const FormatException('备份数据类型有误');
          }
          for (final key in ['began', 'logical_date']) {
            if (row.containsKey(key)) {
              final s = row[key] as String;
              if (dayKey(DateTime.parse(s)) != s) {
                throw const FormatException('备份日期无效');
              }
            }
          }
          if (t == 'days') {
            if ((row['planAdviceRevision'] as int) < 0 ||
                !const {0, 1}.contains(row['planAdvicePending'])) {
              throw const FormatException('备份中的计划建议状态无效');
            }
            final cache = jsonDecode(row['adviceByStyleJson'] as String);
            if (cache is! Map<String, dynamic> ||
                cache.entries.any(
                  (e) =>
                      !{'calm', 'light', 'fire'}.contains(e.key) ||
                      (e.value is! String &&
                          CachedAdvice.parse(e.value) == null),
                )) {
              throw const FormatException('备份建议缓存无效');
            }
          }
          if (t == 'profiles') {
            Plan(row).budget(number(row, 'start'));
            if (row['id'] is! int ||
                row['days'] != null && row['days'] is! int) {
              throw const FormatException('角色格式错误');
            }
          }
          if (t == 'meal_logs' && !meals.contains(row['category'])) {
            throw const FormatException('餐次无效');
          }
          if (t == 'meal_logs' || t == 'exercise_logs') {
            DateTime.parse(row['created'] as String);
          }
          if (t == 'prefs' &&
              !{'active', 'url', 'model', 'board_page'}.contains(row['key'])) {
            throw const FormatException('无法识别的设置');
          }
          await tx.insert(t, row);
        }
      }
      if (data['version'] == 1) {
        await FoodLibrary.seed(tx);
      }
    });
  }
}
