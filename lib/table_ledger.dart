part of 'ledger.dart';

// Example combinations are optional, not defaults. Values use food-library
// portions plus a stated cooking-oil allowance (9 kcal/g).
const _examples = [
  TableBasis(
    id: 'example:egg',
    label: '全麦面包 2 片、鸡蛋、牛奶 250ml',
    kcal: 2 * 80 + 75 + 150,
    generic: true,
  ),
  TableBasis(
    id: 'example:fish',
    label: '米饭 150g、鱼 100g、青菜 200g、油 10g',
    kcal: 174 + 112 + 46 + 90,
    generic: true,
  ),
  TableBasis(
    id: 'example:beef',
    label: '米饭 175g、瘦牛肉 125g、青菜 200g、油 12g',
    kcal: 203 + 179 + 46 + 108,
    generic: true,
  ),
  TableBasis(
    id: 'example:chicken',
    label: '米饭 200g、鸡肉 150g、青菜 200g、油 15g',
    kcal: 232 + 248 + 46 + 135,
    generic: true,
  ),
];

const _slotWhere = 'profile_id=? AND logical_date=? AND meal=?';
const _tokenWhere = '$_slotWhere AND token=?';
List<Object> _key(TableMeal t) => [t.owner, t.day, t.meal, t.token];
String _basisKey(int owner, String meal) => 'table_basis:$owner:$meal';

Future<List<TableBasis>> _candidates(
  DatabaseExecutor db,
  int owner,
  String day,
  String meal, {
  String? include,
  bool manual = false,
}) async {
  final start = dayKey(
    DateTime.parse('${day}T00:00:00Z').subtract(const Duration(days: 60)),
  );
  final rows = await db.query(
    'meal_logs',
    where:
        'profile_id=? AND category=? AND logical_date<? AND (logical_date>=? OR logical_date=?)',
    whereArgs: [owner, meal, day, start, include ?? ''],
  );
  final history = trustedHistory(
    rows,
    owner: owner,
    before: day,
    meal: meal,
    manual: manual,
  );
  return [
    for (final m in history)
      TableBasis(
        id: 'day:${m.lastLogicalDate}',
        label: '${m.lastLogicalDate} · ${m.summary}',
        kcal: m.totalKcal,
        includesStaple: m.items.any(
          (item) => hasStapleEvidence(item['name'] as String),
        ),
      ),
    ..._examples,
  ];
}

int _median(List<int> sorted) =>
    ((sorted[(sorted.length - 1) ~/ 2] + sorted[sorted.length ~/ 2]) / 2)
        .round();

Future<RowData> _reference(
  DatabaseExecutor db,
  int owner,
  String day,
  String meal,
) async {
  final pref =
      (await db.query(
            'prefs',
            where: 'key=?',
            whereArgs: [_basisKey(owner, meal)],
          )).firstOrNull?['value']
          as String?;
  final selectedDay = pref?.startsWith('day:') == true;
  var options = await _candidates(
    db,
    owner,
    day,
    meal,
    manual: selectedDay,
    include: selectedDay ? pref!.substring(4) : null,
  );
  final choice = options.where((b) => b.id == pref).firstOrNull;
  if (choice != null) {
    return {
      'basis': choice.id,
      'source': choice.generic
          ? '通用估算 · ${choice.label}'
          : '自选整餐 · ${choice.label}',
      'center': choice.kcal,
      'staple': choice.includesStaple ? 1 : 0,
      'spread': (choice.kcal * (choice.generic ? .40 : .25)).round(),
    };
  }
  if (selectedDay) options = await _candidates(db, owner, day, meal);
  final totals =
      options.where((b) => !b.generic).take(14).map((b) => b.kcal).toList()
        ..sort();
  const none = {
    'basis': '',
    'source': '',
    'center': 0,
    'spread': 0,
    'staple': 0,
  };
  if (totals.length < 3) return none;
  final center = _median(totals);
  final deviation = _median(
    totals.map((v) => (v - center).abs()).toList()..sort(),
  );
  if (deviation > center * .35) return none;
  return {
    'basis': 'auto',
    'staple': 1,
    'source': '近期 ${totals.length} 天完整$meal的中位数',
    'center': center,
    'spread': math.max((center * .22).round(), deviation * 2),
  };
}

