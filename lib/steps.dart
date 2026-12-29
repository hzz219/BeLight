import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:sqflite/sqflite.dart';

import 'database.dart';
import 'domain.dart';

enum StepSource { health, sensor }

final _stepFormat = NumberFormat.decimalPattern('en_US');
String formatSteps(int value) => _stepFormat.format(value);

int includedSteps(Plan p) => switch (number(p.row, 'activity')) {
  1.5 => 7500,
  1.35 => 5000,
  _ => 3000,
};

// Credit only extra level walking, excluding resting energy. See README.
int walkingCredit(Plan p, double kg, int count) {
  final extra = math.max(0, count - includedSteps(p));
  return (extra * number(p.row, 'height') * .40 / 100000 * kg * .5)
      .round()
      .clamp(0, 450);
}

int netWalking(int credit, Iterable<RowData> exercise) {
  final overlap = exercise.where((row) {
    final name = row['name'] as String;
    return RegExp(
          '步|走|跑|徒步|登山|爬楼|walk|run|jog',
          caseSensitive: false,
        ).hasMatch(name) ||
        !RegExp(
          '骑行|骑车|单车|自行车|游泳|力量|举铁|卧推|哑铃|瑜伽|划船|引体向上|俯卧撑|cycling|swim|strength',
          caseSensitive: false,
        ).hasMatch(name);
  });
  return math.max(0, credit - sumCalories(overlap));
}

DateTime stepStart(DateTime now) =>
    DateTime.parse('${logicalDate(now)}T04:00:00');

typedef StepRead =
    Future<RowData> Function(
      StepSource source,
      bool ask,
      DateTime start,
      DateTime end,
    );
Future<RowData> readAndroidSteps(
  StepSource source,
  bool ask,
  DateTime start,
  DateTime end,
) async => (await const MethodChannel('pure_deficit/steps')
    .invokeMapMethod<String, Object?>('read', {
      'sensor': source == StepSource.sensor,
      'ask': ask,
      'start': start.millisecondsSinceEpoch,
      'end': end.millisecondsSinceEpoch,
    }))!;

class StepSync {
  StepSync(this.store, this.now, this.read, this.changed, this.credit);
  final LocalDb store;
  final DateTime Function() now;
  final StepRead read;
  final void Function() changed;
  final int Function(int) credit;
  Map<String, Object> snapshot(int value, DateTime stamp) => {
    'count': value,
    'source': source!.name,
    'time': stamp.millisecondsSinceEpoch,
    'credit': credit(value),
  };
  Future<void> updateCredit() async {
    if (count == null || time == null) return;
    await store.db.update(
      'prefs',
      {'value': jsonEncode(snapshot(count!, time!))},
      where: 'key=?',
      whereArgs: [key],
    );
  }

  int _generation = 0;
  int? _owner;
  String _day = '';
  StepSource? source;
  String status = 'off';
  int? count;
  DateTime? time;
  bool _prompting = false;
  bool get busy => status == 'loading';
  String get key => 'walk:$_owner:$_day';
  bool get connected => status == 'ok' || status == 'baseline';
  bool get needsPermission => status == 'denied' || status == 'cancelled';
  String summary(Plan plan, int added) {
    final stamp = time == null
        ? ''
        : ' · ${time!.hour.toString().padLeft(2, '0')}:${time!.minute.toString().padLeft(2, '0')}';
    if (status == 'ok' && count != null) {
      final period = source == StepSource.sensor ? '今日部分' : '今日';
      final effect = switch (added) {
        > 0 => '已计入 +$added kcal',
        _ when count! == 0 => '暂无额外消耗',
        _ when count! <= includedSteps(plan) => '已含在日常活动中',
        _ when credit(count!) == 0 => '额外消耗不足 1 kcal',
        _ => '与手记运动重叠，不再加算',
      };
      // Keep the time and its label together on narrow screens.
      return '$period ${formatSteps(count!)} 步 · $effect$stamp\u00a0同步';
    }
    return switch (status) {
      'baseline' => '已建基线，等待下次读数$stamp',
      'unavailable' =>
        source == StepSource.health
            ? 'Health Connect 不可用，可切换手机计步器'
            : '未发现可用计步器',
      'empty' => '暂无读数，请走几步后重试',
      'cancelled' => '授权已取消或被拒绝',
      'denied' => '尚未授权，请授权或检查系统设置',
      'loading' => '正在读取步数…',
      'off' => '已关闭',
      _ => '读取失败，请稍后重试',
    };
  }

