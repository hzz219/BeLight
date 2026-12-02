import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pure_deficit/daily_advice.dart';
import 'package:pure_deficit/domain.dart';
import 'package:pure_deficit/theme.dart';

Plan plan([RowData changes = const {}]) => Plan({
  'id': 1,
  'name': '角色',
  'sex': '女',
  'age': 30,
  'height': 165.0,
  'start': 75.0,
  'target': 65.0,
  'days': null,
  'activity': 1.2,
  'diet': '  无糖  ',
  'limits': ' 膝伤 ',
  ...changes,
});

void main() {
  const weight = 72.0;
  const entries = [
    {'category': '早餐', 'created': '08:00', 'kcal': 80},
    {'category': '早餐', 'created': '08:00', 'kcal': 60},
    {'category': '午餐', 'created': '12:00', 'kcal': 300},
    {'category': '运动', 'created': '13:00', 'kcal': 200},
  ];

  test('指纹记录实际预算、实际周期及六个计划参数，餐次按同次入账计数', () {
    final p = plan();
    final original = adviceDataSignature(entries, p, weight);
    expect(jsonDecode(original), [
      440,
      200,
      2,
      p.budget(weight),
      65.0,
      p.days,
      1.2,
      '无糖',
      '膝伤',
    ]);
    expect(adviceDataSignature(entries.reversed.toList(), p, weight), original);
    final previous = advicePlanKey(p, weight);
    for (final changes in <RowData>[
      {'target': 64},
      {'days': p.days + 1},
      {'activity': 1.35},
      {'diet': '素食'},
      {'limits': '无法跑步'},
    ]) {
      expect(advicePlanKey(plan(changes), weight), isNot(previous));
      expect(
        adviceDataSignature(entries, plan(changes), weight),
        isNot(original),
      );
    }
    expect(adviceDataSignature(entries, p, weight - 1), isNot(original));
  });

  test('以规范化计划比较前后，忽略等效周期、空白及未改变预算的体重精度', () {
    final p = plan();
    final equivalent = plan({
      'days': p.days,
      'name': '已改名',
      'diet': '无糖',
      'limits': '膝伤',
      'target': 65,
    });
    expect(
      advicePlanKey(equivalent, weight + 0.000001),
      advicePlanKey(p, weight),
    );
    final a = plan({'diet': '米|菜', 'limits': '蛋'});
    final b = plan({'diet': '米', 'limits': '菜|蛋'});
    expect(
      adviceDataSignature(entries, a, weight),
      isNot(adviceDataSignature(entries, b, weight)),
    );
  });

  test('升级保留最后建议对应的三项数值、能识别后续记账，并可重复执行', () {
    final p = plan();
    final data = adviceDataSignature(entries, p, weight);
    expect(upgradeAdviceSignature('440|200|2', p, weight), data);
    final older = upgradeAdviceSignature('140|0|1', p, weight)!;
    expect((jsonDecode(older) as List).take(3), [140, 0, 1]);
    expect(older, isNot(data));
    expect(upgradeAdviceSignature(older, p, weight), older);
    expect(upgradeAdviceSignature(null, p, weight), isNull);
    expect(upgradeAdviceSignature('损坏的指纹', p, weight), '损坏的指纹');
  });

  test('计划变更或手动刷新可处理待更新的计划，成功后恢复常规规则', () {
    final now = DateTime(2026, 12, 1, 20);
    final row = {
      'lastAutoRefreshAt': now.millisecondsSinceEpoch,
      'planAdviceRevision': 2,
      'planAdvicePending': 1,
    };
    final waiting = DailyAdvice.fromRow(row);
    expect(waiting.planRevision, 2);
    expect(waiting.planPending, isTrue);
    for (final trigger in AdviceTrigger.values) {
      expect(
        waiting.allows(trigger, Style.calm, 'new', now),
        trigger == AdviceTrigger.planChange || trigger == AdviceTrigger.manual,
      );
    }
    final saved = DailyAdvice.fromRow({
      ...row,
      ...waiting.updated(Style.calm, '新建议', 'new', now),
    });
    expect(saved.planPending, isFalse);
    expect(saved.planRevision, 2);
    expect(
      saved.allows(AdviceTrigger.planChange, Style.calm, 'new', now),
      isFalse,
    );
    expect(saved.allows(AdviceTrigger.manual, Style.calm, 'new', now), isTrue);
    final legacy = DailyAdvice.fromRow({});
    expect(legacy.planRevision, 0);
    expect(legacy.planPending, isFalse);
  });
}
