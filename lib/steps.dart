import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:sqflite/sqflite.dart';

import 'database.dart';
import 'domain.dart';
import 'theme.dart';
import 'step_notifications.dart';

enum StepSource { health, system, vivo, sensor, notification }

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

bool _mayIncludeSteps(RowData row) {
  final name = row['name'] as String? ?? '';
  return RegExp(
        '步|走|跑|徒步|登山|爬楼|walk|run|jog',
        caseSensitive: false,
      ).hasMatch(name) ||
      !RegExp(
        '骑行|骑车|单车|自行车|游泳|力量|举铁|卧推|哑铃|瑜伽|划船|引体向上|俯卧撑|cycling|swim|strength',
        caseSensitive: false,
      ).hasMatch(name);
}

int netWalking(int credit, Iterable<RowData> exercise) =>
    math.max(0, credit - sumCalories(exercise.where(_mayIncludeSteps)));

// Presentation only. Keep the overlap classification identical to netWalking,
// but use all steps here, including those already covered by the base budget.
Style activityStyle(int? steps, Iterable<RowData> exercise) {
  final overlap = sumCalories(exercise.where(_mayIncludeSteps));
  final other = sumCalories(exercise) - overlap;
  final score = math.max((steps ?? 0) * 3, overlap * 100) + other * 100;
  return score >= 30000
      ? Style.fire
      : score >= 15000
      ? Style.light
      : Style.calm;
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
  DateTime end, {
  bool counterOnly = false,
  int? previous,
}) async => (await const MethodChannel('pure_deficit/steps')
    .invokeMapMethod<String, Object?>('read', {
      'sensor':
          source == StepSource.sensor ||
          source == StepSource.system ||
          source == StepSource.vivo,
      if (source == StepSource.system || source == StepSource.vivo)
        'recordsOnly': true,
      if (source == StepSource.vivo) 'vivo': true,
      'counterOnly': counterOnly,
      if (previous != null) 'previous': previous,
      'ask': ask,
      'start': start.millisecondsSinceEpoch,
      'end': end.millisecondsSinceEpoch,
    }))!;

