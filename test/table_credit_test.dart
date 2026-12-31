import 'package:pure_deficit/ai.dart';
import 'package:pure_deficit/ai_draft.dart';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:pure_deficit/dashboard.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/domain.dart';
import 'package:pure_deficit/entry_sheet.dart';

import 'package:pure_deficit/history.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;
  late LocalDb store;
  late Ledger l;
  late Directory tmp;
  late DateTime now;
  late int before;
  const dinner = '晚餐';
  const rice = 116;
  const today = '2026-12-29';
  const side = <RowData>[
    {'name': '米饭', 'kcal': rice},
  ];
  const full = <RowData>[
    ...side,
    {'name': '清蒸鱼', 'kcal': 304},
    {'name': '青菜', 'kcal': 60},
  ];
  const noRice = <RowData>[
    {'name': '清蒸鱼', 'kcal': 380},
    {'name': '青菜', 'kcal': 100},
  ];
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    tmp = await Directory.systemTemp.createTemp('meal-456-');
    await databaseFactory.setDatabasesPath(tmp.path);
    store = await LocalDb.open();
    now = DateTime(2026, 12, 29, 18);
    await store.db.insert('profiles', {
      'id': 1,
      'name': '测试',
      'sex': '女',
      'age': 30,
      'height': 170.0,
      'start': 70.0,
      'target': 60.0,
      'activity': 1.35,
      'diet': '',
      'limits': '',
      'began': '2026-11-01',
    });
    l = Ledger(store, now: () => now, requestAdvice: (_, _) async => '离线测试建议');
    await l.reload();
    before = l.previewRemaining;
  });
  tearDown(() async {
    l.dispose();
    await store.db.close();
    await tmp.delete(recursive: true);
  });

  Future<void> seed(WidgetTester t, {bool staple = true}) async {
    // Keep the draft queue on the widget test clock.
    l.dispose();
    l = Ledger(store, now: () => now, requestAdvice: (_, _) async => '离线测试建议');
    for (final day in [26, 27, 28]) {
      now = DateTime(2026, 12, day, 18);
      await l.reload();
      await l.add(staple ? full : noRice, dinner, '', false);
      await t.pumpAndSettle();
    }
    now = DateTime(2026, 12, 29, 18);
    await l.reload();
    expect(l.eaten, 0);
    expect(l.previewRemaining, before);
  }

  // Replace only the camera/model boundary. No API credentials or network.
  Future<void> shoot() async {
    final row = await l.saveTable(
      owner: 1,
      day: today,
      meal: dinner,
      pending: true,
      photo: Uint8List.fromList([1, 2, 3]),
    );
    expect(row, isNotNull);
    await l.finishTable(
      row!,
      const TableReading(dishes: ['清蒸鱼', '青菜'], advice: '先尝清蒸鱼，再配青菜。'),
    );
    expect(l.tableMeals, hasLength(1));
  }

  Future<void> mount(WidgetTester t, {bool history = false}) async {
    await t.pumpWidget(
      ChangeNotifierProvider<Ledger>.value(
        value: l,
        child: MaterialApp(
          builder: (c, child) => MediaQuery(
            data: MediaQuery.of(c).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: history
              ? const HistoryPage()
              : Builder(
                  builder: (c) => Dashboard(
                    settings: () {},
                    history: () {},
                    weight: () {},
                    refresh: () {},
                    details: (m) => showDetails(c, m),
                    openEntry:
                        ({
                          bool consult = false,
                          bool photo = false,
                          String? category,
                        }) => openComposer(
                          c,
                          consult: consult,
                          photo: photo,
                          category: category,
                        ),
                    advice: '本地建议',
                    busy: false,
                  ),
                ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    expect(f, findsWidgets);
    await t.ensureVisible(f.last);
    await t.pumpAndSettle();
    await t.tap(f.last);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  Future<void> press(WidgetTester t, String label) => tap(t, find.text(label));
  Future<void> record(
    WidgetTester t,
    String name,
    int kcal, {
    String? action,
  }) async {
    await tap(
      t,
      find.byWidgetPredicate((w) => w is Text && w.semanticsLabel == '个人记录，文字'),
    );
    await press(t, 'AI 识别');
    await press(t, '手动添加明细');
    final fields = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextFormField),
    );
    await t.enterText(fields.at(0), name);
    await t.enterText(fields.at(1), '$kcal');
    await press(t, '保存');
    await tap(
      t,
      find.widgetWithText(ChoiceChip, action == '另记加饭或饮料' ? '加餐' : dinner),
    );
    await press(t, '确认入账');
    expect(find.textContaining('已有合餐记录'), findsNothing);
  }

  String visible(WidgetTester t) => t
      .widgetList<Text>(find.byType(Text))
      .map((e) => e.data ?? e.textSpan?.toPlainText() ?? '')
      .join('\n')
      .replaceAll(RegExp('[ \u00a0]'), '');
  Future<void> check(WidgetTester t, int intake, int used) async {
    await l.reload();
    await t.pumpAndSettle();
    expect(l.eaten, intake);
    expect(
      before - l.previewRemaining,
      used,
      reason: '整餐内米饭应计一次，单独加餐另计，正式主餐覆盖暂估',
    );
    expect(l.remainingKcal - l.previewRemaining, used - intake);
    expect(find.text('${before - used}'), findsWidgets);
  }

  Future<void> partial(WidgetTester t) async {
    await seed(t);
    await shoot();
    await mount(t);
    await record(t, '米饭', 116);
    await check(t, 116, 480);
  }

  Future<void> change(WidgetTester t, String name) async {
    await l.adjustTable(
      l.tableFor(dinner)!,
      name == '比平时少'
          ? TableAmount.less
          : name == '比平时多'
          ? TableAmount.more
          : TableAmount.recordOnly,
    );
    await t.pumpAndSettle();
  }

  testWidgets('抵扣后调少、调多、只留、恢复、撤销，保留正式米饭', (t) async {
    await partial(t);
    for (final (name, used) in [('比平时少', 360), ('比平时多', 600), ('只留记录', 116)]) {
      await change(t, name);
      await check(t, 116, used);
    }
    await l.adjustTable(l.tableFor(dinner)!, TableAmount.usual);
    await check(t, 116, 480);
    await l.undoTable(l.tableFor(dinner)!);
    await check(t, 116, 116);
    expect(l.tableMeals, isEmpty);
  });
  testWidgets('编辑部分、超额归零、删除部分、重拍', (t) async {
    await partial(t);
    for (final amount in [200, 520, 58]) {
      await l.edit(l.forMeal(dinner).single, {'name': '米饭', 'kcal': amount});
      await check(t, amount, amount > 480 ? amount : 480);
      expect(l.estimatedKcal, amount > 480 ? 0 : 480 - amount);
    }
    await shoot();
    await check(t, 58, 480);
    await l.remove(l.forMeal(dinner).single);
    await check(t, 0, 480);
  });
  testWidgets('抵扣调多后备份恢复、冷开库、跨04点、历史改少', (t) async {
    await partial(t);
    await change(t, '比平时多');
    await check(t, 116, 600);
    await store.importJson(await store.exportJson());
    await check(t, 116, 600);
    await t.pumpWidget(const SizedBox.shrink());
    await t.runAsync(() async {
      l.dispose();
      await store.db.close();
      store = await LocalDb.open();
      now = DateTime(2026, 12, 30, 3, 59);
      l = Ledger(store, now: () => now, requestAdvice: (_, _) async => '离线测试');
      await l.reload();
    });
    await mount(t);
    await check(t, 116, 600);
    now = DateTime(2026, 12, 30, 4);
    await check(t, 0, 0);
    await mount(t, history: true);
    await press(t, today);
    expect(visible(t), contains('484千卡'));
    await press(t, '比平时少');
    expect(visible(t), contains('244千卡'));
    expect(l.previewRemaining, before);
  });
  testWidgets('无主食证据的鱼菜自动未知，主动指定该完整餐不冒认主食', (t) async {
    await seed(t, staple: false);
    await shoot();
    await mount(t);
    expect(l.previewRemaining, before);
    await l.setTableBasis(
      dinner,
      (await l.tableBases(
        dinner,
      )).firstWhere((b) => b.id.contains('2026-12-28')),
    );
    await check(t, 0, 480);
    await mount(t, history: true);
    await press(t, today);
    expect(visible(t), contains('未注明主食'));
  });
  testWidgets('快捷点选不弹旧冲突菜单', (t) async {
    await seed(t);
    await shoot();
    await mount(t);
    await press(t, '+ 记录晚餐');
    for (var i = 0; i < 2; i++) {
      await tap(t, find.byTooltip('增加米饭'));
    }
    await press(t, '直接入账');
    await check(t, 116, 480);
  });

  Future<void> draft(WidgetTester t, List<RowData> items) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(DraftStorage.channel, (c) async => null);
    addTearDown(
      () => messenger.setMockMethodCallHandler(DraftStorage.channel, null),
    );
    await l.keepDraft(
      PendingAiDraft(
        owner: 1,
        session: l.session,
        createdAt: now,
        mode: 'log',
        noteText: '',
        selectedMealType: dinner,
        result: Estimate(items, dinner, '', false, '', '', ''),
        items: [
          for (final i in items) {...i, 'ai': true},
        ],
      ),
    );
    await t.pumpAndSettle();
    expect(l.pendingDraft, isNotNull);
    await press(t, '继续');
    final submit = find.text('确认入账');
    await t.ensureVisible(submit);
    await t.pumpAndSettle();
    await t.tap(submit);
    await t.tap(submit);
    await t.pumpAndSettle();
    expect(find.byType(Dashboard), findsOneWidget);
    expect(find.byType(EntrySheet), findsNothing, reason: visible(t));
  }

  for (final items in [side, full]) {
    testWidgets('个人 AI 草稿直接确认 ${items.length} 项', (t) async {
      await seed(t);
      await shoot();
      await mount(t);
      await draft(t, items);
      await check(t, sumCalories(items), 480);
      expect(l.pendingDraft, isNull);
    });
  }
  testWidgets('只补剩余两道菜，保留已记的米饭并结束暂估', (t) async {
    await partial(t);
    await draft(t, full.skip(1).toList());
    await check(t, 480, 480);
    expect(l.forMeal(dinner).where((r) => r['name'] == '米饭'), hasLength(1));
  });
}
