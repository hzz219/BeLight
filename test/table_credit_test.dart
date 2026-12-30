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
  Future<void> view(WidgetTester t) async {
    if (find.text('完成').evaluate().isNotEmpty) return;
    await press(t, '拍照');
    await press(t, '查看晚餐整桌记录');
  }

  Future<void> record(
    WidgetTester t,
    String name,
    int kcal, {
    String? action,
    String? decision,
  }) async {
    if (action == null) {
      await tap(
        t,
        find.byWidgetPredicate(
          (w) => w is Text && w.semanticsLabel == '个人记录，文字',
        ),
      );
    } else {
      await view(t);
      await press(t, '调整整餐');
      await press(t, action);
    }
    await press(t, 'AI 识别');
    await press(t, '手动添加明细');
    final fields = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextFormField),
    );
    await t.enterText(fields.at(0), name);
    await t.enterText(fields.at(1), '$kcal');
    await press(t, '保存');
    if (action == null) {
      await tap(t, find.widgetWithText(ChoiceChip, dinner));
    }
    final conflict = l.tableFor(dinner)?.kcal != null && action != '另记加饭或饮料';
    await press(t, '确认入账');
    if (conflict) {
      await press(t, decision ?? (action == '记录个人餐' ? '整餐替换暂估' : '计入这顿'));
    }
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
    await view(t);
    await press(t, '调整整餐');
    await press(t, name);
  }

  testWidgets('抵扣后调少、调多、只留、恢复、撤销，保留正式米饭', (t) async {
    await partial(t);
    for (final (name, used) in [('比平时少', 360), ('比平时多', 600), ('只留记录', 116)]) {
      await change(t, name);
      await check(t, 116, used);
      if (used > 116) expect(visible(t), contains('${used - 116}千卡'));
    }
    await press(t, '这顿怎么记');
    await press(t, '恢复自动暂估');
    await check(t, 116, 480);
    await change(t, '撤销这桌');
    await press(t, '确认撤销');
    await check(t, 116, 116);
    expect(l.tableMeals, isEmpty);
  });
  testWidgets('编辑部分、超额归零、删除部分、重拍', (t) async {
    await partial(t);
    await view(t);
    for (final amount in [200, 520, 58]) {
      await l.edit(l.forMeal(dinner).single, {'name': '米饭', 'kcal': amount});
      await check(t, amount, amount > 480 ? amount : 480);
      expect(visible(t), contains('${amount > 480 ? 0 : 480 - amount}千卡'));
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
    await view(t);
    await press(t, '选日常餐');
    await tap(t, find.textContaining('2026-12-28'));
    await check(t, 0, 480);
    expect(visible(t), contains('未注明主食'));
    await press(t, '完成');
    await mount(t, history: true);
    await press(t, today);
    expect(visible(t), contains('未注明主食'));
  });
  for (final choice in ['计入这顿', '另记加餐']) {
    testWidgets('快捷点选米饭，取消后重提 $choice', (t) async {
      await seed(t);
      await shoot();
      await mount(t);
      await change(t, '记录个人餐');
      for (var i = 0; i < 2; i++) {
        await tap(t, find.byTooltip('增加米饭'));
      }
      await press(t, '直接入账');
      await press(t, '取消');
      expect(l.eaten, 0);
      await press(t, '直接入账');
      await press(t, choice);
      await check(t, 116, choice == '计入这顿' ? 480 : 596);
    });
  }
  Future<void> draft(WidgetTester t, List<RowData> items) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(DraftStorage.channel, (c) async => null);
    addTearDown(
      () => messenger.setMockMethodCallHandler(DraftStorage.channel, null),
    );
    await t.runAsync(
      () => l.keepDraft(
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
      ),
    );
    await t.pumpAndSettle();
    expect(l.pendingDraft, isNotNull);
    await press(t, '继续');
    await press(t, '确认入账');
  }

  for (final choice in ['计入这顿', '另记加餐', '整餐替换暂估']) {
    testWidgets('个人 AI 草稿确认分流 $choice', (t) async {
      await seed(t);
      await shoot();
      await mount(t);
      await draft(t, choice == '整餐替换暂估' ? full : side);
      await press(t, choice);
      await check(
        t,
        choice == '整餐替换暂估' ? 480 : 116,
        choice == '另记加餐' ? 596 : 480,
      );
      expect(l.pendingDraft, isNull);
    });
  }
  testWidgets('只补剩余两道菜，保留已记的米饭并结束暂估', (t) async {
    await partial(t);
    await draft(t, full.skip(1).toList());
    await press(t, '只补新菜');
    await check(t, 480, 480);
    expect(l.forMeal(dinner).where((r) => r['name'] == '米饭'), hasLength(1));
  });
  testWidgets('同名同值第二碗明确走另记加餐，不应吞掉真实加饭', (t) async {
    await partial(t);
    await draft(t, side);
    await press(t, '另记加餐');
    await check(t, 232, 596);
    expect(l.forMeal(dinner), hasLength(1));
    expect(l.forMeal('加餐'), hasLength(1));
  });
  testWidgets('部分米饭已记，随后 AI 整餐清单含完全相同一份米饭，整餐替换后只应计一次', (t) async {
    await partial(t);
    await draft(t, full);
    await press(t, '整餐含已记，替换明细');
    expect(l.forMeal(dinner).where((r) => r['name'] == '米饭'), hasLength(1));
    await check(t, 480, 480);
  });

  testWidgets('手填整餐明确替换后删除不复活', (t) async {
    await partial(t);
    await record(t, '米饭配鱼完整套餐', 480, decision: '整餐含已记，替换明细');
    await check(t, 480, 480);
    await l.remove(l.forMeal(dinner).single);
    await check(t, 0, 0);
  });
  testWidgets('历史复用替换核验账本日、会话和已展示明细', (t) async {
    await partial(t);
    final source = MealLog(
      profileId: 1,
      mealType: dinner,
      lastLogicalDate: '2026-12-28',
      comment: '',
      warning: false,
      items: full,
    );
    MealConflict snapshot({int? session}) => MealConflict(
      l.tableFor(dinner)!,
      session ?? l.session,
      l.forMeal(dinner),
      replace: true,
    );
    Future<void> reuse(MealConflict conflict) => l.reuseMealLog(
      source: source,
      targetMealType: dinner,
      conflict: conflict,
    );
    await t.runAsync(() async {
      final stale = snapshot();
      await expectLater(
        reuse(snapshot(session: l.session + 1)),
        throwsFormatException,
      );
      final first = now;
      now = DateTime(2026, 12, 30, 4);
      await expectLater(reuse(stale), throwsFormatException);
      now = first;
      await l.edit(l.forMeal(dinner).single, {'name': '米饭', 'kcal': 100});
      await expectLater(reuse(stale), throwsFormatException);
      expect(l.eaten, 100);
      await reuse(snapshot());
    });
    await check(t, 480, 480);
  });
  for (final event in ['取消', '换日', '换人']) {
    testWidgets('整餐替换对话框打开后$event，米饭与 AI 草稿保持原样', (t) async {
      await partial(t);
      final old = l.forMeal(dinner).single;
      await draft(t, full);
      final draftId = l.pendingDraft!.id;
      expect(visible(t), contains('共480千卡'));
      expect(visible(t), contains('共596千卡'));
      if (event == '换人') {
        final p = Map<String, Object?>.from(l.profile!.row)
          ..['id'] = 2
          ..['name'] = '乙';
        await store.db.insert('profiles', p);
        await store.setPref('active', '2');
        await l.reload();
      } else if (event == '换日') {
        now = DateTime(2026, 12, 30, 4);
        await l.reload();
      }
      await t.pumpAndSettle();
      final label = event == '取消' ? '取消' : '整餐含已记，替换明细';
      if (event == '取消' || find.text(label).evaluate().isNotEmpty) {
        await press(t, label);
        expect(find.text('整餐含已记，替换明细'), findsNothing);
      }
      if (event != '取消') {
        expect(l.entries, isEmpty);
        expect(l.tableMeals, isEmpty);
      }
      now = DateTime(2026, 12, 29, 18);
      await store.setPref('active', '1');
      await l.reload();
      await t.pumpAndSettle();
      expect(l.forMeal(dinner).single, old);
      expect(l.pendingDraft?.id, draftId);
      expect(l.pendingDraft?.totalKcal, 480);
      expect(before - l.previewRemaining, 480);
      expect(l.eaten, 116);
    });
  }
}
