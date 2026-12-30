import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:pure_deficit/ai_draft.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/entry_sheet.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:pure_deficit/slide_deck.dart';
import 'package:pure_deficit/main.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('同餐三次追加、双图识别、误关恢复、单项删改和清空', (t) async {
    await t.pumpWidget(const MaterialApp(home: SizedBox()));
    FlutterSecureStorage.setMockInitialValues({});
    final filename = 'qa-append-${DateTime.now().microsecondsSinceEpoch}.db';
    final store = await LocalDb.open(filename: filename);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final messages = <List>[];
    server.listen((req) async {
      final body = jsonDecode(await utf8.decoder.bind(req).join());
      final content = body['messages'][1]['content'];
      if (content is List) messages.add(content);
      final reply = content is List
          ? {
              'items': [
                {'name': '米饭 半碗', 'kcal': 100},
              ],
              'category': '晚餐',
              'shared_table': false,
              'comment': '已扣除没吃完的部分',
              'next_meal_advice': '按实际摄入更新',
            }
          : {'advice': '建议已刷新'};
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode({
          'choices': [
            {
              'message': {'content': jsonEncode(reply)},
            },
          ],
        }),
      );
      await req.response.close();
    });
    await store.apis.save(
      name: '本地测试',
      baseUrl: 'http://127.0.0.1:${server.port}/v1',
      modelName: 'fixture',
      key: 'local-test',
    );
    final ledger = Ledger(
      store,
      now: () => DateTime(
        2026,
        12,
        3,
        12,
        0,
        DateTime.now().second,
        DateTime.now().millisecond,
      ),
    );
    await store.db.insert('profiles', {
      'id': 1,
      'name': '测试',
      'sex': '女',
      'age': 30,
      'height': 165.0,
      'start': 70.0,
      'target': 65.0,
      'activity': 1.2,
      'diet': '',
      'limits': '',
      'began': '2026-12-01',
    });
    await store.db.insert('meal_logs', {
      'profile_id': 1,
      'logical_date': '2026-12-02',
      'created': '2026-12-02T12:00:00',
      'category': '午餐',
      'name': '青菜',
      'kcal': 40,
      'comment': '',
      'warning': 0,
    });
    // A side by itself is not a complete meal to reuse.
    expect(
      await ledger.getLatestSameMeal(
        profileId: 1,
        mealType: '午餐',
        currentLogicalDate: '2026-12-03',
      ),
      isNull,
    );
    await store.db.insert('meal_logs', {
      'profile_id': 1,
      'logical_date': '2026-12-02',
      'created': '2026-12-02T12:05:00',
      'category': '午餐',
      'name': '鸡肉饭',
      'kcal': 200,
      'comment': '',
      'warning': 0,
    });
    await ledger.reload();
    await ledger.add(
      [
        {'name': '豆腐', 'kcal': 80},
      ],
      '午餐',
      '',
      false,
    );
    final fixtures = await Directory.systemTemp.createTemp('meal-picker');
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAGAAAABICAIAAACGBWc0AAAAqElEQVR4nO3QMQHAIADAMJhoBGAIi1MANZC8/TrX2YO779EwqBkUDAoGBYOCQcGgYFAwKBgUDAoGBYOCQcGgYFAwKBgUDAoGBYOCQcGgYFAwKBgUDAoGBYOCQcGgYFAwKBgUDAoGBYOCQcGgYFAwKBgUDAoGBYOCQcGgYFAwKBgUDAoGBYOCQcGgYFAwKBgUDAoGBYOCQcGgYFAwKBgUDAoGBYOCQePtB4FZAjdJvSgdAAAAAElFTkSuQmCC',
    );
    final paths = [
      for (final name in ['before', 'after'])
        (await File(p.join(fixtures.path, '$name.png')).writeAsBytes(png)).path,
    ];
    const picker =
        'dev.flutter.pigeon.image_picker_android.ImagePickerApi.pickImages';
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMessageHandler(
      picker,
      (_) async => const StandardMessageCodec().encodeMessage([paths]),
    );
    addTearDown(() async {
      messenger.setMockMessageHandler(picker, null);
      await fixtures.delete(recursive: true);
      await server.close(force: true);
      ledger.dispose();
      await store.db.close();
      await deleteDatabase(p.join(await getDatabasesPath(), filename));
    });
    await t.pumpWidget(
      ChangeNotifierProvider.value(
        value: ledger,
        child: MaterialApp(
          builder: (c, child) => MediaQuery(
            data: MediaQuery.of(c).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: const Landing(),
        ),
      ),
    );
    await t.pumpAndSettle();
    Future<void> until(bool Function() predicate) async {
      for (var i = 0; i < 140 && !predicate(); i++) {
        await t.pump(const Duration(milliseconds: 60));
      }
      expect(
        predicate(),
        isTrue,
        reason: t
            .widgetList<Text>(find.byType(Text))
            .map((w) => w.data)
            .join(' '),
      );
      await t.pumpAndSettle();
    }

    Future<void> tap(Finder finder) async {
      await until(() => finder.evaluate().isNotEmpty);
      final target = finder.last;
      await t.ensureVisible(target);
      await t.tap(target);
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

    Future<void> press(String label) => tap(find.text(label));
    final sheet = find.byType(MealDetailSheet);
    Future<void> append() => press('追加食物');
    await openLunch();
    expect(sheet, findsOneWidget);
    await append();
    await t.enterText(find.byType(TextField).hitTestable(), '水煮蛋');
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    await tap(find.byTooltip('增加水煮蛋'));
    await press('直接入账');
    await until(
      () =>
          ledger.forMeal('午餐').length == 2 &&
          find.byType(BottomSheet).evaluate().length == 1,
    );
    final base = ledger.eaten;
    await append();
    await press('AI 识别');
    await press('从相册选择');
    await until(() => find.byTooltip('删除第2张图片').evaluate().isNotEmpty);
    final note = find.byType(TextField).hitTestable().last;
    await t.enterText(note, '图1餐前、图2剩余');
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    await press('开始 AI 分析');
    await until(() => ledger.pendingDraft != null);
    await ledger.draftSaved;
    final original = ledger.pendingDraft!.imagePaths;
    expect(messages.single.map((b) => b['type']), [
      'text',
      'image_url',
      'image_url',
    ]);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await press('继续');
    expect(find.byTooltip('删除第2张图片'), findsOneWidget);
    expect((await DraftStorage.load())[1]!.imagePaths, original);
    for (final path in original) {
      expect(await File(path).exists(), isTrue);
    }
    await press('确认入账');
    await until(
      () =>
          ledger.eaten == base + 100 &&
          find.byType(BottomSheet).evaluate().isEmpty,
    );
    await openLunch();
    await append();
    await press('历史同款');
    await press('复用');
    await until(
      () =>
          ledger.eaten == base + 340 &&
          find.byType(BottomSheet).evaluate().length == 1,
    );
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await openLunch();
    expect(sheet, findsOneWidget);
    for (final name in ['豆腐', '米饭 半碗', '青菜', '鸡肉饭', '已扣除没吃完的部分']) {
      expect(
        find.descendant(of: sheet, matching: find.text(name)),
        findsOneWidget,
      );
    }
    await press('米饭 半碗');
    await t.enterText(find.byType(TextFormField).first, '米饭 60 克');
    await t.enterText(find.byType(TextFormField).last, '70');
    await press('保存');
    await until(() => ledger.eaten == base + 310);
    Future<void> removeFirst() async {
      await tap(
        find.descendant(of: sheet, matching: find.byTooltip('删除')).first,
      );
      await press('删除');
    }

    await removeFirst();
    await until(() => ledger.eaten == base + 230);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    final names = ledger.forMeal('午餐').map((r) => r['name']).join('、');
    await showMeals();
    expect(find.text(names), findsOneWidget);
    expect(find.text('${base + 230}'), findsWidgets);
    await tap(find.byTooltip('历史日历'));
    await press(ledger.date);
    expect(find.text('${base + 230} kcal'), findsOneWidget);
    expect(find.text('已扣除没吃完的部分'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await openLunch();
    for (var remaining = 3; remaining >= 0; remaining--) {
      await removeFirst();
      await until(() => ledger.forMeal('午餐').length == remaining);
    }
    await until(() => sheet.evaluate().isEmpty);
    await showMeals();
    expect(find.text('+ 记录午餐'), findsOneWidget);
    expect(ledger.eaten, 0);
    await until(() => !ledger.adviceBusy);
  });
}
