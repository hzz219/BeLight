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
    expect((jsonDecode(original) as List).take(10), [
      440,
      200,
      2,
      p.budget(weight),
      65.0,
      p.days,
      1.2,
      '无糖',
      '膝伤',
      4,
    ]);
    expect(adviceDataSignature(entries.reversed.toList(), p, weight), original);
    final renamed = [
      {...entries.first, 'name': '米饭'},
      ...entries.skip(1),
    ];
    expect(adviceDataSignature(renamed, p, weight), isNot(original));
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

  test('本地时段边界及跨午夜夜间', () {
    for (final (hour, minute, slot) in [
      (3, 59, 'night'),
      (4, 0, 'morning'),
      (10, 59, 'morning'),
      (11, 0, 'noon'),
      (15, 59, 'noon'),
      (16, 0, 'evening'),
      (20, 59, 'evening'),
      (21, 0, 'night'),
      (0, 0, 'night'),
    ]) {
      final time = DateTime(2026, 12, 2, hour, minute);
      expect(getTimeSlot(time), slot);
      expect(getTimeSlot(time.toUtc()), slot);
    }
  });

  test('独立持久化三种风格；无时段的旧缓存、空白正文及过期缓存均失效', () {
    final old = DailyAdvice.fromRow({'adviceByStyleJson': '{"fire":"旧文案"}'});
    expect(old.textFor(Style.fire, 'data', 'noon'), isEmpty);
    var cache = old;
    for (final style in Style.values) {
      cache = DailyAdvice.fromRow(
        cache.updated(style, CachedAdvice(style.label, 'data', 'noon')),
      );
    }
    for (final style in Style.values) {
      expect(cache.textFor(style, 'data', 'noon'), style.label);
      expect(cache.textFor(style, 'new', 'noon'), isEmpty);
      expect(cache.textFor(style, 'data', 'evening'), isEmpty);
    }
    expect(
      const CachedAdvice('  ', 'data', 'noon').valid('data', 'noon'),
      isFalse,
    );
  });
}
