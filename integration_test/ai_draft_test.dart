import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart' as p;
import 'package:pure_deficit/ai.dart';
import 'package:pure_deficit/ai_draft.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/domain.dart';
import 'package:pure_deficit/entry_sheet.dart';
import 'package:pure_deficit/ledger.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('锁定餐次、误触保护、咨询图片跨会话恢复与原子入账', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    final filename = 'qa-draft-${DateTime.now().microsecondsSinceEpoch}.db';
    await t.pumpWidget(const MaterialApp(home: SizedBox()));
    final store = await LocalDb.open(
      filename: filename,
    ).timeout(const Duration(seconds: 45));
    final owner = DateTime.now().millisecondsSinceEpoch;
    await store.db.insert('profiles', {
      'id': owner,
      'name': '草稿测试',
      'sex': '女',
      'age': 30,
      'height': 165.0,
      'start': 70.0,
      'target': 60.0,
      'activity': 1.2,
      'diet': '',
      'limits': '',
      'began': logicalDate(),
    });
    // Exercise the same destination-bound request used by the actual sheet.
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final first = Completer<void>();
    var requests = 0;
    server.listen((request) async {
      await request.drain<void>();
      if (++requests == 1) await first.future;
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'choices': [
            {
              'message': {
                'content': jsonEncode({
                  'items': [
                    {'name': '牛肉面', 'kcal': 450},
                  ],
                  'category': '晚餐',
                  'comment': '蛋白充足',
                  'rating': '推荐',
                  'reason': '份量适中',
                  'advice': '下一餐搭配蔬菜',
                  'next_meal_advice': '下一餐搭配蔬菜',
                  'shared_table': false,
                }),
              },
            },
          ],
        }),
      );
      await request.response.close();
    });
    addTearDown(() async {
      if (!first.isCompleted) first.complete();
      await server.close(force: true);
    });
    await store.apis.save(
      name: '本地测试',
      baseUrl: 'http://127.0.0.1:${server.port}/v1',
      modelName: 'fixture',
      key: 'local-test',
    );
    Ledger createLedger() =>
        Ledger(store, requestAdvice: (_, _) async => '本地建议');
    final ledger = createLedger();
    await ledger.reload();
    Ledger? restarted;
    addTearDown(() async {
      final draft = (await DraftStorage.load())[owner];
      await DraftStorage.write(owner, null);
      await Future.wait(
        (draft?.imagePaths ?? <String>[]).map(DraftStorage.release),
      );
      ledger.dispose();
      restarted?.dispose();
      await store.db.close();
      await deleteDatabase(p.join(await getDatabasesPath(), filename));
    });

    Future<void> mount(Ledger l, {List<XFile> photos = const []}) async {
      await t.pumpWidget(
        ChangeNotifierProvider<Ledger>.value(
          value: l,
          child: MaterialApp(
            theme: l.style.theme,
            home: Scaffold(
              body: Builder(
                builder: (c) => Column(
                  children: [
                    TextButton(
                      onPressed: () => openComposer(c, category: '午餐'),
                      child: const Text('午餐卡片'),
                    ),
                    TextButton(
                      onPressed: () =>
                          openComposer(c, consult: true, recovered: photos),
                      child: const Text('咨询照片'),
                    ),
                    TextButton(
                      onPressed: () =>
                          openComposer(c, restore: l.pendingDraft!),
                      child: const Text('继续'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
    }

    Future<void> tap(String label) async {
      final f = find.text(label).last;
      await t.ensureVisible(f);
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await mount(ledger);
    await tap('午餐卡片');
    expect(find.text('快捷点选'), findsOneWidget);
    await tap('AI 识别');
    expect(find.text('拍照').hitTestable(), findsOneWidget);
    expect(find.text('从相册选择').hitTestable(), findsOneWidget);
    await t.enterText(find.byType(TextField).hitTestable().last, '一碗牛肉面');
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 150 && !done(); i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(
        done(),
        isTrue,
        reason: t
            .widgetList<Text>(find.byType(Text))
            .map((w) => w.data)
            .join(' '),
      );
    }

    await t.tap(find.text('开始 AI 分析'));
    await until(() => requests == 1);
    expect(find.textContaining('正在分析，可退出'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    first.complete();
    await until(() => find.byType(BottomSheet).evaluate().isEmpty);
    expect(ledger.pendingDraft, isNull);
    expect(ledger.eaten, 0);
    await tap('午餐卡片');
    await tap('AI 识别');
    await tap('继续上次暂留的输入');
    expect(find.text('一碗牛肉面'), findsOneWidget);
    await tap('开始 AI 分析');
    await until(() => ledger.pendingDraft != null);
    await t.pumpAndSettle();
    // Native commits can complete between frames.
    await ledger.draftSaved;
    expect(ledger.pendingDraft!.selectedMealType, '午餐');
    await tap('450 kcal ✎');
    await t.enterText(find.byType(TextFormField).last, '321');
    await tap('保存');
    expect(find.widgetWithText(ChoiceChip, '早餐'), findsNothing);
    await t.tapAt(const Offset(4, 4));
    await t.pumpAndSettle();
    expect(find.text('已自动暂存为草稿，随时可继续'), findsOneWidget);
    expect(ledger.pendingDraft!.totalKcal, 321);
    await tap('继续');
    expect(find.text('合计 321 kcal'), findsOneWidget);
    expect(ledger.pendingDraft!.selectedMealType, '午餐');
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await tap('继续');
    final draft = ledger.pendingDraft!;
    await tap('确认入账');
    expect(ledger.eaten, 321);
    expect(ledger.forMeal('午餐').length, 1);
    expect(ledger.pendingDraft, isNull);
    expect((await DraftStorage.load())[owner], isNull);
    await ledger.confirmDraft(
      draft,
    ); // Retry after a prefs write or process interruption.
    expect(ledger.eaten, 321);
    expect(requests, 2);

    final dir = await DraftStorage.directory();
    final pickerFile = File(p.join(dir.path, 'qa-picker-$owner.png'));
    await pickerFile.writeAsBytes(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAGAAAABICAIAAACGBWc0AAAAqElEQVR4nO3QMQHAIADAMJhoBGAIi1MANZC8/TrX2YO779EwqBkUDAoGBYOCQcGgYFAwKBgUDAoGBYOCQcGgYFAwKBgUDAoGBYOCQcGgYFAwKBgUDAoGBYOCQcGgYFAwKBgUDAoGBYOCQcGgYFAwKBgUDAoGBYOCQcGgYFAwKBgUDAoGBYOCQcGgYFAwKBgUDAoGBYOCQcGgYFAwKBgUDAoGBYOCQePtB4FZAjdJvSgdAAAAAElFTkSuQmCC',
      ),
    );
    final jpeg = await PhotoService.compress(XFile(pickerFile.path));
    await mount(
      ledger,
      photos: [XFile(pickerFile.path), XFile(pickerFile.path)],
    );
    await tap('咨询照片');
    for (
      var i = 0;
      i < 120 && find.byTooltip('删除第2张图片').evaluate().isEmpty;
      i++
    ) {
      await t.pump(const Duration(milliseconds: 60));
    }
    await t.pumpAndSettle();
    expect(find.byTooltip('删除第2张图片'), findsOneWidget);
    await t.enterText(find.byType(TextField), '只吃了一半');
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    await tap('开始 AI 分析');
    await until(() => ledger.pendingDraft != null);
    await ledger.draftSaved;
    await pickerFile.delete();
    final paths = ledger.pendingDraft!.imagePaths;
    expect(paths.toSet(), hasLength(2));
    for (final path in paths) {
      expect(await File(path).readAsBytes(), jpeg);
    }
    final old = ledger.pendingDraft!.toJson()
      ..remove('imagePaths')
      ..['imagePath'] = paths.first;
    expect(PendingAiDraft.decode(jsonEncode(old)).imagePaths, [paths.first]);
    await t.dragFrom(
      t.getRect(find.byType(BottomSheet)).topCenter + const Offset(0, 15),
      const Offset(0, 650),
    );
    await t.pumpAndSettle();
    expect(find.byType(EntrySheet), findsNothing);
    final next = createLedger();
    restarted = next;
    await next.restoreDrafts();
    await next.reload();
    await mount(next);
    await tap('继续');
    expect(next.pendingDraft!.noteText, '只吃了一半');
    expect(next.pendingDraft!.imagePaths, paths);
    expect(find.byType(Image), findsNWidgets(2));
    expect(find.textContaining('份量适中'), findsOneWidget);
    expect(requests, 3);
    await tap('还是决定吃 / 做了 → 转为记录');
    expect(next.pendingDraft!.mode, 'log');
    await tap('确认入账');
    expect(requests, 3);
    expect(next.eaten, 771);
    for (final path in paths) {
      expect(await File(path).exists(), false);
    }
    expect((await DraftStorage.load())[owner], isNull);
  });
}
