import 'package:sqflite/sqflite.dart';
import 'domain.dart';

const foodGroups = ['主食', '蛋奶肉', '蔬果', '饮品外卖'];
final _portion = RegExp(
  r'\s*[（(]?\s*(?:(?:[×xX*]\s*)?\d+(?:\.\d+)?\s*(?:克|g|毫升|ml|片|根|个|份|碗|杯|盒|颗)|[×xX*]\s*\d+(?:\.\d+)?)\s*[）)]?$',
  caseSensitive: false,
);
String cleanFood(String name) => name.trim().replaceFirst(_portion, '').trim();
String foodKey(String name) =>
    cleanFood(name).toLowerCase().replaceAll(RegExp(r'[\s·，,、（）()]+'), '');
String amount(double value) =>
    value.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');

class Food {
  final RowData row;
  const Food(this.row);
  int get id => row['id'] as int;
  String get name => row['name'] as String;
  String get unit => row['unit_label'] as String;
  double get step => number(row, 'default_step');
  double get kcal => number(row, 'kcal_per_unit');
  int calories(double qty) => (kcal * qty).round();
  RegExpMatch? get measure => RegExp(
    r'^(\d+(?:\.\d+)?)\s*(g|ml|克|毫升)$',
    caseSensitive: false,
  ).firstMatch(unit);
  double get factor => double.tryParse(measure?.group(1) ?? '') ?? 1;
  String get displayedUnit => measure?.group(2) ?? unit;
  String portion(double qty) => '${amount(qty * factor)}$displayedUnit';
}

class FoodLibrary {
  static Future<void> create(DatabaseExecutor db) async {
    await db.execute(
      """CREATE TABLE food_library(id INTEGER PRIMARY KEY,name TEXT NOT NULL CHECK(length(trim(name))>0),name_key TEXT NOT NULL UNIQUE,category TEXT NOT NULL CHECK(category IN ('主食','蛋奶肉','蔬果','饮品外卖')),kcal_per_unit REAL NOT NULL CHECK(kcal_per_unit>=0),unit_label TEXT NOT NULL CHECK(length(trim(unit_label))>0),default_step REAL NOT NULL CHECK(default_step>0),source TEXT NOT NULL CHECK(source IN ('preset','custom','ai_promoted')),use_count INTEGER NOT NULL DEFAULT 0 CHECK(use_count>=0),is_favorite INTEGER NOT NULL DEFAULT 0 CHECK(is_favorite IN(0,1)),last_used_at TEXT)""",
    );
    await db.execute(
      """CREATE TABLE ai_food_stats(name_key TEXT PRIMARY KEY,name TEXT NOT NULL,times INTEGER NOT NULL CHECK(times>0),total_kcal INTEGER NOT NULL CHECK(total_kcal>=0))""",
    );
    await seed(db);
  }

