import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/domain.dart';
import 'package:pure_deficit/food_library.dart';
import 'package:pure_deficit/history.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:pure_deficit/profiles.dart';
import 'package:pure_deficit/quick_food_sheet.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;
  late Directory temp;
  late LocalDb store;
  late Ledger ledger;
  late DateTime now;
  Widget page(Widget child) => ChangeNotifierProvider.value(
    value: ledger,
    child: MaterialApp(home: child),
  );
  void narrow(WidgetTester t) {
    t.view.physicalSize = const Size(320, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('history138');
    await databaseFactory.setDatabasesPath(temp.path);
    store = await LocalDb.open();
    now = DateTime(2026, 12, 29, 3, 59);
    ledger = Ledger(
      store,
      now: () => now,
      requestAdvice: (_, snapshot) async => '离线',
    );
    for (final id in [1, 2]) {
      await store.db.insert('profiles', {
        'id': id,
        'name': '合成$id',
        'sex': '女',
        'age': 31,
        'height': 165.0,
        'start': 70.0,
        'target': 65.0,
        'activity': 1.2,
        'diet': '',
        'limits': '',
        'began': '2026-12-01',
      });
    }
    await ledger.reload();
  });
  tearDown(() async {
    ledger.dispose();
    await store.db.close();
    await temp.delete(recursive: true);
  });

  test('角色隔离覆盖旧库晋升、预设排序、不同人同名食物及错误 ID', () async {
    final db = store.db;
    await db.update('food_library', {
      'source': 'ai_promoted',
      'use_count': 77,
    }, where: "name='米饭'");
    await db.insert('food_library', {
      'name': '旧菜',
      'name_key': '旧菜',
      'category': '主食',
      'unit_label': '份',
      'default_step': 1,
      'source': 'ai_promoted',
      'kcal_per_unit': 500,
    });
    Future<List<Food>> foods(int id) => FoodLibrary.forOwner(db, id);
    final rice = (await foods(1)).firstWhere((f) => f.name == '米饭');
    expect(rice.row['source'], 'preset');
    expect(rice.row['use_count'], 0);
    expect((await foods(1)).any((f) => f.name == '旧菜'), isFalse);
    await ledger.quickAdd({rice.id: 1}, '早餐');
    expect((await foods(1)).first.row['use_count'], 1);
    expect((await foods(2)).first.row['use_count'], 0);
    Future<void> add(int owner, int kcal) => FoodLibrary.recognized(
      db,
      {'name': '自家菜', 'kcal': kcal},
      now,
      owner: owner,
    );
    await add(1, 300);
    await add(2, 100);
    expect((await foods(1)).any((f) => f.name == '自家菜'), isFalse);
    await add(1, 400);
    await add(2, 200);
    final a = (await foods(1)).firstWhere((f) => f.name == '自家菜');
    expect(a.kcal, 350);
    expect((await foods(2)).firstWhere((f) => f.name == '自家菜').kcal, 150);
    await expectLater(
      FoodLibrary.use(db, {a.id: 1}, now, owner: 2),
      throwsFormatException,
    );
    final backup = await store.exportJson();
    await store.importJson(backup);
    expect((await foods(2)).firstWhere((f) => f.name == '自家菜').kcal, 150);
  });

  testWidgets('新建档案起点跟随，手动优先，编辑保留历史起点，窄屏可保存', (t) async {
    narrow(t);
    await t.pumpWidget(page(ProfileForm(settings: () {})));
    Finder field(String label) => find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == label,
    );
    String start() => t.widget<TextField>(field('起点体重')).controller!.text;
    for (final (label, value) in [
      ('姓名', '新角色'),
      ('年龄', '30'),
      ('身高', '168'),
      ('当前体重', '67.5'),
      ('目标体重', '62'),
    ]) {
      await t.ensureVisible(field(label));
      await t.enterText(field(label), value);
    }
    expect(start(), '67.5');
    await t.enterText(field('起点体重'), '72');
    await t.enterText(field('当前体重'), '66');
    expect(start(), '72');
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    final save = find.text('创建角色，开始记录');
    await t.ensureVisible(save);
    await t.pumpAndSettle();
    await t.tap(save);
    await t.pumpAndSettle();
    expect(ledger.profile!.start, 72);
    expect(ledger.kg, 66);
    await t.pumpWidget(
      page(
        ProfileForm(
          key: const ValueKey('edit'),
          plan: ledger.profile,
          weight: ledger.kg,
        ),
      ),
    );
    await t.enterText(field('当前体重'), '65');
    expect(start(), '72.0');
    expect(t.takeException(), isNull);
  });

  testWidgets('真实历史合并追加，零食不达成，跨四点更正旧餐，切换角色立即清空', (t) async {
    narrow(t);
    const yesterday = '2026-12-28';
    await ledger.add(
      [
        {'name': '清蒸鱼', 'kcal': 300},
      ],
      '午餐',
      '',
      false,
    );
    now = now.add(const Duration(seconds: 2));
    await ledger.add(
      [
        {'name': '米饭', 'kcal': 174},
      ],
      '午餐',
      '',
      false,
    );
    await ledger.setTableBasis(
      '晚餐',
      (await ledger.tableBases('晚餐')).firstWhere((b) => b.generic),
    );
    Future<TableMeal> ready(String meal) async {
      final shot = (await ledger.saveTable(
        owner: 1,
        day: ledger.date,
        meal: meal,
        pending: true,
      ))!;
      await ledger.finishTable(
        shot,
        const TableReading(advice: '合成测试', dishes: ['蒸鱼']),
      );
      return ledger.tableFor(meal)!;
    }

    final table = await ready('晚餐');
    now = DateTime(2026, 12, 29, 4);
    await ledger.reload();
    await ledger.add(
      [
        {'name': '松子', 'kcal': 100},
      ],
      '零食',
      '',
      false,
    );
    expect(
      (await ledger.getLatestSameMeal(
        profileId: 1,
        mealType: '午餐',
        currentLogicalDate: ledger.date,
      ))!.totalKcal,
      474,
    );
    await t.pumpWidget(page(const HistoryPage()));
    await t.pumpAndSettle();
    expect(find.textContaining('已达成'), findsNothing);
    expect(find.textContaining('估算缺口'), findsNothing);
    expect(find.textContaining('已记录 100 kcal'), findsOneWidget);
    await t.ensureVisible(find.text(yesterday));
    await t.pumpAndSettle();
    await t.tap(find.text(yesterday));
    await t.pumpAndSettle();
    Future<void> press(String label) async {
      final finder = find.text(label);
      await t.ensureVisible(finder);
      await t.pumpAndSettle();
      await t.tap(finder);
      await t.pumpAndSettle();
    }

    await press('比平时少');
    expect((await ledger.tableHistory(1)).single.kcal, lessThan(table.kcal!));
    expect(ledger.estimatedKcal, 0);
    await press('只留记录');
    expect((await ledger.tableHistory(1)).single.kcal, isNull);
    await press('设为常吃的午餐');
    await press('已记全，设为参考');
    expect((await ready('午餐')).kcal, 474);
    await t.pumpAndSettle();
    await press('撤销合餐');
    await press('撤销');
    expect((await ledger.tableHistory(1)).single.day, ledger.date);
    await ledger.select(2);
    await t.pump();
    expect(find.textContaining('清蒸鱼'), findsNothing);
    await t.pumpAndSettle();
    expect(find.text(yesterday), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('归档步数与运动去重，只有三餐齐全才显示账面，体重按日覆盖', (t) async {
    await ledger.weight(69);
    await ledger.weight(68);
    final base = ledger.baseTdee;
    for (final meal in ['早餐', '午餐', '晚餐']) {
      await ledger.add(
        [
          {'name': '番茄鸡蛋饭', 'kcal': 410},
        ],
        meal,
        '',
        false,
      );
    }
    await ledger.add(
      [
        {'name': '步行', 'kcal': 40},
      ],
      '运动',
      '',
      false,
    );
    await store.setPref(
      'walk:1:${ledger.date}',
      '{"count":8000,"credit":71,"source":"health"}',
    );
    now = DateTime(2026, 12, 29, 4);
    await ledger.reload();
    await t.pumpWidget(page(const HistoryPage()));
    await t.pumpAndSettle();
    expect(find.textContaining('8000 步 · 净修正 +31 kcal'), findsOneWidget);
    expect(find.textContaining('账面估算缺口 ${base - 1230 + 71} /'), findsOneWidget);
    await t.tap(find.text('体重变化'));
    await t.pumpAndSettle();
    expect(find.text('68.0 kg'), findsOneWidget);
    expect(find.text('69.0 kg'), findsNothing);
    expect(find.textContaining('称重 1 天'), findsOneWidget);
  });

  testWidgets('完整三餐显示账面，快捷点选窄屏与切换角色', (t) async {
    narrow(t);
    for (final meal in ['早餐', '午餐', '晚餐']) {
      await ledger.add(
        [
          {'name': '鸡肉套餐', 'kcal': 300},
        ],
        meal,
        '',
        false,
      );
    }
    await t.pumpWidget(page(const HistoryPage()));
    await t.pumpAndSettle();
    expect(find.textContaining('账面估算缺口'), findsOneWidget);
    await t.pumpWidget(
      page(
        Scaffold(
          body: QuickFoodSheet(
            ai: const SizedBox.shrink(),
            editMeal: (_, _) async => false,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('米饭'), findsOneWidget);
    await t.tap(find.text('历史同款'));
    await t.pumpAndSettle();
    t.view.viewInsets = const FakeViewPadding(bottom: 360);
    addTearDown(t.view.resetViewInsets);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    t.view.resetViewInsets();
    await t.pumpAndSettle();
    await ledger.select(2);
    await t.pumpAndSettle();
    expect(find.text('米饭'), findsNothing);
    expect(t.takeException(), isNull);
  });
}
