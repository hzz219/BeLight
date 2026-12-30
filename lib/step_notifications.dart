import 'package:flutter/services.dart';

import 'domain.dart';

/// No notification text crosses this channel. Only explicitly supported
/// packages from the native allowlist can be chosen.
class StepNotifications {
  const StepNotifications(this.package, this.name);
  final String package, name;
  static const _channel = MethodChannel('pure_deficit/step_notifications');

  static const supported = [
    'com.huawei.health',
    'com.vivo.health',
    'com.hihonor.health',
    'com.sec.android.app.shealth',
  ];
  String get preference => 'notification|$package|$name';
  static StepNotifications? parse(String? value) {
    final fields = value?.split('|');
    if (fields == null ||
        fields.length != 3 ||
        fields.first != 'notification' ||
        !supported.contains(fields[1]) ||
        fields.last.isEmpty) {
      return null;
    }
    return StepNotifications(fields[1], fields[2]);
  }

  static Future<Map<String, String>> apps() async {
    final available =
        await _channel.invokeMapMethod<String, String>('apps') ?? {};
    return {
      for (final id in supported)
        if (available.containsKey(id)) id: available[id]!,
    };
  }

  static Future<bool> open() async {
    try {
      return await _channel.invokeMethod<bool>('openSettings') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> cancel() async {
    try {
      await _channel.invokeMethod<void>('cancel');
    } catch (_) {
      // The engine may already have detached.
    }
  }

  Future<bool> revoked(DateTime end) async {
    try {
      final result = await _channel.invokeMapMethod<String, Object?>('status', {
        'package': package,
        'start': DateTime.parse(
          '${logicalDate(end)}T04:00:00',
        ).millisecondsSinceEpoch,
        'end': end.millisecondsSinceEpoch,
      });
      return result?['status'] == 'denied' || result?['status'] == 'missing';
    } catch (_) {
      return false;
    }
  }

  Future<RowData> read(
    DateTime start,
    DateTime end,
    DateTime? last,
    bool Function() current,
  ) async {
    final args = {
      'package': package,
      'start': start.millisecondsSinceEpoch,
      'end': end.millisecondsSinceEpoch,
    };
    final access = await _channel.invokeMapMethod<String, Object?>(
      'status',
      args,
    );
    if (!current()) return {'status': 'failed'};
    final state = access?['status'];
    if (end.hour < 4 && (state == 'ok' || state == 'stale')) {
      return {'status': 'night'};
    }
    if (state != 'ok') return {'status': state ?? 'failed'};
    final result = await _channel.invokeMapMethod<String, Object?>(
      'read',
      args,
    );
    if (result == null) return {'status': 'failed'};
    if (result['status'] != 'ok') return {'status': result['status']};
    final n = result['count'], ms = result['time'];
    if (result['package'] != package ||
        n is! int ||
        n < 1 ||
        n > 200000 ||
        ms is! int ||
        ms < start.millisecondsSinceEpoch ||
        ms > end.millisecondsSinceEpoch ||
        end.millisecondsSinceEpoch - ms >
            const Duration(hours: 6).inMilliseconds ||
        (last != null && ms < last.millisecondsSinceEpoch)) {
      return {'status': 'stale'};
    }
    return {'status': 'ok', 'count': n, 'time': ms};
  }
}