TableMeal _decodeTable(RowData row) {
  final amount = TableAmount.values.byName(row['amount'] as String);
  final covered = row['covered'] == 1;
  final center = row['center'] as int;
  final uncertain = row['uncertain'] == 1;
  final dishes = List<String>.unmodifiable(
    jsonDecode(row['dishes'] as String) as List,
  );
  final status = row['status'] as String;
  final factor = switch (amount) {
    TableAmount.less => .75,
    TableAmount.more => 1.25,
    _ => 1.0,
  };
  final active =
      status == 'ready' &&
      dishes.isNotEmpty &&
      !covered &&
      !uncertain &&
      center > 0 &&
      amount != TableAmount.recordOnly;
  final rich = dishes.any(RegExp('红烧|油炸|干锅|煎炸|糖醋|酥炸|炸鸡|肥肉|锅包肉|扣肉|奶油').hasMatch);
  final kcal = (center * factor).round();
  final margin = ((row['spread'] as int) * factor).ceil();
  // Cooking clues only widen the upper bound once, never multiply by dishes.
  final extra = rich ? (kcal * .15).ceil() : 0;
  final source = row['source'] as String;
  return TableMeal(
    owner: row['profile_id'] as int,
    day: row['logical_date'] as String,
    meal: row['meal'] as String,
    token: row['token'] as String,
    advice: (row['advice'] as String).isEmpty
        ? '按平常的量盛饭，先选喜欢的菜，吃够了就停。'
        : row['advice'] as String,
    dishes: dishes,
    status: status,
    hasPhoto: row['has_photo'] == 1,
    covered: covered,
    includesStaple: row['staple'] == 1,
    recordedKcal: row['recorded'] as int,
    uncertain: uncertain,
    amount: amount,
    kcal: active ? kcal : null,
    low: active ? math.max(1, kcal - margin) : null,
    high: active ? kcal + margin + extra : null,
    source: uncertain
        ? '餐情不确定，暂不计入'
        : rich && active
        ? '$source · 用油不确定，放宽上限'
        : source,
    basisId: row['basis'] as String,
  );
}

// Never fetch the JPEG when listing meals. This also avoids Android CursorWindow
// limits on a history page containing many photos.
Future<List<TableMeal>> _tables(
  DatabaseExecutor db,
  int owner, {
  String? day,
  String? meal,
}) async {
  final rows = await db.rawQuery(
    '''
    SELECT profile_id,logical_date,meal,token,photo IS NOT NULL AS has_photo,
      status,advice,dishes,amount,covered,uncertain,basis,source,center,spread,staple,
      (SELECT COALESCE(SUM(m.kcal),0) FROM meal_logs m WHERE m.profile_id=table_meals.profile_id
        AND m.logical_date=table_meals.logical_date AND m.category=table_meals.meal) AS recorded
    FROM table_meals WHERE profile_id=? ${day == null ? '' : 'AND logical_date=?'}
      ${meal == null ? '' : 'AND meal=?'}
    ORDER BY logical_date DESC,rowid DESC''',
    [owner, if (day != null) day, if (meal != null) meal],
  );
  return List.unmodifiable(rows.map(_decodeTable));
}

