import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/domain.dart';
import 'package:pure_deficit/history.dart';
import 'package:pure_deficit/history_review.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:pure_deficit/meal_history.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const today = '2026-12-29';
RowData item(String name, int kcal, {String slot = '晚餐', int day = 28}) => {
  'profile_id': 1,
  'logical_date': '2026-12-$day',
  'category': slot,
  'name': name,
  'kcal': kcal,
  'created': '2026-12-${day}T18:30:00',
  'comment': '',
  'warning': 0,
};
List<MealLog> candidate(List<RowData> rows, {bool manual = false}) =>
    trustedHistory(rows, owner: 1, before: today, meal: '晚餐', manual: manual);
DayReview review(List<RowData> rows) => DayReview.from({
  'items': rows,
  'tables': <TableMeal>[],
  'base': 2000,
  'budget': 1550,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('主食需有食物或完整套餐证据，排除饮品、否定描述和整桌', () {
    for (final name in [
      '米饭 · 150g',
      '杂粮饭',
      '牛肉面',
      '米线',
      '全麦面包 2片',
      '鸡肉套餐',
      '番茄鸡蛋饭',
      '鱼肉套餐',
      '豆腐盖饭',
    ]) {
      expect(hasStapleEvidence(name), isTrue, reason: name);
    }
    for (final name in [
      '清蒸鱼',
      '清炒青菜',
      '个人正餐',
      '晚饭',
      '玉米汁',
      '薯片',
      '燕麦奶',
      '米酒',
      '不含米饭',
      '鸡肉套餐（无主食）',
      '鸡肉套餐 主食另计',
      '四人份鸡肉套餐',
      '水果套餐',
    ]) {
      expect(hasStapleEvidence(name), isFalse, reason: name);
    }
  });
  test('三个独立日期鱼和菜只供明选，不取自动中位数，追加饭按实际记录', () {
    final rows = [
      for (final day in [26, 27, 28]) ...[
        item('清蒸鱼', 380, day: day),
        item('青菜', 100, day: day),
      ],
    ];
    expect(candidate(rows), isEmpty);
    expect(candidate(rows, manual: true).map((m) => m.totalKcal), [
      480,
      480,
      480,
    ]);
    expect(candidate([...rows, item('米饭', 0)]), isEmpty);
    expect(candidate([...rows, item('米饭', 116)..['profile_id'] = 2]), isEmpty);
    expect(candidate([...rows, item('米饭', 116, slot: '午餐')]), isEmpty);
    expect(candidate([...rows, item('米饭', 116)]).single.totalKcal, 596);
    expect(candidate([item('鱼肉套餐', 500)..['note'] = '不含主食']), isEmpty);
    expect(candidate([item('完整晚餐', 600)]), isEmpty);
    expect(candidate([item('完整晚餐', 600)], manual: true).single.totalKcal, 600);
  });
  test('三餐只有单项零食果蔬饮品及加饭时，保留摄入但不比较目标', () {
    for (final name in [
      '黄瓜 · 1根',
      '草莓',
      '西兰花',
      '无糖拿铁',
      '轻饮',
      '鲜橙汁',
      '早餐奶',
      '水果套餐',
      '巧克力',
      '水煮蛋',
      '奶茶',
      '薯片',
      '米饭 · 100g',
      '加饭',
      '追加鸡肉',
      '无名条目',
    ]) {
      final r = review([
        for (final slot in mainMealSlots) item(name, 30, slot: slot),
      ]);
      expect(r.intake, 90);
      expect(r.slots, 0, reason: name);
      expect(r.canCompare, isFalse);
    }
    expect(hasMainMeal('早餐', [item('黄瓜', 30), item('草莓', 20)]), isFalse);
    expect(hasMainMeal('晚餐', [item('加饭', 120), item('饮料', 90)]), isFalse);
  });
  test('明确正餐及常见主食搭配保留，缺一餐不比较', () {
    for (final name in [
      '个人正餐',
      '完整晚餐',
      '整餐',
      '一人份套餐',
      '牛肉面',
      '鸡肉套餐',
      '番茄鸡蛋饭',
    ]) {
      expect(hasMainMeal('晚餐', [item(name, 650)]), isTrue, reason: name);
    }
    final rows = [
      item('全麦面包', 160, slot: '早餐'),
      item('纯牛奶', 150, slot: '早餐'),
      item('米饭', 160, slot: '午餐'),
      item('清蒸鱼', 250, slot: '午餐'),
      item('个人正餐', 650),
    ];
    expect(review(rows).canCompare, isTrue);
    expect(review(rows.take(4).toList()).canCompare, isFalse);
  });

  group('本地历史', () {
    late LocalDb store;
    late Ledger ledger;
    setUp(() async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfiNoIsolate;
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final dir = await Directory.systemTemp.createTemp('history2-');
      await databaseFactory.setDatabasesPath(dir.path);
      store = await LocalDb.open();
      ledger = Ledger(
        store,
        now: () => DateTime(2026, 12, 29, 19),
        requestAdvice: (_, _) async => '本地',
      );
      addTearDown(() async {
        ledger.dispose();
        await store.db.close();
        await dir.delete(recursive: true);
      });
    });
    testWidgets('三天鱼菜不自动生成暂估，明选说明实际依据，黄瓜日没有缺口或负评', (t) async {
      await store.db.insert('profiles', {
        'id': 1,
        'name': '合成',
        'sex': '女',
        'age': 30,
        'height': 165.0,
        'start': 70.0,
        'target': 60.0,
        'activity': 1.2,
        'diet': '',
        'limits': '',
        'began': '2026-11-01',
      });
      for (final day in [26, 27, 28]) {
        await store.db.insert('meal_logs', item('清蒸鱼', 380, day: day));
        await store.db.insert('meal_logs', item('青菜', 100, day: day));
      }
      for (final slot in mainMealSlots) {
        await store.db.insert(
          'meal_logs',
          item('黄瓜 · 1根', 30, day: 25, slot: slot),
        );
      }
      await store.db.insert('days', {
        'profile_id': 1,
        'logical_date': '2026-12-25',
        'base': 2000,
        'budget': 1550,
        'style': 'light',
      });
      await ledger.reload();
      final shot = (await ledger.saveTable(
        owner: 1,
        day: today,
        meal: '晚餐',
        pending: true,
      ))!;
      await ledger.finishTable(
        shot,
        const TableReading(advice: '先尝青菜', dishes: ['清蒸鱼', '青菜', '米饭']),
      );
      expect(ledger.tableFor('晚餐')!.kcal, isNull);
      await t.pumpWidget(
        ChangeNotifierProvider.value(
          value: ledger,
          child: const MaterialApp(home: HistoryPage()),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('2026-12-28'));
      await t.pumpAndSettle();
      final choose = find.text('设为常吃的晚餐');
      await t.ensureVisible(choose);
      await t.pumpAndSettle();
      await t.tap(choose);
      await t.pumpAndSettle();
      expect(find.textContaining('清单里没有明确的主食记录'), findsOneWidget);
      await t.tap(find.text('已记全，设为参考'));
      await t.pumpAndSettle();
      final manual = ledger.tableFor('晚餐')!;
      expect(manual.kcal, 480);
      expect(manual.includesStaple, isFalse);
      await t.scrollUntilVisible(find.text(today), -200);
      await t.pumpAndSettle();
      await t.tap(find.text(today));
      await t.pumpAndSettle();
      expect(find.textContaining('参考餐未注明主食'), findsOneWidget);
      expect(find.textContaining('已含平常主食'), findsNothing);
      await ledger.setTableBasis('晚餐', null);
      await t.pumpAndSettle();
      expect(ledger.tableFor('晚餐')!.kcal, isNull);
      await t.pumpAndSettle();
      await t.scrollUntilVisible(find.text('2026-12-25'), 200);
      await t.pumpAndSettle();
      expect(find.textContaining('已记录 90 kcal'), findsOneWidget);
      expect(find.textContaining('估算缺口'), findsNothing);
      expect(find.textContaining('达成'), findsNothing);
    });
  });
}
