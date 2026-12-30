import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:pure_deficit/dashboard.dart';
import 'package:pure_deficit/entry_sheet.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/domain.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:pure_deficit/steps.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;
  late LocalDb store;
  late Ledger ledger;
  late Directory temp;
  var now = DateTime(2026, 12, 29, 18);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('table-home-test-');
    await databaseFactory.setDatabasesPath(temp.path);
    store = await LocalDb.open();
    ledger = Ledger(
      store,
      now: () => now,
      readSteps: (_, _, _, _) async => {'status': 'ok', 'count': 12000},
      requestAdvice: (_, _) async => '测试建议',
    );
    for (final id in [1, 2]) {
      await store.db.insert('profiles', {
        'id': id,
        'name': '模拟$id',
        'sex': '女',
        'age': 30,
        'height': 170.0,
        'start': 70.0,
        'target': 60.0,
        'activity': 1.35,
        'diet': '',
        'limits': '',
        'began': logicalDate(now),
      });
    }
    await ledger.reload();
    await ledger.steps.select(StepSource.health);
  });
  tearDown(() async {
    ledger.dispose();
    await store.db.close();
    await temp.delete(recursive: true);
  });

  testWidgets('实际账本的步数、合餐暂估和个人餐替换，切人和换日不显示旧餐', (t) async {
    await t.pumpWidget(
      ChangeNotifierProvider.value(
        value: ledger,
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Dashboard(
              settings: () {},
              history: () {},
              weight: () {},
              refresh: () {},
              details: (_) {},
              openEntry:
                  ({
                    bool consult = false,
                    bool photo = false,
                    String? category,
                  }) => openComposer(
                    context,
                    consult: consult,
                    photo: photo,
                    category: category,
                  ),
              advice: '本地',
              busy: false,
            ),
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      final action = find.text(label).last;
      await t.ensureVisible(action);
      await t.pumpAndSettle();
      await t.tap(action);
      await t.pumpAndSettle();
    }

    expect(ledger.stepKcal, greaterThan(0));
    expect(find.text('手记运动'), findsOneWidget);
    final before = ledger.remainingKcal;
    expect(find.text('拍整桌'), findsNothing);
    await tap('拍照');
    await tap('午餐');
    await tap('拍整桌');
    expect(find.textContaining('从相册选一张'), findsOneWidget);
    expect(find.textContaining('不拍照'), findsNothing);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(ledger.tableMeals, isEmpty);
    // Simulate a pre-upgrade placeholder. It must not change home or entry.
    await ledger.saveTable(owner: 1, day: ledger.date, meal: '午餐');
    await t.pumpAndSettle();
    expect(ledger.previewRemaining, before);
    expect(find.textContaining('未计入合餐'), findsNothing);
    await t.tap(find.text('+ 记录午餐'));
    await t.pumpAndSettle();
    expect(find.textContaining('整餐替换暂估'), findsNothing);
    await t.tap(find.byTooltip('增加米饭').last);
    await t.pumpAndSettle();
    await tap('直接入账');
    expect(find.textContaining('已有合餐记录'), findsNothing);
    expect(ledger.forMeal('午餐'), hasLength(1));
    await ledger.remove(ledger.forMeal('午餐').single);
    expect(ledger.tableFor('午餐')?.hasPhoto, false);
    Future<void> view() async {
      await tap('拍照');
      await tap('查看晚餐整桌记录');
    }

    final table = await ledger.saveTable(
      owner: 1,
      day: ledger.date,
      meal: '晚餐',
      pending: true,
      photo: Uint8List.fromList([1, 2, 3]),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('可以先开饭'), findsNothing);
    await view();
    expect(find.text('记录我的份量'), findsOneWidget);
    expect(find.textContaining('可以先开饭'), findsOneWidget);
    await ledger.finishTable(
      table!,
      const TableReading(advice: '鱼和青菜先尝。', dishes: ['蒸鱼', '青菜']),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('份量未知'), findsOneWidget);
    final reference = (await ledger.tableBases(
      '晚餐',
    )).firstWhere((row) => row.generic);
    await tap('选日常餐');
    expect(
      t.getTopLeft(find.text('家常饭菜 · 较少')).dy,
      lessThan(t.getTopLeft(find.text('面包配蛋奶')).dy),
    );
    await tap(reference.label);
    expect(ledger.eaten, 0);
    expect(find.text('${before - reference.kcal}'), findsOneWidget);
    await tap('调整整餐');
    await tap('比平时少');
    expect(ledger.estimatedKcal, inExclusiveRange(0, reference.kcal));
    expect(find.text('${before - ledger.estimatedKcal}'), findsOneWidget);
    await tap('调整整餐');
    await store.setPref('active', '2');
    await ledger.reload();
    await t.pumpAndSettle();
    expect(find.text('鱼和青菜先尝。'), findsNothing);
    expect(find.text('比平时少'), findsNothing);
    expect(ledger.tableMeals, isEmpty);
    await store.setPref('active', '1');
    await ledger.reload();
    await t.pumpAndSettle();
    expect(find.text('鱼和青菜先尝。'), findsNothing);
    await view();
    expect(find.text('鱼和青菜先尝。'), findsOneWidget);
    await ledger.add(
      [
        {'name': '个人正餐', 'kcal': 471},
      ],
      '晚餐',
      '',
      false,
    );
    await t.pumpAndSettle();
    expect(ledger.estimatedKcal, 0);
    expect(find.text('${before - 471}'), findsOneWidget);
    expect(find.textContaining('不重复扣减'), findsOneWidget);
    now = DateTime(2026, 12, 30, 4);
    await ledger.reload();
    await t.pumpAndSettle();
    expect(find.text('鱼和青菜先尝。'), findsNothing);
    expect(find.text('拍整桌'), findsNothing);
    expect(t.takeException(), isNull);
  });
}
