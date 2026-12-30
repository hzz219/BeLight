import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';
import 'package:pure_deficit/entry_sheet.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/domain.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:pure_deficit/slide_deck.dart';
import 'package:pure_deficit/main.dart';

class _Offline extends HttpOverrides {
  int attempts = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    throw StateError('离线测试禁止 HTTP');
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('未配置 AI 时历史复用、微调与单餐小计均离线完成', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    final file = 'qa-reuse-${DateTime.now().microsecondsSinceEpoch}.db';
    final store = await LocalDb.open(filename: file);
    final db = store.db;
    var now = DateTime(2026, 12, 3, 3);
    final ledger = Ledger(store, now: () => now);
    final offline = _Offline(), previous = HttpOverrides.current;
    HttpOverrides.global = offline;
    addTearDown(() async {
      HttpOverrides.global = previous;
      ledger.dispose();
      await db.close();
      await deleteDatabase(p.join(await getDatabasesPath(), file));
    });
    for (final id in [1, 2]) {
      await db.insert('profiles', {
        'id': id,
        'name': '角色$id',
        'sex': '女',
        'age': 30,
        'height': 165.0,
        'start': 70.0,
        'target': 65.0,
        'activity': 1.2,
        'diet': '',
        'limits': '',
        'began': '2026-10-01',
      });
    }
    const today = '2026-12-02', yesterday = '2026-12-01';
    Future<void> seed(
      String date,
      String time,
      String meal,
      String food,
      int kcal, {
      int owner = 1,
    }) async {
      await db.insert(logTable(meal), {
        'profile_id': owner,
        'logical_date': date,
        'created': '${date}T$time',
        'category': meal,
        'name': food,
        'kcal': kcal,
        'comment': '原评语',
        'warning': 0,
        if (meal == '运动') 'duration_minutes': 30,
      });
    }

    await seed(yesterday, '18:00', '晚餐', '鸡胸肉 · 150g', 250);
    await seed(yesterday, '18:00', '晚餐', '荞麦面', 160);
    await seed('2026-11-29', '12:00', '午餐', ' 荞麦面 ', 160);
    await seed('2026-11-29', '12:00', '午餐', '鸡胸肉', 250);
    await seed(yesterday, '12:00', '午餐', '米饭', 100);
    await seed(yesterday, '12:20', '午餐', '青菜', 40);
    await seed(yesterday, '19:00', '运动', '快走', 200);
    await seed('2026-11-02', '10:00', '加餐', '三十天边界', 1);
    await seed('2026-11-01', '10:00', '加餐', '已过期', 1);
    await seed('2026-11-25', '08:00', '早餐', '七天边界鸡蛋三明治', 320);
    await seed(today, '08:00', '加餐', '今天的记录', 3);
    await seed(yesterday, '13:00', '午餐', '另一角色', 4, owner: 2);
    await db.insert('days', {
      'profile_id': 1,
      'logical_date': yesterday,
      'style': 'light',
      'budget': 1230,
      'base': 2000,
    });
    for (final (date, kg) in [(yesterday, 70.0), (today, 69.8)]) {
      await db.insert('weights', {
        'profile_id': 1,
        'logical_date': date,
        'kg': kg,
      });
    }
    await ledger.reload();
    expect(ledger.date, today);
    final all = await ledger.getRecentReusableMeals(profileId: 1);
    final dinner = all.firstWhere((m) => m.mealType == '晚餐');
    expect(
      (await ledger.getRecentReusableMeals(profileId: 1, mealType: '')).length,
      all.length,
    );
    expect(dinner.repeatCount, 2);
    expect(dinner.lastLogicalDate, yesterday);
    expect(dinner.totalKcal, 410);
    expect(all.map((r) => r.summary), contains('三十天边界'));
    for (final excluded in ['已过期', '今天的记录', '另一角色']) {
      expect(all.map((r) => r.summary), isNot(contains(excluded)));
    }
    Future<MealLog?> latest(String meal) => ledger.getLatestSameMeal(
      profileId: 1,
      mealType: meal,
      currentLogicalDate: today,
    );
    expect((await latest('早餐'))!.summary, '七天边界鸡蛋三明治');
    expect(await latest('加餐'), isNull);
    expect(await db.query('api_usage_logs'), isEmpty);

    t.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await t.pumpWidget(
      ChangeNotifierProvider.value(
        value: ledger,
        child: MaterialApp(
          theme: ledger.style.theme,
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: const Landing(),
        ),
      ),
    );
    await t.pumpAndSettle();
    Future<void> tap(Finder finder) async {
      if (finder.hitTestable().evaluate().isEmpty) {
        await t.ensureVisible(finder);
      }
      await t.tap(finder);
      await t.pumpAndSettle();
    }

    // The table selector can also say 午餐. Target the actual food card,
    // returning from the exercise page before looking for its children.
    final records = find.byWidgetPredicate(
      (w) => w is SlideDeck && w.name == '今日记录',
    );
    Future<void> showMeals() async {
      final first = find.descendant(
        of: records,
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == '今日记录第1页',
        ),
      );
      await tap(first);
      await t.pumpAndSettle();
    }

    Future<void> openLunch() async {
      await showMeals();
      await tap(find.descendant(of: records, matching: find.text('午餐')));
    }

