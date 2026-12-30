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
import 'package:pure_deficit/food_library.dart';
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
  const total = 480, rice = 116;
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
    if (conflict) await press(t, action == '记录个人餐' ? '整餐替换暂估' : '计入这顿');
  }

  String visible(WidgetTester t) => t
      .widgetList<Text>(find.byType(Text))
      .map((e) => e.data ?? e.textSpan?.toPlainText() ?? '')
      .join('\n')
      .replaceAll(RegExp('[ \u00a0]'), '');
  Future<void> check(WidgetTester t, int intake, int used) async {
    await l.reload();
    await t.pumpAndSettle();
    debugPrint(
      'PROBE 正式=${l.eaten} 合计扣减=${before - l.previewRemaining} 暂估净额=${l.remainingKcal - l.previewRemaining}',
    );
    expect(l.eaten, intake);
    expect(
      before - l.previewRemaining,
      used,
      reason: '整餐内米饭应计一次，单独加餐另计，正式主餐覆盖暂估',
    );
    expect(l.remainingKcal - l.previewRemaining, used - intake);
    expect(find.text('${before - used}'), findsWidgets);
  }

  Future<void> checkPartial(WidgetTester t) async {
    await check(t, rice, total);
    final home = visible(t);
    expect(home, contains('剩余可吃约'));
    final detail = find.byTooltip('预算与暂估明细');
    if (detail.evaluate().isNotEmpty) {
      if (detail.hitTestable().evaluate().isEmpty) {
        await t.dragFrom(const Offset(213, 410), const Offset(0, -200));
        await t.pumpAndSettle();
      }
      expect(detail.hitTestable(), findsOneWidget);
      await t.tap(detail);
      await t.pumpAndSettle();
    }
    final explanation = '$home\n${visible(t)}';
    debugPrint('PROBE 部分记录说明 $explanation');
    expect(explanation, contains('364'), reason: '应能看到仍预留的 364 千卡');
    expect(explanation, contains('116'), reason: '应能看到已计的 116 千卡');
    expect(
      explanation,
      matches(RegExp('抵扣|扣除|已计|已记|已含|预留|补差|差额|另计|部分|还留|剩余暂估')),
    );
  }

  testWidgets('4A 先拍后从个人文字入口手填晚餐米饭，116 + 364 = 480', (t) async {
    await seed(t);
    await shoot();
    await mount(t);
    await check(t, 0, total);
    await record(t, '米饭', rice);
    await checkPartial(t);
  });
  testWidgets('4B 先记晚餐米饭再拍整桌，同样只扣 480', (t) async {
    await seed(t);
    await mount(t);
    await record(t, '米饭', rice);
    await check(t, rice, rice);
    await shoot();
    await checkPartial(t);
  });
  testWidgets('4C 主动另记额外加饭 116，整餐和加餐共扣 596', (t) async {
    await seed(t);
    await shoot();
    await mount(t);
    await record(t, '米饭', rice, action: '另记加饭或饮料');
    await check(t, rice, total + rice);
  });
  testWidgets('4D 明确改记完整个人餐 650，删除正式餐后原估算不复活', (t) async {
    await seed(t);
    await shoot();
    await mount(t);
    await record(t, '米饭配清蒸鱼和青菜完整套餐', 650, action: '记录个人餐');
    await check(t, 650, 650);
    await l.remove(l.forMeal(dinner).single);
    await check(t, 0, 0);
  });
  testWidgets('4E 整餐内米饭与主动另记加饭并存，两份正式合计232，预留364', (t) async {
    await seed(t);
    await shoot();
    await mount(t);
    await record(t, '米饭', rice);
    // Use the actual quick-food ledger action to add one *extra* serving.
    final riceFood = (await FoodLibrary.forOwner(
      store.db,
      1,
    )).singleWhere((f) => f.name == '米饭');
    await l.quickAdd({riceFood.id: 1.0}, '加餐');
    await check(t, rice * 2, total + rice);
  });
  testWidgets('4F 已先记完整个人晚餐，拍照只给建议，删除后不复活', (t) async {
    await seed(t);
    await l.add(
      const [
        {'name': '米饭配清蒸鱼和青菜完整套餐', 'kcal': 650},
      ],
      dinner,
      '',
      false,
    );
    await t.pumpAndSettle();
    await shoot();
    await mount(t);
    await check(t, 650, 650);
    await l.remove(l.forMeal(dinner).single);
    await check(t, 0, 0);
  });
  for (final history in [false, true]) {
    testWidgets('5 ${history ? "历史" : "首页"} 连续三天只记鱼和青菜，不能声称已含主食', (t) async {
      await seed(t, staple: false);
      await shoot();
      await mount(t, history: history);
      if (history) {
        await press(t, today);
      } else {
        await view(t);
      }
      final text = visible(t);
      expect(text, contains('清蒸鱼'));
      debugPrint(
        'PROBE ${history ? "历史" : "首页"} ${text.split("\n").where((v) => v.contains("主食") || v.contains("暂估") || v.contains("未知")).join(" / ")}',
      );
      expect(
        text,
        isNot(matches(RegExp(r'(已含|已计入|已包含|含平常|包含平常|已算入)[^。\n]{0,10}(主食|米饭)'))),
      );
      expect(l.eaten, 0);
    });
  }
  testWidgets('5 对照 三天米饭、鱼、青菜完整参考，今天只拍鱼菜也能暂估整餐', (t) async {
    await seed(t);
    await shoot();
    await mount(t);
    await check(t, 0, total);
    await view(t);
    expect(visible(t), contains('主食'));
    expect(visible(t), contains('暂估'));
  });
  for (final complete in [false, true]) {
    testWidgets('6 历史 ${complete ? "完整三餐可比较目标" : "每餐只点选一根黄瓜不能判达成"}', (t) async {
      final cucumber = (await FoodLibrary.forOwner(
        store.db,
        1,
      )).singleWhere((f) => f.name == '黄瓜');
      for (final m in ['早餐', '午餐', '晚餐']) {
        if (complete) {
          await l.add(
            m == '早餐'
                ? const [
                    {'name': '全麦面包', 'kcal': 160},
                    {'name': '水煮蛋', 'kcal': 75},
                    {'name': '纯牛奶', 'kcal': 150},
                  ]
                : full,
            m,
            '',
            false,
          );
        } else {
          await l.quickAdd({cucumber.id: 1.0}, m);
        }
        await t.pumpAndSettle();
      }
      await mount(t, history: true);
      final text = visible(t);
      debugPrint(
        'PROBE 历史 ${text.split("\n").where((v) => v.contains("达成") || v.contains("未知") || v.contains("已记录")).join(" / ")}',
      );
      expect(text, contains(today));
      expect(l.eaten, complete ? 1345 : 90);
      expect(text, contains('${l.eaten}kcal'));
      if (complete) {
        expect(text, contains('已达成'));
      } else {
        expect(text, isNot(matches(RegExp('已达成|未达成'))));
        expect(text, matches(RegExp('未知|不足|不全|不比较|不完整')));
      }
    });
  }
}
