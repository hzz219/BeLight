import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:pure_deficit/ai_draft.dart';
import 'package:pure_deficit/daily_advice.dart';
import 'package:pure_deficit/database.dart';
import 'package:pure_deficit/domain.dart';
import 'package:pure_deficit/ledger.dart';
import 'package:pure_deficit/main.dart';

// Distinct mock replies let us check cache order without introducing
// numbers, which are intentionally excluded from AI advice.
String _tag(int index) => String.fromCharCode(64 + index);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('页面返回、防抖、手动节流与草稿的实际 HTTP 和 SQLite 请求计数', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    final filename = 'qa-advice-${DateTime.now().microsecondsSinceEpoch}.db';
    final store = await LocalDb.open(filename: filename);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final received = <String>[];
    final console = <String>[];
    final originalPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      if (message != null && message.startsWith('AI ')) console.add(message);
      originalPrint(message, wrapWidth: wrapWidth);
    };
    addTearDown(() => debugPrint = originalPrint);
    var serial = 0;
    Completer<void>? slowReply, receivedSlowRequest;
    server.listen((request) async {
      final body = jsonDecode(await utf8.decoder.bind(request).join());
      final instruction = body['messages'][0]['content'] as String;
      final mode = instruction.contains('模式 refresh_advice')
          ? 'refresh_advice'
          : 'log';
      received.add(mode);
      final sequence = ++serial;
      if (mode == 'refresh_advice' && slowReply != null) {
        receivedSlowRequest!.complete();
        await slowReply.future;
      }
      final reply = mode == 'refresh_advice'
          ? {'advice': '风格建议 ${_tag(sequence)}'}
          : {
              'next_meal_advice': '记账建议 ${_tag(sequence)}',
              'items': [
                {'name': '鸡蛋', 'kcal': 70},
              ],
              'category': '早餐',
            };
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'choices': [
            {
              'message': {'content': jsonEncode(reply)},
            },
          ],
          'usage': {
            'prompt_tokens': 10,
            'completion_tokens': 5,
            'total_tokens': 15,
          },
        }),
      );
      await request.response.close();
    });
    var now = DateTime(2026, 12, 1, 9);
    final l = Ledger(store, now: () => now);
    addTearDown(() async {
      l.dispose();
      await server.close(force: true);
      await store.db.close();
      await deleteDatabase(p.join(await getDatabasesPath(), filename));
    });
    await store.apis.save(
      name: '回环',
      baseUrl: 'http://127.0.0.1:${server.port}/v1',
      modelName: 'local',
      key: 'test-only',
    );
    for (final id in [1, 2]) {
      await store.db.insert('profiles', {
        'id': id,
        'name': '角色$id',
        'sex': '女',
        'age': 30,
        'height': 165.0,
        'start': 70.0,
        'target': 60.0,
        'activity': 1.2,
        'diet': '',
        'limits': '',
        'began': logicalDate(now),
      });
    }
    Future<void> counts(int refresh, {int log = 0}) async {
      final rows = await store.db.query('api_usage_logs');
      for (final (type, expected) in [
        ('refresh_advice', refresh),
        ('log', log),
      ]) {
        expect(received.where((s) => s == type), hasLength(expected));
        expect(
          console.where((s) => s.startsWith('AI $type ·')),
          hasLength(expected),
        );
        expect(
          rows.where((r) => r['request_type'] == type),
          hasLength(expected),
        );
      }
      expect(rows.every((r) => r['is_success'] == 1), isTrue);
    }

    await l.reload();
    await l.checkDate();
    expect(l.visibleAdvice, '风格建议 A');
    await counts(1);
    await t.pumpWidget(
      ChangeNotifierProvider<Ledger>.value(
        value: l,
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
    for (final tooltip in ['设置', '历史日历']) {
      await t.tap(find.byTooltip(tooltip));
      await t.pumpAndSettle();
      expect(find.text(tooltip), findsOneWidget);
      await t.pageBack();
      await t.pumpAndSettle();
    }
    await counts(1);
    Future<void> settled() async {
      for (var i = 0; l.adviceBusy && i < 200; i++) {
        await t.pump(const Duration(milliseconds: 30));
      }
      expect(l.adviceBusy, isFalse);
    }

    await l.steps.correct(10000, l.steps.binding, now);
    await l.steps.correct(5000, l.steps.binding, now);
    await l.steps.correct(0, l.steps.binding, now);
    await counts(1);
    await l.steps.correct(10000, l.steps.binding, now);
    await t.pump(const Duration(seconds: 2));
    await counts(1);
    await l.checkDate();
    await settled();
    expect(l.visibleAdvice, '风格建议 B');
    await l.steps.correct(0, l.steps.binding, now);
    expect(l.visibleAdvice, '风格建议 A');
    await l.add(
      [
        {'name': '米饭', 'kcal': 100},
      ],
      '午餐',
      '',
      false,
    );
    await settled();
    await l.checkDate();
    await counts(3);
    final refreshButton = find.byTooltip('刷新建议');
    await t.ensureVisible(refreshButton);
    await t.tap(refreshButton);
    for (var i = 0; l.adviceBusy && i < 100; ++i) {
      await t.pump(const Duration(milliseconds: 30));
    }
    now = now.add(const Duration(milliseconds: 2999));
    await l.refreshAdviceManually();
    await counts(4);
    now = now.add(const Duration(milliseconds: 1));
    await l.refreshAdviceManually();
    await counts(5);

    Future<void> book(Uint8List? photo) async {
      final file = photo == null ? null : await DraftStorage.imageFile(photo);
      final estimate = await l.estimate('log', '一个鸡蛋', [
        if (file != null) file.path,
      ]);
      if (file != null) await DraftStorage.release(file.path);
      final draft = PendingAiDraft(
        owner: 1,
        createdAt: now,
        mode: 'log',
        noteText: '一个鸡蛋',
        selectedMealType: '早餐',
        adviceContext: l.draftAdviceContext,
        result: estimate,
        items: estimate.items,
      );
      await l.confirmDraft(draft);
      // Retrying the same confirmation is idempotent.
      await l.confirmDraft(draft);
      expect(l.visibleAdvice, estimate.advice);
    }

    await book(null);
    await counts(5, log: 1);
    now = now.add(const Duration(seconds: 3));
    slowReply = Completer<void>();
    receivedSlowRequest = Completer<void>();
    final refreshing = l.refreshAdviceManually();
    await receivedSlowRequest.future.timeout(const Duration(seconds: 8));
    await book(Uint8List.fromList([0xff, 0xd8, 0xff, 0xd9]));
    final latest = l.visibleAdvice;
    slowReply.complete();
    await refreshing;
    slowReply = null;
    expect(l.visibleAdvice, latest);
    final day = (await store.db.query('days', where: 'profile_id=1')).single;
    final saved = DailyAdvice.fromRow(day);
    expect(
      saved.textFor(
        l.style,
        adviceDataSignature(l.entries, l.profile!, l.kg),
        getTimeSlot(now),
      ),
      latest,
    );
    await l.checkDate();
    await counts(6, log: 2);
    final restarted = Ledger(store, now: () => now);
    await restarted.reload();
    expect(restarted.visibleAdvice, latest);
    await restarted.checkDate();
    restarted.dispose();
    await counts(6, log: 2);
    await l.select(2);
    for (var i = 0; i < 100 && l.adviceBusy; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(l.visibleAdvice, isNotEmpty);
    await l.select(2);
    await l.select(1);
    expect(l.visibleAdvice, latest);
    await counts(7, log: 2);

    now = DateTime(2026, 12, 2, 3, 59);
    await l.refreshAdviceManually();
    now = now.add(const Duration(minutes: 1));
    await l.checkDate();
    expect(l.visibleAdvice, isNotEmpty);
    await counts(9, log: 2);
    now = now.add(const Duration(minutes: 19));
    await l.checkDate();
    expect(l.visibleAdvice, isNotEmpty);
    await counts(9, log: 2);
    debugPrint = originalPrint;
  });
}
