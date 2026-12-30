import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as path;
import 'package:provider/provider.dart';
import 'package:sqflite/sqflite.dart';

import 'package:pure_deficit/ai.dart';
import 'package:pure_deficit/ai_draft.dart';
import 'package:pure_deficit/daily_advice.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/domain.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:pure_deficit/main.dart';
import 'package:pure_deficit/profiles.dart';

// Distinct mock replies let us check cache order without introducing
// numbers, which are intentionally excluded from AI advice.
String _tag(int index) => String.fromCharCode(64 + index);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('保存角色计划后仅回首页刷新一次，旧快照不可覆盖新计划', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    final filename = 'qa-plan-${DateTime.now().microsecondsSinceEpoch}.db';
    final store = await LocalDb.open(filename: filename);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final today = logicalDate();
    var now = DateTime.parse('${today}T12:00:00');
    final otherDay = dayKey(now.subtract(const Duration(days: 1)));
    final ledger = Ledger(store, now: () => now);
    final snapshots = <RowData>[];
    Completer<void>? holdNext;
    final oldResponse = Completer<void>();
    addTearDown(() async {
      if (!oldResponse.isCompleted) oldResponse.complete();
      ledger.dispose();
      await server.close(force: true);
      await store.db.close();
      await deleteDatabase(path.join(await getDatabasesPath(), filename));
    });
    server.listen((req) async {
      final envelope = jsonDecode(await utf8.decoder.bind(req).join());
      final user = jsonDecode(envelope['messages'][1]['content'] as String);
      snapshots.add(Map<String, Object?>.from(user['状态快照'] as Map));
      final sequence = snapshots.length;
      final hold = holdNext;
      holdNext = null;
      if (hold != null) await hold.future;
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode({
          'choices': [
            {
              'message': {
                'content': jsonEncode({'advice': '计划建议 ${_tag(sequence)}'}),
              },
            },
          ],
          'usage': {
            'prompt_tokens': 7,
            'completion_tokens': 3,
            'total_tokens': 10,
          },
        }),
      );
      await req.response.close();
    });
    await store.apis.save(
      name: '回环',
      baseUrl: 'http://127.0.0.1:${server.port}/v1',
      modelName: 'test-model',
      key: 'test-only',
    );
    final plan = <String, Object?>{
      'id': 1,
      'name': '测试角色',
      'sex': '女',
      'age': 30,
      'height': 165.0,
      'start': 70.0,
      'target': 60.0,
      'days': 180,
      'activity': 1.2,
      'diet': '原习惯',
      'limits': '',
      'began': otherDay,
    };
    await store.db.insert('profiles', plan);
    await store.db.insert('profiles', {...plan, 'id': 2, 'name': '其他角色'});
    final signature = adviceDataSignature([], Plan(plan), 70);
    final oldCache = jsonEncode({
      'calm': CachedAdvice('旧舒缓建议', signature, 'noon').toJson(),
      'light': CachedAdvice('旧日常建议', signature, 'noon').toJson(),
      'fire': CachedAdvice('旧训练建议', signature, 'noon').toJson(),
    });
    final oldTime = now
        .subtract(const Duration(minutes: 1))
        .millisecondsSinceEpoch;
    final originalDay = <String, Object?>{
      'profile_id': 1,
      'logical_date': today,
      'style': 'fire',
      'budget': Plan(plan).budget(70),
      'base': Plan(plan).base(70).round(),
      'adviceByStyleJson': oldCache,
      'lastAutoRefreshAt': oldTime,
      'lastAdviceDataSignature': adviceDataSignature([], Plan(plan), 70),
    };
    await store.db.insert('days', originalDay);
    await store.db.insert('days', {...originalDay, 'logical_date': otherDay});
    await store.db.insert('days', {...originalDay, 'profile_id': 2});
    await ledger.reload();
    await t.pumpWidget(
      ChangeNotifierProvider<Ledger>.value(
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
    expect(ledger.visibleAdvice, '旧训练建议');

    Future<RowData> day({int owner = 1, String? date}) async =>
        (await store.db.query(
          'days',
          where: 'profile_id=? AND logical_date=?',
          whereArgs: [owner, date ?? today],
        )).single;
    Future<void> count(int expected) async {
      final rows = await store.db.query('api_usage_logs');
      expect(snapshots, hasLength(expected), reason: '回环实际调用');
      expect(rows, hasLength(expected), reason: '持久化用量');
      expect(
        rows.every(
          (r) =>
              r['request_type'] == 'refresh_advice' &&
              r['is_success'] == 1 &&
              r['total_tokens'] == 10,
        ),
        isTrue,
      );
    }

    Future<void> until(bool Function() ready, String reason) async {
      for (var i = 0; !ready() && i < 150; i++) {
        await t.pump(const Duration(milliseconds: 40));
      }
      expect(ready(), isTrue, reason: reason);
    }

    Future<void> openSettings() async {
      await t.tap(find.byTooltip('设置'));
      await t.pump(const Duration(milliseconds: 350));
      final tile = find.widgetWithText(ListTile, '切换、创建或编辑角色');
      await until(
        () =>
            tile.hitTestable().evaluate().isNotEmpty &&
            t.widget<ListTile>(tile).onTap != null,
        '已进入设置',
      );
    }

    Future<void> openList() async {
      await t.tap(find.text('切换、创建或编辑角色'));
      await t.pumpAndSettle();
      expect(find.text('角色管理'), findsOneWidget);
    }

    Future<void> openForm() async {
      final item = find.widgetWithText(ListTile, ledger.profile!.name);
      await t.tap(find.descendant(of: item, matching: find.byTooltip('编辑角色')));
      await t.pumpAndSettle();
      expect(find.byType(ProfileForm), findsOneWidget);
    }

    Finder formScroll() => find
        .descendant(
          of: find.byType(ProfileForm),
          matching: find.byType(Scrollable),
        )
        .first;
    Future<void> setField(String label, String value) async {
      final field = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == label,
      );
      await t.scrollUntilVisible(field, 220, scrollable: formScroll());
      await t.enterText(field, value);
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pump();
    }

    Future<void> save() async {
      final button = find.widgetWithText(FilledButton, '保存角色');
      await t.scrollUntilVisible(button, 220, scrollable: formScroll());
      await t.tap(button);
      await until(
        () => find.text('角色管理').hitTestable().evaluate().isNotEmpty,
        '保存后回到角色列表',
      );
      await t.pumpAndSettle();
    }

    Future<void> backToHome() async {
      await t.pageBack(); // Profile list -> settings
      await t.pumpAndSettle();
      await t.pageBack(); // Settings -> home
      await t.pump(const Duration(milliseconds: 350));
      await until(
        () => find.byTooltip('设置').hitTestable().evaluate().isNotEmpty,
        '回到首页',
      );
    }

    Future<void> expectFresh(int sequence) async {
      final message = '计划建议 ${_tag(sequence)}';
      await until(
        () => ledger.visibleAdvice == message && !ledger.adviceBusy,
        '首页展示最新计划建议',
      );
      await t.pump();
      expect(find.text(message), findsOneWidget);
      final state = await day();
      expect(jsonDecode(state['adviceByStyleJson'] as String), {
        'fire': CachedAdvice(
          message,
          adviceDataSignature(ledger.entries, ledger.profile!, ledger.kg),
          'noon',
        ).toJson(),
      });
      await count(sequence);
    }

    // Two edits while settings is open must only spend tokens on the final plan.
    await openSettings();
    await openList();
    await openForm();
    await setField('目标体重', '61');
    await save();
    expect(jsonDecode((await day())['adviceByStyleJson'] as String), isEmpty);
    await count(0);
    await openForm();
    await setField('饮食习惯 / 忌口（选填）', '新忌口');
    await save();
    await count(0);
    expect((await day(owner: 2))['adviceByStyleJson'], oldCache);
    expect((await day(date: otherDay))['adviceByStyleJson'], oldCache);
    await backToHome();
    await expectFresh(1);
    expect(snapshots.single['target'], 61);
    expect(snapshots.single['diet'], '新忌口');
    expect(snapshots.single['今日基础摄入预算（千卡）'], ledger.budget);

    final refreshedDay = await day();
    await openSettings();
    await openList();
    await openForm();
    await setField('姓名', '改名后');
    await save();
    await backToHome();
    expect(ledger.profile!.name, '改名后');
    await openSettings();
    await openList();
    await openForm();
    await setField('目标体重', '59');
    await t.pageBack(); // Discard the edited form.
    await t.pumpAndSettle();
    await backToHome();
    expect(ledger.profile!.target, 61);
    for (var i = 0; i < 2; i++) {
      await openSettings();
      await openList();
      await backToHome();
    }
    expect(await day(), refreshedDay);
    await count(1);

    // A response started for the previous plan must never re-populate its cache.
    now = now.add(const Duration(seconds: 5));
    const oldEstimate = Estimate(
      [
        {'name': '鸡蛋', 'kcal': 70},
      ],
      '早餐',
      '',
      false,
      '推荐',
      '',
      '旧草稿建议',
    );
    final oldDraft = PendingAiDraft(
      owner: 1,
      createdAt: now,
      mode: 'log',
      noteText: '鸡蛋',
      selectedMealType: '早餐',
      adviceContext: ledger.draftAdviceContext,
      result: oldEstimate,
      items: oldEstimate.items,
    );
    holdNext = oldResponse;
    final slow = ledger.refreshAdviceManually();
    await until(() => snapshots.length == 2, '旧计划请求已送达');
    await openSettings();
    await openList();
    await openForm();
    await setField('身体限制（选填）', '膝盖不适');
    await save();
    expect(jsonDecode((await day())['adviceByStyleJson'] as String), isEmpty);
    expect(snapshots, hasLength(2));
    await backToHome();
    await until(
      () => snapshots.length == 3 && ledger.visibleAdvice == '计划建议 C',
      '旧请求仍在等待时，新计划已完成刷新',
    );
    oldResponse.complete();
    await slow;
    await expectFresh(3);
    expect(snapshots.last['limits'], '膝盖不适');
    final restoredDraft = PendingAiDraft.decode(jsonEncode(oldDraft.toJson()));
    await ledger.confirmDraft(restoredDraft);
    expect(ledger.eaten, 70);
    await expectFresh(4);
    expect((await day(owner: 2))['adviceByStyleJson'], oldCache);
    expect((await day(date: otherDay))['adviceByStyleJson'], oldCache);
  });
}