    Future<void> press(String text) async {
      final finder = find.text(text);
      for (var i = 0; i < 60 && finder.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(
        finder,
        findsWidgets,
        reason:
            '找不到「$text」，当前文字：${t.widgetList<Text>(find.byType(Text)).map((w) => w.data).join(' ')}',
      );
      await tap(finder.last);
    }

    Future<void> waitForCommit({bool appended = false}) async {
      final openSheet = appended
          ? find.byType(MealDetailSheet)
          : find.byType(BottomSheet);
      // A native SQLite transaction can still be running after the last animation frame.
      for (
        var i = 0;
        i < 100 &&
            find.byType(BottomSheet).evaluate().length > (appended ? 1 : 0);
        i++
      ) {
        await t.pump(const Duration(milliseconds: 50));
      }
      await t.pumpAndSettle();
      expect(find.text('复用失败，请重试'), findsNothing);
      if (appended) {
        expect(openSheet, findsOneWidget);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
      }
      expect(find.byType(BottomSheet), findsNothing);
    }

    await press('+ 记录午餐');
    expect(find.text('昨天午餐：米饭、青菜'), findsOneWidget);
    await press('昨天午餐：米饭、青菜');
    expect(find.text('微调后入账'), findsOneWidget);
    expect(find.text('合计 140 kcal'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(ledger.forMeal('午餐'), isEmpty);
    await press('历史同款');
    expect(
      t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '仅看午餐')).selected,
      isTrue,
    );
    await press('全部餐次');
    expect(find.text('吃过 2 次'), findsOneWidget);
    await t.enterText(find.byType(TextField).hitTestable(), '鸡胸肉');
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    expect(find.text('昨天 · 晚餐'), findsOneWidget);
    await press('复用');
    await waitForCommit();
    expect(sumCalories(ledger.forMeal('午餐')), 410);
    expect(ledger.forMeal('晚餐'), isEmpty);
    expect(ledger.forMeal('午餐').every((i) => i['comment'] == '原评语'), isTrue);
    now = now.add(const Duration(seconds: 1));
    await openLunch();
    expect(find.text('午餐明细'), findsOneWidget);
    await press('追加食物');
    await press('复用');
    await waitForCommit(appended: true);
    expect(sumCalories(ledger.forMeal('午餐')), 550);

    now = now.add(const Duration(seconds: 1));
    await openLunch();
    await press('追加食物');
    await press('历史同款');
    await press('全部餐次');
    await press(dinner.summary);
    await tap(find.byTooltip('删除单品').first);
    await press('160 kcal ✎');
    await t.enterText(find.byType(TextFormField).last, '180');
    await press('保存');
    await press('添加单品');
    await t.enterText(find.byType(TextFormField).first, '番茄');
    await t.enterText(find.byType(TextFormField).last, '20');
    await press('保存');
    await press('确认入账');
    await waitForCommit(appended: true);
    expect(sumCalories(ledger.forMeal('午餐')), 750);
    expect((await latest('晚餐'))!.totalKcal, 410);

    final intakeBeforeSnacks = ledger.eaten;
    for (var i = 0; i < 2; i++) {
      now = now.add(const Duration(minutes: 1));
      await showMeals();
      await tap(find.byTooltip('添加零食'));
      await t.enterText(find.byType(TextField).hitTestable(), '水煮蛋');
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      await tap(find.byTooltip('增加水煮蛋'));
      await press('直接入账');
      await waitForCommit();
    }
    final snacks = ledger.forMeal('零食');
    expect(snacks, hasLength(2));
    final snackKcal = sumCalories(snacks);
    expect(ledger.eaten, intakeBeforeSnacks + snackKcal);
    await showMeals();
    await press('2 次 · $snackKcal kcal');
    expect(find.text('零食明细'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();

    await tap(find.byTooltip('历史日历'));
    expect(find.text('快走 · 30 分钟'), findsNothing);
    expect(find.text('450 kcal'), findsNothing);
    await press(yesterday);
    expect(find.text('140 kcal'), findsOneWidget);
    expect(find.text('410 kcal'), findsOneWidget);
    expect(find.text('快走 · 30 分钟'), findsOneWidget);
    expect(find.text('-200 kcal'), findsNWidgets(2));
    expect(find.text('米饭'), findsOneWidget);
    expect(find.text('青菜'), findsOneWidget);
    expect(find.text('复用'), findsNothing);
    await press(yesterday);
    expect(find.text('米饭'), findsNothing);
    await tap(find.byTooltip('按日期查看'));
    await press('确定');
    expect(find.text('零食'), findsOneWidget);
    expect(find.text('750 kcal'), findsOneWidget);
    expect(find.text('番茄'), findsOneWidget);
    await press('体重变化');
    expect(find.text('记录今日体重'), findsNothing);
    expect(find.text('较上次 -0.2 kg'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();

    // Foreground validation also works without a configured provider.
    now = now.add(const Duration(minutes: 21));
    await ledger.checkDate();
    expect(offline.attempts, 0);
    expect(await db.query('api_usage_logs'), isEmpty);

    final image = File(p.join((await getDatabasesPath()), '$file.jpg'));
    await image.writeAsBytes([1]);
    addTearDown(() async {
      if (await image.exists()) await image.delete();
    });
    final withPhoto = MealLog(
      profileId: 1,
      mealType: dinner.mealType,
      lastLogicalDate: yesterday,
      comment: dinner.comment,
      warning: false,
      items: dinner.items,
      imagePath: image.path,
    );
    Future<MealLog?> photoResult() => store.getLatestSameMeal(
      profileId: 1,
      mealType: '晚餐',
      currentLogicalDate: '2026-12-03',
    );
    await ledger.reuseMealLog(source: withPhoto, targetMealType: '晚餐');
    expect((await photoResult())!.imagePath, image.path);
    await image.delete();
    now = now.add(const Duration(seconds: 1));
    await ledger.reuseMealLog(source: withPhoto, targetMealType: '晚餐');
    // A repeated identical batch stays in the ledger, but it is ambiguous
    // as a reusable meal. The next eligible day has no photo.
    expect((await photoResult())!.imagePath, isNull);
    expect(offline.attempts, 0);
    expect(await db.query('api_usage_logs'), isEmpty);
  });
}