Future<bool> openStepSettings(String action) async {
  try {
    return await const MethodChannel(
          'pure_deficit/steps',
        ).invokeMethod<bool>('open', {'action': action}) ??
        false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

class StepSync {
  StepSync(this.store, this.now, this.read, this.changed, this.credit);
  final LocalDb store;
  final DateTime Function() now;
  final StepRead read;
  final void Function() changed;
  final int Function(int) credit;
  RowData snapshot(int value, DateTime stamp) => {
    'count': value,
    'source': manual
        ? 'manual'
        : mi
        ? 'mi'
        : source!.name,
    'time': stamp.millisecondsSinceEpoch,
    'credit': credit(value),
    if (!manual && notifications != null) 'package': notifications!.package,
    if (manual && follow) 'anchor': _anchor,
    if (manual && _previous != null) 'previous': _previous,
    if (_paused) 'paused': true,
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

  static const _service = MethodChannel('pure_deficit/continuous');
  String? _token;
  bool starting = false;
  bool get continuous => _token != null && !starting;
  String? serviceNote;

  Future<RowData> _call(String method, String token) async {
    try {
      return await _service.invokeMapMethod<String, Object?>(method, {
            'token': token,
          }) ??
          {};
    } catch (_) {
      return {'status': 'failed'};
    }
  }

  Future<void> _stop(String token, int? owner) async {
    try {
      await _service.invokeMethod<void>('stop', {'token': token});
    } on PlatformException {
      // A destroyed engine may no longer be able to deliver a result.
    } on MissingPluginException {
      // Desktop tests have no Android service.
    }
    await store.db.delete(
      'prefs',
      where: 'key=? AND value=?',
      whereArgs: ['continuous:$owner', token],
    );
  }

  Future<void> stopContinuous() async {
    final token = _token;
    if (token == null) return;
    _generation++;
    _token = null;
    starting = false;
    _prompting = false;
    if (busy) status = count == null ? 'empty' : 'ok';
    serviceNote = null;
    await _stop(token, _owner);
  }

  Future<void> setContinuous(bool enable) async {
    if (source != StepSource.sensor || _owner == null) return;
    if (!enable) {
      final scope = binding;
      await stopContinuous();
      if (scope == binding) changed();
      return;
    }
    if (_token != null || mi || (manual && !follow)) return;
    final owner = _owner;
    final scope = binding;
    final rng = math.Random.secure();
    final token = base64Url.encode(List.generate(24, (_) => rng.nextInt(256)));
    _token = token;
    starting = true;
    serviceNote = null;
    changed();
    bool current() =>
        scope == binding && _token == token && _day == logicalDate(now());
    var running = false;
    try {
      final permission = await _call('prepare', token);
      if (!current()) return;
      var result = permission;
      if (permission['status'] == 'granted') {
        await store.setPref('continuous:$owner', token);
        if (!current()) return;
        result = await _call('start', token);
      }
      if (!current()) return;
      running = result['status'] == 'running';
      if (!running) {
        serviceNote = switch (result['status']) {
          'unavailable' => '该设备不支持连续计步。',
          'denied' => '连续计步需要运动和发送通知权限。请检查应用权限和通知设置。',
          _ => '未能启动，请保持应用在前台后重试。',
        };
      }
    } finally {
      if (!running) await _stop(token, owner);
      if (_token == token) {
        starting = false;
        if (!running) _token = null;
        changed();
        if (running) unawaited(refresh());
      }
    }
  }

  Future<RowData> _continuousRead(String token) async {
    final data = await _call('status', token);
    if (token != _token) return {'status': 'failed'};
    if (data['status'] != 'running') {
      _token = null;
      serviceNote = '连续计步已停止，可重新开启。';
      await _stop(token, _owner);
      return {'status': 'stopped'};
    }
    if (data['day'] != _day || data['raw'] == null) {
      return {'status': 'waiting'};
    }
    return {
      ...data,
      'status': 'ok',
      'count': data['raw'],
      'serviceTotal': data['count'],
    };
  }

  int _generation = 0;
  int? _writing;
  int _binding = 0;
  int get binding => _binding;
  bool manual = false;
  bool mi = false;
  bool follow = false;
  Map? _anchor;
  Map? _previous;
  bool _paused = false;

  // Mark the outgoing role in durable state. A later process restart must
  // still skip the interval during which someone else had this phone.
  Future<void> leaveRole() async {
    final owner = _owner;
    if (notifications != null) unawaited(StepNotifications.cancel());
    final dayKey = key;
    _cancelVivo();
    _poll?.cancel();
    _lastRead = null;
    _binding++;
    _generation++;
    _prompting = false;
    await stopContinuous();
    if (owner != null) {
      await store.db.delete(
        'prefs',
        where: 'key=?',
        whereArgs: ['stepPoll:$owner'],
      );
    }
    if (owner == null || source != StepSource.sensor) return;
    await store.db.transaction((tx) async {
      final rows = await tx.query('prefs', where: 'key=?', whereArgs: [dayKey]);
      if (rows.isEmpty) {
        await tx.delete('prefs', where: 'key=?', whereArgs: ['counter:$owner']);
      } else {
        final row = jsonDecode(rows.single['value'] as String) as Map;
        await tx.update(
          'prefs',
          {
            'value': jsonEncode({...row, 'paused': true}),
          },
          where: 'key=?',
          whereArgs: [dayKey],
        );
      }
    });
  }

  String get day => _day;
  String get manualMode => !follow
      ? '仅覆盖，不自动增加'
      : _anchor == null
      ? '等待手机基准，暂按补录总数'
      : '仅跟进手机新增步数';
  bool get active => manual || source != null;
  bool canEdit(int scope, DateTime opened) {
    final t = now();
    return scope == _binding &&
        _owner != null &&
        logicalDate(t) == _day &&
        dayKey(t) == dayKey(opened) &&
        opened.timeZoneOffset == t.timeZoneOffset &&
        !t.isBefore(opened);
  }

  // A correction replaces the single daily snapshot. Keep the separate
  // counter baseline so undo can resume measuring without adding the two.
  Future<bool> correct(
    int? value,
    int scope,
    DateTime opened, {
    bool track = false,
  }) async {
    if (!canEdit(scope, opened) ||
        (value != null && (value < 0 || value > 200000))) {
      return false;
    }
    if (_token != null && starting) {
      await stopContinuous();
      if (!canEdit(scope, opened)) return false;
    }
    if (notifications != null) unawaited(StepNotifications.cancel());
    final token = ++_generation;
    final stamp = now();
    final dayKey = key;
    final previous = manual
        ? _previous
        : count != null && time != null
        ? snapshot(count!, time!)
        : null;
    final tracking = value != null && track && source == StepSource.sensor;
    _prompting = false;
    bool current() => token == _generation && canEdit(scope, opened);
    _writing = token;
    final saved = await store.db
        .transaction((tx) async {
          if (!current()) return false;
          await tx.delete('prefs', where: 'key=?', whereArgs: [_pollKey]);
          if (value == null) {
            if (source == StepSource.sensor && _paused && previous == null) {
              await tx.delete(
                'prefs',
                where: 'key=?',
                whereArgs: ['counter:$_owner'],
              );
            }
            if (previous != null) {
              if (previous['resume'] != null) {
                await tx.insert('prefs', {
                  'key': 'counter:$_owner',
                  'value': jsonEncode(previous['resume']),
                }, conflictAlgorithm: ConflictAlgorithm.replace);
              }
              await tx.insert('prefs', {
                'key': dayKey,
                'value': jsonEncode({
                  ...previous,
                  if (_paused) 'paused': true,
                  'credit': credit(previous['count'] as int),
                }),
              }, conflictAlgorithm: ConflictAlgorithm.replace);
            } else {
              await tx.delete('prefs', where: 'key=?', whereArgs: [dayKey]);
            }
          } else {
            await tx.insert('prefs', {
              'key': dayKey,
              'value': jsonEncode({
                'count': value,
                'source': 'manual',
                'time': stamp.millisecondsSinceEpoch,
                'credit': credit(value),
                if (tracking) 'anchor': null,
                if (previous != null) 'previous': previous,
                if (_paused) 'paused': true,
              }),
            }, conflictAlgorithm: ConflictAlgorithm.replace);
          }
          return true;
        })
        .whenComplete(() {
          if (_writing == token) _writing = null;
        });
    if (!saved || !current()) return false;
    _cancelVivo();
    _poll?.cancel();
    _lastRead = null;
    _binding++;
    mi = value == null && previous?['source'] == 'mi';
    manual = value != null;
    _previous = manual ? previous : null;
    _anchor = null;
    follow = tracking;
    count = value ?? previous?['count'] as int?;
    time = manual
        ? stamp
        : previous == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(previous['time'] as int);
    status = manual ? 'manual' : 'off';
    changed();
    if ((!manual || tracking) && source != null) unawaited(refresh());
    return true;
  }

  int? _owner;
  String _day = '';
  StepSource? source;
  StepNotifications? notifications;
  bool _foreground = true;
  int _foregroundEpoch = 0;
  bool _pollEnabled = false;
  Timer? _poll;
  static const _interval = Duration(minutes: 1);

  // One outstanding wake-up, tied to the current foreground binding. The
  // ledger owns the 04:00 transition. Never poll yesterday's midnight totals.
  void _schedulePoll() {
    _poll?.cancel();
    final stamp = now();
    if (!_pollEnabled ||
        source == null ||
        needsPermission ||
        (manual && !follow) ||
        _day != logicalDate(stamp) ||
        (stamp.hour < 4 &&
            (source == StepSource.vivo || notifications != null))) {
      return;
    }
    final last = _lastRead;
    final delay = last == null || stamp.isBefore(last)
        ? _interval
        : _interval - stamp.difference(last);
    _poll = Timer(delay.isNegative ? Duration.zero : delay, () {
      if (!_foreground || _day != logicalDate(now())) return;
      if (connecting || starting || _writing == _generation) {
        _poll = Timer(_interval, _schedulePoll);
        return;
      }
      unawaited(refresh(automatic: true));
    });
  }

  void setForeground(bool active) {
    if (_foreground && !active) _foregroundEpoch++;
    _foreground = active;
    _pollEnabled = active;
    if (!active) _poll?.cancel();
    // An explicit permission dialog may itself pause the activity. Invalidate
    // other in-flight reads before they can commit a queued snapshot.
    final reading = _reading == _generation && !_prompting;
    if (!active &&
        _writing != _generation &&
        (notifications != null || reading)) {
      if (reading) {
        _cancelVivo();
        if (showLoading) status = 'empty';
      }
      _generation++;
      _prompting = false;
      if (notifications != null) unawaited(StepNotifications.cancel());
    }
  }

  String status = 'off';
  int? count;
  DateTime? time;
  bool _prompting = false;
  int? _reading;
  DateTime? _lastRead;
  bool get showLoading => status == 'loading';
  bool get busy => _reading == _generation || status == 'loading';
  String get _scope => jsonEncode([
    _day,
    source?.name,
    notifications?.package,
    now().timeZoneOffset.inMinutes,
    follow,
    _token,
  ]);
  String get _pollKey => 'stepPoll:$_owner';

  Future<bool> _revoked() async {
    if (notifications != null) return notifications!.revoked(now());
    if (read != readAndroidSteps) return false;
    try {
      return await const MethodChannel(
            'pure_deficit/steps',
          ).invokeMethod<bool>('access', {
            'sensor':
                source == StepSource.sensor ||
                source == StepSource.system ||
                source == StepSource.vivo,
          }) ==
          false;
    } catch (_) {
      return false;
    }
  }

  String get key => 'walk:$_owner:$_day';
  bool get connected =>
      const {'ok', 'baseline', 'unchanged', 'restarted'}.contains(status);
  bool get needsPermission => status == 'denied' || status == 'cancelled';
  String summary(Plan plan, int added) {
    final stamp = time == null
        ? ''
        : ' · ${time!.hour.toString().padLeft(2, '0')}:${time!.minute.toString().padLeft(2, '0')}';
    if (count != null) {
      final period = manual
          ? '补录'
          : notifications != null
          ? '${notifications!.name} · 通知'
          : mi
          ? '系统计步'
          : source == StepSource.sensor
          ? '基准后'
          : '今日';
      final effect = switch (added) {
        > 0 => '已计入 +$added kcal',
        _ when count! == 0 => '暂无额外消耗',
        _ when count! <= includedSteps(plan) => '已含在日常活动中',
        _ when credit(count!) == 0 => '额外消耗不足 1 kcal',
        _ => '与手记运动重叠，不再加算',
      };
      // Keep the time and its label together on narrow screens.
      final saved = '$period ${formatSteps(count!)} 步 · $effect$stamp';
      if (manual) {
        final detail = follow && status != 'manual' && status != 'ok'
            ? '\n$diagnosis'
            : '';
        return '$saved · $_day · $manualMode$detail';
      }
      if (status == 'ok' && notifications != null) return '$saved 发布';
      if (status == 'ok') return '$saved\u00a0同步';
      return '$saved（上次记录）\n$diagnosis';
    }
    return diagnosis;
  }

  String get diagnosis {
    final stamp = time == null
        ? ''
        : '（${DateFormat('HH:mm', 'en_US').format(time!)}）';
    if (notifications != null && !manual) {
      final message = switch (status) {
        'denied' => '尚未授权。请在系统通知使用权中允许轻缺口。',
        'missing' => '未找到所选运动应用，请更换应用或补录。',
        'unavailable' => '当前系统不支持运动通知读取，可直接补录。',
        'empty' => '没有可确认的步数通知。请在运动应用开启实时步数显示。',
        'stale' => '通知过期或时间异常，等待新的今日步数。',
        'night' => '凌晨仍属上一账本日，04:00 后再读今日通知。',
        _ => null,
      };
      if (message != null) return message;
    }
    if (source == StepSource.vivo) {
      if (status == 'night') return '凌晨仍属上一账本日，04:00 后读取今日步数。';
      if (status == 'unavailable' || status == 'empty') {
        return '未取得手机今日步数。请先打开健康应用确认今日步数，再刷新或换来源。';
      }
    }
    if (source == StepSource.system &&
        (status == 'empty' || status == 'unavailable')) {
      return '未取得手机系统记录。可稍后刷新、换来源或补录。';
    }
    return switch (status) {
      'baseline' => '已建立计步基准$stamp，尚无今日总数。',
      'unchanged' => '旧版计步只记新增，尚无今日总数。',
      'restarted' => '计数中断，已重建基准。保留此前确认的步数。',
      'clock' => '时间或计数异常，已忽略此次读数，请检查系统时间。',
      'waiting' => '连续计步已启动，等待手机返回基准。',
      'stopped' => '连续计步已停止。可重新开启或单次刷新。',
      'miPending' => '系统计步暂未更新，保留上次总数。',
      'install' => '需要安装或更新 Health Connect，也可以直接补录。',
      'update' => '系统健康组件需要更新，请检查系统更新或直接补录。',
      'unavailable' =>
        source == StepSource.health
            ? '系统不支持 Health Connect，可选运动通知或补录'
            : '未发现可用计步器',
      'empty' =>
        source == StepSource.sensor
            ? '未收到计步事件，可拿手机走动时刷新，或用今日截图补录。'
            : '暂无读数。请检查健康应用是否写入步数，手表同步后再刷新。',
      'cancelled' => '授权已取消或被拒绝',
      'denied' => '尚未授权，请授权或检查系统设置',
      'loading' => '正在读取步数…',
      'off' => '已关闭',
      _ => '读取失败，请稍后重试',
    };
  }

  void reset() {
    if (notifications != null) unawaited(StepNotifications.cancel());
    notifications = null;
    _token = null;
    starting = false;
    serviceNote = null;
    _cancelVivo();
    _poll?.cancel();
    _lastRead = null;
    _binding++;
    mi = false;
    follow = false;
    _anchor = null;
    _previous = null;
    _paused = false;
    manual = false;
    _generation++;
    count = null;
    time = null;
    _prompting = false;
    source = null;
    status = 'off';
    _owner = null;
  }

  bool bind(
    int? owner,
    String day,
    String? saved, [
    String? snapshot,
    String? service,
    String? poll,
  ]) {
    final app = StepNotifications.parse(saved);
    final selected = app != null
        ? StepSource.notification
        : StepSource.values
              .where((s) => s != StepSource.notification && s.name == saved)
              .firstOrNull;
    if (_owner == owner &&
        _day == day &&
        source == selected &&
        app?.package == notifications?.package) {
      return false;
    }
    if (_owner != owner && _token != null) unawaited(stopContinuous());
    reset();
    _owner = owner;
    notifications = app;
    if (selected == StepSource.sensor) _token = service;
    _day = day;
    source = selected;
    if (snapshot != null) {
      final row = jsonDecode(snapshot) as Map;
      final stamp = DateTime.fromMillisecondsSinceEpoch(
        row['time'] as int? ?? 0,
      );
      final value = row['count'] as int?;
      manual = row['source'] == 'manual';
      mi =
          (selected == StepSource.sensor || selected == StepSource.system) &&
          row['source'] == 'mi';
      if ((manual ||
              mi ||
              (app != null &&
                  row['source'] == 'notification' &&
                  row['package'] == app.package) ||
              (selected == StepSource.vivo &&
                  row['source'] == 'vivo' &&
                  (value ?? -1) >= 0) ||
              (selected == StepSource.health && row['source'] == 'health') ||
              (selected == StepSource.sensor &&
                  row['source'] == 'sensor' &&
                  (value ?? 0) > 0)) &&
          value != null &&
          logicalDate(stamp) == day &&
          (manual || !stamp.isAfter(now()))) {
        follow =
            manual && source == StepSource.sensor && row.containsKey('anchor');
        _paused = row['paused'] == true;
        _previous = manual ? row['previous'] as Map? : null;
        _anchor = follow ? row['anchor'] as Map? : null;
        count = value;
        time = stamp;
        status = manual ? 'manual' : 'ok';
      } else {
        manual = false;
      }
    }
    if (poll != null && !_paused) {
      final savedPoll = jsonDecode(poll) as Map;
      if (savedPoll['scope'] == _scope) {
        _lastRead = DateTime.fromMillisecondsSinceEpoch(savedPoll['ms'] as int);
        if (count == null) status = savedPoll['state'] as String;
      }
    }
    return selected != null &&
        (!manual || follow || continuous || notifications != null);
  }

  int? _vivoPending;
  int _requestId = 0;
  Future<RowData> _readSource(
    StepSource target,
    bool ask,
    DateTime start,
    DateTime end,
  ) async {
    if (target != StepSource.vivo || read != readAndroidSteps) {
      return read(target, ask, start, end);
    }
    final id = ++_requestId;
    _vivoPending = id;
    try {
      return await read(target, ask, start, end);
    } finally {
      if (_vivoPending == id) _vivoPending = null;
    }
  }

  void _cancelVivo() {
    if (_vivoPending == null) return;
    _vivoPending = null;
    unawaited(
      const MethodChannel(
        'pure_deficit/steps',
      ).invokeMethod<void>('cancelRecords').catchError((Object _) {}),
    );
  }

  int? _connecting;
  bool get connecting => _connecting == binding;
  bool get legacy => source == StepSource.sensor && !mi;
  // When switching an existing role, probe before committing either preference
  // or daily snapshot. A failed permission request must not erase its budget.
  Future<String> connect(
    StepSource target, {
    StepNotifications? app,
    bool Function()? valid,
  }) async {
    if (target == StepSource.sensor ||
        (target == StepSource.notification) != (app != null) ||
        (app != null && !StepNotifications.supported.contains(app.package)) ||
        _owner == null ||
        connecting ||
        starting ||
        _writing == _generation) {
      return 'cancelled';
    }
    if (!_foreground) return 'cancelled';
    if (target == StepSource.vivo && now().hour < 4) return 'night';
    if (target == source && app?.package == notifications?.package && !manual) {
      await refresh(ask: needsPermission);
      return status;
    }
    final scope = binding;
    final opened = now();
    final owner = _owner;
    final dayKey = key;
    final selected = app?.preference ?? target.name;
    var epoch = _foregroundEpoch;
    _connecting = scope;
    changed();
    bool current() =>
        epoch == _foregroundEpoch &&
        canEdit(scope, opened) &&
        (valid?.call() ?? true) &&
        _writing != _generation &&
        (app == null || _foreground);
    try {
      if (!current()) return 'cancelled';
      final start = stepStart(opened);
      var end = opened;
      var data = app != null
          ? await app.read(start, end, null, current)
          : await _readSource(target, true, start, end);
      if (data['status'] == 'granted' && app == null) {
        // The permission UI may have paused the activity. Only its explicit
        // grant allows the new read to start in the next foreground epoch.
        epoch = _foregroundEpoch;
        if (!current()) return 'cancelled';
        end = now();
        data = await _readSource(target, false, start, end);
      }
      if (!current()) return 'cancelled';
      if (data['status'] != 'ok') return data['status'] as String? ?? 'failed';
      final amount = data['count'];
      final system = target == StepSource.system;
      if (amount == 0 &&
          ((target != StepSource.vivo && target != StepSource.health) ||
              (count ?? 0) > 0)) {
        return 'empty';
      }
      if (target == StepSource.vivo &&
          (data['vivo'] != true ||
              (amount == 0 && data['verifiedZero'] != true))) {
        return 'empty';
      }
      if (amount is! int ||
          amount < 0 ||
          amount > 200000 ||
          (system && (amount == 0 || data['mi'] != true))) {
        return 'empty';
      }
      final stamp = app == null
          ? end
          : DateTime.fromMillisecondsSinceEpoch(data['time'] as int);
      final row = jsonEncode({
        'source': system ? 'mi' : target.name,
        'count': amount,
        'time': stamp.millisecondsSinceEpoch,
        'credit': credit(amount),
        if (app != null) 'package': app.package,
      });
      final stampNow = now();
      final poll = jsonEncode({
        'scope': jsonEncode([
          _day,
          target.name,
          app?.package,
          stampNow.timeZoneOffset.inMinutes,
          false,
          null,
        ]),
        'ms': end.millisecondsSinceEpoch,
        'state': 'ok',
      });
      // A queued response from the previous source cannot overwrite the
      // replacement after its transaction has been submitted.
      _generation++;
      _prompting = false;
      if (showLoading) status = count == null ? 'empty' : 'ok';
      final token = _token;
      final written = await store.db.transaction((tx) async {
        if (!current()) return false;
        await tx.delete(
          'prefs',
          where: 'key IN (?,?)',
          whereArgs: ['counter:$owner', 'continuous:$owner'],
        );
        for (final entry in {
          'steps:$owner': selected,
          dayKey: row,
          'stepPoll:$owner': poll,
        }.entries) {
          await tx.insert('prefs', {
            'key': entry.key,
            'value': entry.value,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        if (!current()) throw StateError('expired');
        return true;
      });
      if (!written || scope != binding) return 'cancelled';
      reset();
      bind(owner, _day, selected, row, null, poll);
      _schedulePoll();
      if (token != null) unawaited(_stop(token, owner));
      changed();
      return 'ok';
    } catch (_) {
      return 'failed';
    } finally {
      if (_connecting == scope) {
        _connecting = null;
        if (scope == binding) {
          if (epoch != _foregroundEpoch && _foreground) {
            unawaited(refresh(automatic: true));
          }
          changed();
        }
      }
    }
  }

  Future<void> select(StepSource? value, {StepNotifications? app}) async {
    if ((value == StepSource.notification) != (app != null)) return;
    if (app != null && !StepNotifications.supported.contains(app.package)) {
      return;
    }
    if (value == null && !active && connecting) {
      _binding++;
      changed();
      return;
    }
    if (_owner == null ||
        (value == source &&
            !manual &&
            notifications?.package == app?.package)) {
      return;
    }
    if (notifications != null) unawaited(StepNotifications.cancel());
    final scope = binding;
    if (_token != null) await stopContinuous();
    if (scope != binding) return;
    serviceNote = null;
    _cancelVivo();
    _poll?.cancel();
    _lastRead = null;
    _binding++;
    mi = false;
    follow = false;
    _anchor = null;
    _previous = null;
    _paused = false;
    manual = false;
    final token = ++_generation;
    _prompting = false;
    count = null;
    time = null;
    source = value;
    notifications = app;
    status = value == null ? 'off' : 'loading';
    changed();
    final owner = _owner, dayKey = key;
    await store.db.transaction((tx) async {
      await tx.delete(
        'prefs',
        where: 'key IN (?, ?, ?, ?)',
        whereArgs: [
          'steps:$owner',
          'counter:$owner',
          dayKey,
          'stepPoll:$owner',
        ],
      );
      if (value != null) {
        await tx.insert('prefs', {
          'key': 'steps:$owner',
          'value': app?.preference ?? value.name,
        });
      }
    });
    if (token == _generation && value != null) await refresh(ask: true);
  }

  Future<void> refresh({bool ask = false, bool automatic = false}) async {
    if (connecting ||
        (automatic && (!_foreground || _reading == _generation))) {
      return;
    }
    final selected = source;
    if (((notifications != null ||
                selected == StepSource.vivo ||
                selected == StepSource.system) &&
            !_foreground) ||
        _writing == _generation ||
        starting ||
        selected == null ||
        _prompting ||
        _day != logicalDate(now())) {
      return;
    }
    if (manual && !follow) {
      final app = notifications;
      if (app != null && _previous != null) {
        final generation = _generation;
        if (await app.revoked(now()) && generation == _generation) {
          _previous = null;
          await updateCredit();
        }
      }
      if (continuous) {
        final scope = binding;
        await _continuousRead(_token!);
        if (scope == binding && !continuous) changed();
      }
      return;
    }
    final token = ++_generation;
    var epoch = _foregroundEpoch;
    final attemptedAt = now();
    var end = attemptedAt;
    final start = stepStart(end);
    final offset = end.timeZoneOffset;
    bool current() =>
        token == _generation &&
        epoch == _foregroundEpoch &&
        logicalDate(now()) == _day &&
        now().timeZoneOffset == offset &&
        stepStart(now()) == start &&
        !now().isBefore(end);
    _prompting = ask;
    _reading = token;
    final before = (status, count, time, continuous, manualMode, mi);
    final scope = _scope;
    final last = _lastRead;
    // A denied request returned no data. Once access is restored, read
    // once without prompting, then throttle the new authorized session.
    final recent =
        automatic &&
        !needsPermission &&
        last != null &&
        !end.isBefore(last) &&
        last.timeZoneOffset == offset &&
        end.difference(last) < _interval;
    var attempted = false;
    try {
      var revoked = false;
      if (automatic && needsPermission) {
        if (await _revoked() || !current()) return;
        status = 'empty';
      }
      if (recent || (selected == StepSource.vivo && end.hour < 4)) {
        revoked = await _revoked();
        if (!current()) return;
        if (!revoked) {
          if (selected == StepSource.vivo && end.hour < 4 && count == null) {
            status = 'night';
          }
          if (continuous) await _continuousRead(_token!);
          return;
        }
      }
      // Persist a revoked access check too, so a restart cannot restore
      // an earlier "ok" poll after its corresponding snapshot was removed.
      attempted = true;
      _lastRead = attemptedAt;
      if (count == null && (!automatic || status == 'off')) {
        status = 'loading';
        changed();
      }
      int? previous;
      if (!revoked &&
          selected == StepSource.sensor &&
          !continuous &&
          read == readAndroidSteps) {
        final saved = await store.pref('counter:$_owner');
        if (!current()) return;
        previous =
            (follow
                    ? _anchor
                    : saved == null
                    ? null
                    : jsonDecode(saved) as Map?)?['last']
                as int?;
      }
      var requestPermission = ask;
      var retries = 0;
      var retriedBinding = false;
      RowData response;
      // A resume can overtake a native read. Only the newest request retries.
      do {
        response = revoked
            ? {'status': 'denied'}
            : notifications != null
            ? await notifications!.read(
                start,
                end,
                time,
                () => current() && _foreground && dayKey(now()) == dayKey(end),
              )
            : continuous
            ? await _continuousRead(_token!)
            : selected == StepSource.sensor && read == readAndroidSteps
            ? await readAndroidSteps(
                selected,
                requestPermission,
                start,
                end,
                counterOnly: follow,
                previous: previous,
              )
            : await _readSource(selected, requestPermission, start, end);
        if (token != _generation) return;
        if (requestPermission && response['status'] == 'granted') {
          epoch = _foregroundEpoch;
        }
        _prompting = false;
        if (!current()) return;
        if ((notifications != null || selected == StepSource.vivo) &&
            dayKey(now()) != dayKey(end)) {
          status = 'night';
          return;
        }
        if (response['status'] == 'granted' && requestPermission) {
          requestPermission = false;
        } else if (!automatic &&
            notifications != null &&
            response['status'] == 'failed' &&
            retries++ < 20) {
          // A cold process can resume before its window has focus. A full
          // listener binding timeout gets only one further attempt.
          if (now().difference(end) >= const Duration(seconds: 1)) {
            if (retriedBinding) break;
            retriedBinding = true;
          }
          await Future<void>.delayed(const Duration(milliseconds: 250));
          if (!current() || !_foreground) return;
        } else if (!automatic &&
            response['status'] == 'busy' &&
            retries++ < 50) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          if (!current() || !_foreground) return;
        } else {
          break;
        }
        end = now();
      } while (true);
      final sensor = selected == StepSource.sensor;
      final raw = response['count'] as int?;
      var state = response['status'] as String;
      if (automatic && state == 'busy') state = 'failed';
      if ((selected == StepSource.health || selected == StepSource.vivo) &&
          state == 'ok' &&
          raw == 0 &&
          (count ?? 0) > 0) {
        state = 'empty';
      }
      if (selected == StepSource.vivo) {
        if (dayKey(now()) != dayKey(end)) return;
        if (state == 'ok' &&
            (response['vivo'] != true ||
                raw == null ||
                raw < 0 ||
                (raw == 0 && response['verifiedZero'] != true) ||
                raw > 200000)) {
          state = 'empty';
        }
        if (state == 'unavailable' && count != null) state = 'failed';
      }
      final fromMi =
          (sensor || selected == StepSource.system) &&
          !manual &&
          response['mi'] == true;
      if (selected == StepSource.system &&
          state == 'ok' &&
          (!fromMi || raw == null || raw <= 0)) {
        state = 'empty';
      }
      if (mi &&
          state != 'denied' &&
          state != 'cancelled' &&
          count != null &&
          (!fromMi || raw == null || raw <= 0)) {
        status = 'miPending';
        return;
      }
      int? next;
      final serviceTime = response['time'] as int?;
      final stamp = notifications != null && serviceTime != null
          ? DateTime.fromMillisecondsSinceEpoch(serviceTime)
          : !sensor
          ? end
          : serviceTime == null || (follow && _anchor == null)
          ? now()
          : DateTime.fromMillisecondsSinceEpoch(serviceTime);
      if (logicalDate(stamp) != _day || stamp.isAfter(now())) {
        status = 'clock';
        return;
      }
      final baseKey = 'counter:$_owner';
      Map? newAnchor;
      Map? prior = _previous;
      await store.db.transaction((tx) async {
        if (!current()) return;
        if (state == 'ok' && raw != null && raw >= 0) {
          if (!sensor || fromMi) {
            next = raw;
          } else {
            final rows = await tx.query(
              'prefs',
              where: 'key=?',
              whereArgs: [baseKey],
            );
            final old = follow
                ? _anchor
                : rows.isEmpty
                ? null
                : jsonDecode(rows.single['value'] as String) as Map;
            final epoch = jsonEncode([
              start.millisecondsSinceEpoch,
              offset.inMinutes,
              response['zone'],
              response['boot'],
            ]);
            final elapsed = response['elapsed'] as int;
            final same = !_paused && old != null && old['epoch'] == epoch;
            final priorTime = old?['time'] as int? ?? 0;
            final sameDay =
                logicalDate(DateTime.fromMillisecondsSinceEpoch(priorTime)) ==
                _day;
            final last = old?['last'] as int? ?? 0;
            if (now().millisecondsSinceEpoch < priorTime ||
                (time != null && now().isBefore(time!)) ||
                (same && elapsed < old['elapsed'])) {
              state = 'clock';
              return;
            }
            if (same && raw < last) {
              state = count == null ? 'baseline' : 'clock';
              return;
            }
            if (same &&
                raw == last &&
                serviceTime != null &&
                stamp.millisecondsSinceEpoch <= priorTime) {
              state = 'unchanged';
              return;
            }
            final continuous = same;
            final serviceTotal = response['serviceTotal'] as int? ?? 0;
            final useService =
                !follow && !sameDay && serviceTotal > 0 && serviceTotal <= raw;
            final first = continuous
                ? old['first'] as int
                : useService
                ? raw - serviceTotal
                : raw;
            final carried = continuous
                ? old['carried'] as int? ?? 0
                : (follow || sameDay)
                ? count ?? 0
                : 0;
            final total = carried + raw - first;
            if (!continuous) {
              state = useService || (follow && old == null)
                  ? 'ok'
                  : carried > 0
                  ? 'restarted'
                  : 'baseline';
            } else if (raw == last) {
              state = 'unchanged';
            }
            if (follow || total > 0) next = total;
            if (!current()) return;
            final counter = {
              'epoch': epoch,
              'first': first,
              'carried': carried,
              'last': raw,
              'elapsed': elapsed,
              'time': stamp.millisecondsSinceEpoch,
            };
            if (follow) {
              newAnchor = counter;
              // Advance the original reading independently so undo can cross
              // both reboots and profile switches without using manual steps.
              final base =
                  prior?['resume'] as Map? ??
                  (rows.isEmpty
                      ? null
                      : jsonDecode(rows.single['value'] as String) as Map);
              if (prior?['source'] != 'mi') {
                final linked =
                    !_paused &&
                    base != null &&
                    base['epoch'] == epoch &&
                    raw >= base['last'];
                final amount = linked
                    ? (base['carried'] as int? ?? 0) +
                          raw -
                          (base['first'] as int)
                    : prior?['count'] as int? ?? 0;
                if (amount > 0) {
                  prior = {
                    'source': 'sensor',
                    'count': amount,
                    'time': stamp.millisecondsSinceEpoch,
                    'credit': credit(amount),
                    'resume': {...counter, 'first': raw, 'carried': amount},
                  };
                } else if (!linked) {
                  // Keep a baseline without inventing a zero-step snapshot.
                  await tx.insert('prefs', {
                    'key': baseKey,
                    'value': jsonEncode({
                      ...counter,
                      'first': raw,
                      'carried': 0,
                    }),
                  }, conflictAlgorithm: ConflictAlgorithm.replace);
                }
              }
            } else {
              await tx.insert('prefs', {
                'key': baseKey,
                'value': jsonEncode(counter),
              }, conflictAlgorithm: ConflictAlgorithm.replace);
            }
          }
        } else if (state == 'ok') {
          state = 'empty';
        }
        if (!current()) return;
        if (next != null &&
            next == count &&
            fromMi == mi &&
            !_paused &&
            (!follow || _anchor != null) &&
            (state == 'unchanged' || (!sensor || fromMi))) {
          next = null;
          state = 'unchanged';
          return;
        }
        if (manual && next == null) return;
        if ((state == 'empty' ||
                state == 'failed' ||
                state == 'busy' ||
                state == 'night' ||
                state == 'stale') &&
            count != null) {
          return;
        }
        if (sensor &&
            next == null &&
            state != 'denied' &&
            state != 'cancelled') {
          return;
        }
        if (next == null) {
          await tx.delete('prefs', where: 'key=?', whereArgs: [key]);
        } else {
          await tx.insert('prefs', {
            'key': key,
            'value': jsonEncode({
              ...(snapshot(next!, stamp)..remove('paused')),
              if (follow && prior != null) 'previous': prior,
              if (fromMi) 'source': 'mi',
              if (follow) 'anchor': newAnchor,
            }),
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        if (!current()) throw StateError('expired');
      });
      if (!current()) return;
      if (next != null) mi = fromMi;
      status = state;
      if (next != null) _paused = false;
      if (newAnchor != null) {
        _anchor = newAnchor;
        _previous = prior;
      }
      if (needsPermission && !manual) mi = false;
      if ((!sensor &&
              !const {
                'unchanged',
                'empty',
                'failed',
                'busy',
                'night',
                'stale',
              }.contains(state)) ||
          next != null ||
          (!manual && needsPermission)) {
        count = next;
        time = next == null ? null : stamp;
      } else if (state == 'baseline') {
        time = stamp;
      }
    } catch (_) {
      if (token == _generation) {
        status = 'failed';
      }
    } finally {
      if (token == _generation) {
        _prompting = false;
        if (status == 'loading') {
          status = 'clock';
        }
        if (count != null &&
            (status == 'unchanged' ||
                (automatic &&
                    count == before.$2 &&
                    const {
                      'empty',
                      'failed',
                      'busy',
                      'miPending',
                      'waiting',
                    }.contains(status)))) {
          status = before.$1 == 'loading' ? 'ok' : before.$1;
        }
        if (attempted && current() && scope == _scope && status != 'clock') {
          try {
            await store.setPref(
              _pollKey,
              jsonEncode({
                'scope': scope,
                'ms': attemptedAt.millisecondsSinceEpoch,
                'state': status,
              }),
            );
          } catch (_) {
            /* A failed throttle write must not discard a valid reading. */
          }
        }
        if (token == _generation) {
          _reading = null;
          _schedulePoll();
          if (!automatic ||
              before != (status, count, time, continuous, manualMode, mi)) {
            changed();
          }
        }
      }
    }
  }
}