  static Future<void> seed(DatabaseExecutor tx) async {
    final batch = tx.batch();
    for (final (group, foods) in presets.indexed) {
      for (final (name, kcal, unit) in foods) {
        batch.insert('food_library', {
          'name': name,
          'name_key': foodKey(name),
          'category': foodGroups[group],
          'kcal_per_unit': kcal,
          'unit_label': unit,
          'default_step': unit == '100g' ? 0.5 : 1,
          'source': 'preset',
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    }
    await batch.commit(noResult: true);
  }

  // foodKey strips ·, so neither a normal food nor legacy statistics can
  // collide with these owner-specific keys. Existing backups retain both.
  static String _prefix(int owner) => '·p$owner·';
  static String _usage(int owner) => '·u$owner·';
  static String personalKey(int owner, String name) =>
      '${_prefix(owner)}${foodKey(name)}';

  static final _presetKeys = presets
      .expand((g) => g)
      .map((e) => foodKey(e.$1))
      .toSet();

  static bool _visible(RowData row, int owner) {
    final key = row['name_key'] as String?;
    if (key == null) return row['source'] == null;
    if (key.startsWith('·')) return key.startsWith(_prefix(owner));
    // The old app could mark even a preset as ai_promoted. Recover preset
    // labels, but never assign a household's inferred portions to a person.
    return row['source'] != 'ai_promoted' || _presetKeys.contains(key);
  }

  static Future<List<Food>> forOwner(DatabaseExecutor db, int owner) async {
    final rows = await db.query(
      'food_library',
      columns: [
        '*',
        "(SELECT times FROM ai_food_stats WHERE name_key='${_usage(owner)}' || food_library.id) AS personal_uses",
        "(SELECT times FROM ai_food_stats WHERE name_key='${_prefix(owner)}' || food_library.name_key) AS recognized_count",
      ],
    );
    final foods = <Food>[];
    for (final row in rows) {
      if (!_visible(row, owner)) continue;
      final scoped = (row['name_key'] as String? ?? '').startsWith(
        _prefix(owner),
      );
      final recognized = row['recognized_count'] as int? ?? 0;
      foods.add(
        Food(
          scoped
              ? row
              : {
                  ...row,
                  'source': recognized >= 2
                      ? 'ai_promoted'
                      : row['source'] == 'ai_promoted'
                      ? 'preset'
                      : row['source'],
                  'use_count':
                      (row['personal_uses'] as int? ?? 0) +
                      (recognized >= 2 ? recognized : 0),
                  'is_favorite': 0,
                  'last_used_at': null,
                },
        ),
      );
    }
    foods.sort((a, b) {
      final byUses = (b.row['use_count'] as int).compareTo(
        a.row['use_count'] as int,
      );
      return byUses != 0 ? byUses : a.id.compareTo(b.id);
    });
    return foods;
  }

  static Future<void> _increment(
    DatabaseExecutor tx,
    String key,
    String name,
    int kcal,
  ) async {
    final updated = await tx.rawUpdate(
      'UPDATE ai_food_stats SET times=times+1,total_kcal=total_kcal+? WHERE name_key=?',
      [kcal, key],
    );
    if (updated == 0) {
      await tx.insert('ai_food_stats', {
        'name_key': key,
        'name': name,
        'times': 1,
        'total_kcal': kcal,
      });
    }
  }

  static Future<List<RowData>> use(
    DatabaseExecutor tx,
    Map<int, double> picks,
    DateTime now, {
    int? owner,
  }) async {
    final rows = <RowData>[];
    for (final entry in picks.entries) {
      final qty = entry.value;
      if (!qty.isFinite || qty <= 0 || qty > 10000) {
        throw const FormatException('食物数量无效');
      }
      final foods = await tx.query(
        'food_library',
        where: 'id=?',
        whereArgs: [entry.key],
      );
      if (foods.isEmpty || owner == null || !_visible(foods.single, owner)) {
        throw const FormatException('食物库已变更，请重新选择');
      }
      final f = Food(foods.single);
      rows.add({
        'name': '${f.name} · ${f.portion(qty)}',
        'kcal': f.calories(qty),
      });
      if (!(f.row['name_key'] as String).startsWith(_prefix(owner))) {
        await _increment(tx, '${_usage(owner)}${f.id}', f.name, 0);
      }
      await tx.rawUpdate(
        'UPDATE food_library SET use_count=use_count+1,last_used_at=? WHERE id=?',
        [now.toIso8601String(), f.id],
      );
    }
    return rows;
  }

  static Future<void> recognized(
    DatabaseExecutor tx,
    RowData item,
    DateTime now, {
    int? owner,
  }) async {
    if (owner == null) return;
    final raw = item['name'] as String,
        key = personalKey(owner, raw),
        name = cleanFood(raw);
    if (foodKey(raw).isEmpty) return;
    await _increment(tx, key, name, item['kcal'] as int);
    final stat = (await tx.query(
      'ai_food_stats',
      where: 'name_key=?',
      whereArgs: [key],
    )).single;
    if ((stat['times'] as int) < 2) return;
    final shared = await tx.query(
      'food_library',
      where: 'name_key=?',
      whereArgs: [foodKey(raw)],
    );
    if (shared.isNotEmpty && _visible(shared.single, owner)) return;
    final existing = await tx.query(
      'food_library',
      where: 'name_key=?',
      whereArgs: [key],
    );
    if (existing.isEmpty) {
      await tx.insert('food_library', {
        'name': name,
        'name_key': key,
        'category': inferGroup(name),
        'kcal_per_unit': number(stat, 'total_kcal') / number(stat, 'times'),
        'unit_label': '份',
        'default_step': 1,
        'source': 'ai_promoted',
        'use_count': 2,
        'last_used_at': now.toIso8601String(),
      });
    } else {
      final first = stat['times'] == 2 ? 2 : 1;
      await tx.rawUpdate(
        "UPDATE food_library SET use_count=use_count+?,last_used_at=? WHERE name_key=?",
        [first, now.toIso8601String(), key],
      );
    }
  }

  static String inferGroup(String name) {
    if (RegExp('蛋|奶|肉|鱼|虾|豆腐|豆浆').hasMatch(name)) return '蛋奶肉';
    if (RegExp('菜|瓜|茄|果|蕉|橙|梨|莓').hasMatch(name)) return '蔬果';
    if (RegExp('饭|面|包|薯|米|麦|饼').hasMatch(name)) return '主食';
    return '饮品外卖';
  }

  static const presets = <List<(String, int, String)>>[
    [
      ('米饭', 116, '100g'),
      ('杂粮饭', 118, '100g'),
      ('全麦面包', 80, '片'),
      ('玉米', 112, '根'),
      ('红薯', 86, '100g'),
      ('燕麦', 152, '40g'),
      ('面条', 220, '碗'),
      ('包子', 180, '个'),
      ('馒头', 223, '100g'),
      ('小米粥', 46, '100g'),
      ('土豆', 77, '100g'),
      ('山药', 57, '100g'),
    ],
    [
      ('水煮蛋', 75, '个'),
      ('鸡蛋白', 17, '个'),
      ('纯牛奶', 150, '250ml'),
      ('无糖豆浆', 78, '250ml'),
      ('鸡胸肉', 165, '100g'),
      ('瘦牛肉', 143, '100g'),
      ('清蒸鱼', 112, '100g'),
      ('基围虾', 93, '100g'),
      ('嫩豆腐', 62, '100g'),
      ('无糖酸奶', 72, '100g'),
      ('猪里脊', 155, '100g'),
      ('鸡腿肉', 181, '100g'),
    ],
    [
      ('绿叶菜', 23, '100g'),
      ('黄瓜', 30, '根'),
      ('番茄', 28, '个'),
      ('苹果', 95, '个'),
      ('香蕉', 90, '根'),
      ('西兰花', 34, '100g'),
      ('胡萝卜', 41, '100g'),
      ('橙子', 62, '个'),
      ('草莓', 32, '100g'),
      ('梨', 85, '个'),
      ('香菇', 26, '100g'),
    ],
    [
      ('美式咖啡', 5, '杯'),
      ('无糖拿铁', 130, '杯'),
      ('隆江猪脚饭', 650, '份'),
      ('麻辣烫', 480, '碗'),
      ('轻食沙拉', 320, '份'),
      ('无糖茶', 0, '杯'),
      ('鲜橙汁', 110, '250ml'),
      ('牛肉粉', 510, '碗'),
      ('鸡肉卷', 360, '个'),
      ('番茄鸡蛋饭', 490, '份'),
    ],
  ];
}