mixin _TableLedger on ChangeNotifier {
  LocalDb get store;
  DateTime Function() get _now;
  bool get _disposed;
  Plan? get profile;
  String get date;
  int get remainingKcal;
  int get session;
  Future<void> reload();

  List<TableMeal> _todayTables = const [];
  List<TableMeal> get tableMeals => _todayTables;
  String get tableSlot {
    final hour = _now().hour;
    return hour < 4 || hour >= 16
        ? '晚餐'
        : hour < 10
        ? '早餐'
        : '午餐';
  }

  TableMeal? tableFor(String meal) =>
      tableMeals.where((m) => m.meal == meal).firstOrNull;
  // Only a live personal estimate participates in entry conflict resolution.
  // Keep all other rows available for photo management and history.
  TableMeal? estimatedTableFor(String meal) {
    final table = tableFor(meal);
    return table?.kcal == null ? null : table;
  }

  int get estimatedKcal => tableMeals.fold(0, (v, m) => v + m.additionalKcal);
  int get previewRemaining => remainingKcal - estimatedKcal;
  Future<List<TableMeal>> tableHistory(int owner, {String? day}) =>
      _tables(store.db, owner, day: day);
  Future<List<TableBasis>> tableBases(String meal) async {
    if (profile == null || !mainMealSlots.contains(meal)) return [];
    final owner = profile!.id;
    final selected = await store.pref(_basisKey(owner, meal));
    final options = await _candidates(
      store.db,
      owner,
      logicalDate(_now()),
      meal,
      manual: true,
      include: selected?.startsWith('day:') == true
          ? selected!.substring(4)
          : null,
    );
    return profile?.id == owner ? options : [];
  }

  Future<void> setTableBasis(String meal, TableBasis? basis) async {
    if (profile == null || !mainMealSlots.contains(meal)) return;
    final owner = profile!.id, day = logicalDate(_now());
    await store.db.transaction((tx) async {
      final key = _basisKey(owner, meal);
      if (basis == null) {
        await tx.delete('prefs', where: 'key=?', whereArgs: [key]);
      } else {
        final choices = await _candidates(
          tx,
          owner,
          day,
          meal,
          manual: true,
          include: basis.id.startsWith('day:') ? basis.id.substring(4) : null,
        );
        if (!choices.any(
          (c) =>
              c.id == basis.id &&
              c.kcal == basis.kcal &&
              c.label == basis.label,
        )) {
          throw const FormatException('参考餐已变化，请重新选择');
        }
        await tx.insert('prefs', {
          'key': key,
          'value': basis.id,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await tx.update(
        'table_meals',
        await _reference(tx, owner, day, meal),
        where: _slotWhere,
        whereArgs: [owner, day, meal],
      );
    });
    if (!_disposed) await reload();
  }

  Future<TableMeal?> saveTable({
    required int owner,
    required String day,
    required String meal,
    Uint8List? photo,
    String? captureId,
    bool pending = false,
  }) async {
    if (!mainMealSlots.contains(meal) ||
        DateTime.tryParse(day) == null ||
        dayKey(DateTime.parse(day)) != day ||
        day.compareTo(logicalDate(_now())) > 0) {
      return null;
    }
    final generation = owner == profile?.id ? session : null;
    final result = await store.db.transaction((tx) async {
      if ((await tx.query(
        'profiles',
        columns: ['id'],
        where: 'id=?',
        whereArgs: [owner],
      )).isEmpty) {
        return null;
      }
      if (generation != null &&
          generation != await LocalDb.sessionFor(tx, owner)) {
        return null;
      }
      if (captureId != null) {
        if (captureId.startsWith('camera:')) {
          final intent = (await tx.query(
            'prefs',
            where: 'key=?',
            whereArgs: ['table_capture'],
          )).firstOrNull?['value'];
          if (intent is! String || intent.isEmpty) return null;
          try {
            final value = jsonDecode(intent);
            if (value is! Map ||
                value['id'] != captureId ||
                value['owner'] != owner ||
                value['meal'] != meal ||
                value['day'] != day ||
                (value['session'] != null &&
                    value['session'] != await LocalDb.sessionFor(tx, owner))) {
              return null;
            }
          } on FormatException {
            return null;
          }
        }
        // A picker recovery can run twice, even after a retake or undo.
        final receipt = 'table_receipt:$owner:$captureId';
        if ((await tx.query(
          'prefs',
          where: 'key=?',
          whereArgs: [receipt],
        )).isNotEmpty) {
          return null;
        }
        await tx.insert('prefs', {'key': receipt, 'value': day});
      }
      final before = (await _tables(
        tx,
        owner,
        day: day,
        meal: meal,
      )).firstOrNull;
      final covered = await LocalDb.hasFormalMeal(tx, owner, day, meal);
      await tx.insert('table_meals', {
        'profile_id': owner,
        'logical_date': day,
        'meal': meal,
        'photo': photo,
        'status': pending ? 'pending' : 'local',
        'covered': covered || before?.covered == true ? 1 : 0,
        'amount': (before?.amount ?? TableAmount.usual).name,
        ...await _reference(tx, owner, day, meal),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      return (await _tables(tx, owner, day: day, meal: meal)).single;
    });
    if (result != null && !_disposed) await reload();
    return result;
  }

  Future<Uint8List?> tablePhoto(TableMeal meal) async {
    if (profile?.id != meal.owner) return null;
    final rows = await store.db.query(
      'table_meals',
      columns: ['photo'],
      where: _tokenWhere,
      whereArgs: _key(meal),
    );
    return profile?.id == meal.owner
        ? (rows.firstOrNull?['photo'] as Uint8List?)
        : null;
  }

  Future<TableMeal?> beginTableRetry(TableMeal meal) async {
    if (profile?.id != meal.owner) return null;
    final result = await store.db.transaction((tx) async {
      final changed = await tx.rawUpdate(
        "UPDATE table_meals SET token=lower(hex(randomblob(16))),status='pending',advice='',dishes='[]',uncertain=0 WHERE $_tokenWhere AND photo IS NOT NULL AND status<>'pending'",
        _key(meal),
      );
      if (changed == 0) return null;
      return (await _tables(
        tx,
        meal.owner,
        day: meal.day,
        meal: meal.meal,
      )).single;
    });
    if (result != null && !_disposed) await reload();
    return result;
  }

  Future<void> finishTable(TableMeal meal, TableReading? reading) async {
    final dishes =
        reading?.dishes
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .take(30)
            .toList() ??
        <String>[];
    final ok =
        reading != null &&
        dishes.isNotEmpty &&
        reading.advice.trim().isNotEmpty;
    final changed = await store.db.update(
      'table_meals',
      {
        'status': ok ? 'ready' : 'failed',
        'advice': ok ? reading.advice.trim() : '',
        'dishes': jsonEncode(ok ? dishes : []),
        'uncertain':
            ok &&
                (reading.uncertain ||
                    dishes.any(RegExp('宴席|宴会|自助餐|未上齐|没上齐').hasMatch))
            ? 1
            : 0,
      },
      where: "$_tokenWhere AND status='pending'",
      whereArgs: _key(meal),
    );
    if (changed != 0 && !_disposed) await reload();
  }

  Future<void> adjustTable(TableMeal meal, TableAmount amount) async {
    if (profile?.id != meal.owner) return;
    final changed = await store.db.update(
      'table_meals',
      {'amount': amount.name},
      where: '$_tokenWhere AND covered=0',
      whereArgs: _key(meal),
    );
    if (changed != 0 && !_disposed) await reload();
  }

  Future<void> undoTable(TableMeal meal) async {
    if (profile?.id != meal.owner) return;
    final changed = await store.db.transaction((tx) async {
      final count = await tx.delete(
        'table_meals',
        where: _tokenWhere,
        whereArgs: _key(meal),
      );
      if (count == 0) return 0;
      // A retake might still be in the system camera or JPEG encoder.
      final current = (await tx.query(
        'prefs',
        where: "key='table_capture'",
      )).firstOrNull?['value'];
      if (current is String && current.isNotEmpty) {
        try {
          final intent = jsonDecode(current);
          if (intent is Map &&
              intent['owner'] == meal.owner &&
              intent['day'] == meal.day &&
              intent['meal'] == meal.meal) {
            await tx.delete('prefs', where: "key='table_capture'");
          }
        } on FormatException {
          await tx.delete('prefs', where: "key='table_capture'");
        }
      }
      return count;
    });
    if (changed != 0 && !_disposed) await reload();
  }
}