  void reset() {
    _generation++;
    count = null;
    time = null;
    _prompting = false;
    source = null;
    status = 'off';
    _owner = null;
  }

  bool bind(int? owner, String day, String? saved) {
    final selected = StepSource.values
        .where((s) => s.name == saved)
        .firstOrNull;
    if (_owner == owner && _day == day && source == selected) return false;
    reset();
    _owner = owner;
    _day = day;
    source = selected;
    return selected != null;
  }

  Future<void> select(StepSource? value) async {
    if (_owner == null) return;
    final token = ++_generation;
    _prompting = false;
    count = null;
    time = null;
    source = value;
    status = value == null ? 'off' : 'loading';
    changed();
    final owner = _owner, dayKey = key;
    await store.db.transaction((tx) async {
      await tx.delete(
        'prefs',
        where: 'key IN (?, ?, ?)',
        whereArgs: ['steps:$owner', 'counter:$owner', dayKey],
      );
      if (value != null) {
        await tx.insert('prefs', {'key': 'steps:$owner', 'value': value.name});
      }
    });
    if (token == _generation && value != null) await refresh(ask: true);
  }

  Future<void> refresh({bool ask = false}) async {
    final selected = source;
    if (selected == null || _prompting || _day != logicalDate(now())) return;
    final token = ++_generation;
    var end = now();
    final start = stepStart(end);
    final offset = end.timeZoneOffset;
    bool current() =>
        token == _generation &&
        logicalDate(now()) == _day &&
        now().timeZoneOffset == offset &&
        stepStart(now()) == start &&
        !now().isBefore(end);
    _prompting = ask;
    status = 'loading';
    changed();
    try {
      var requestPermission = ask;
      var retries = 0;
      RowData response;
      // A resume can overtake a native read. Only the newest request retries.
      do {
        response = await read(selected, requestPermission, start, end);
        if (!current()) return;
        if (response['status'] == 'granted' && requestPermission) {
          requestPermission = false;
        } else if (response['status'] == 'busy' && retries++ < 50) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          if (!current()) return;
        } else {
          break;
        }
        end = now();
      } while (true);
      final sensor = selected == StepSource.sensor;
      final raw = response['count'] as int?;
      var state = response['status'] as String;
      int? next;
      final stamp = sensor ? now() : end;
      final baseKey = 'counter:$_owner';
      await store.db.transaction((tx) async {
        if (!current()) return;
        if (state == 'ok' && raw != null && raw >= 0) {
          if (!sensor) {
            next = raw;
          } else {
            final rows = await tx.query(
              'prefs',
              where: 'key=?',
              whereArgs: [baseKey],
            );
            final old = rows.isEmpty
                ? null
                : jsonDecode(rows.single['value'] as String) as Map;
            final epoch = jsonEncode([
              start.millisecondsSinceEpoch,
              offset.inMinutes,
              response['zone'],
              response['boot'],
            ]);
            final elapsed = response['elapsed'] as int;
            final valid =
                old != null &&
                old['epoch'] == epoch &&
                raw >= old['last'] &&
                elapsed >= old['elapsed'] &&
                stamp.millisecondsSinceEpoch >= old['time'];
            final first = valid ? old['first'] as int : raw;
            if (valid) {
              next = raw - first;
            } else {
              state = 'baseline';
            }
            if (!current()) return;
            await tx.insert('prefs', {
              'key': baseKey,
              'value': jsonEncode({
                'epoch': epoch,
                'first': first,
                'last': raw,
                'elapsed': elapsed,
                'time': stamp.millisecondsSinceEpoch,
              }),
            }, conflictAlgorithm: ConflictAlgorithm.replace);
          }
        } else if (state == 'ok') {
          state = 'empty';
        }
        if (!current()) return;
        if (next == null) {
          await tx.delete('prefs', where: 'key=?', whereArgs: [key]);
        } else {
          await tx.insert('prefs', {
            'key': key,
            'value': jsonEncode(snapshot(next!, stamp)),
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      });
      if (!current()) return;
      status = state;
      count = next;
      time = next != null || state == 'baseline' ? stamp : null;
    } catch (_) {
      if (token == _generation) {
        count = null;
        time = null;
        status = 'failed';
      }
    } finally {
      if (token == _generation) {
        _prompting = false;
        if (status == 'loading') {
          count = null;
          time = null;
          status = 'failed';
        }
        changed();
      }
    }
  }
}
