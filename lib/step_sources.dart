import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'entry_sheet.dart' show confirm, notice;
import 'ledger.dart';
import 'steps.dart';
import 'step_notifications.dart';
import 'step_entry.dart';

Future<void> chooseRecords(
  BuildContext context,
  Ledger ledger, {
  bool? external,
}) async {
  final steps = ledger.steps;
  final scope = steps.binding;
  final opened = steps.now();
  if (external == null) {
    final choice = await showDialog<bool>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('选择步数来源'),
        children: [
          for (final watch in [false, true])
            ListTile(
              title: Text(watch ? '外接设备' : '手机步数'),
              onTap: () => Navigator.pop(ctx, watch),
            ),
        ],
      ),
    );
    if (choice == null || !context.mounted || !steps.canEdit(scope, opened)) {
      return;
    }
    external = choice;
  }
  final watch = external;
  Map<String, Object?>? sources;
  try {
    sources = await const MethodChannel(
      'pure_deficit/steps',
    ).invokeMapMethod<String, Object?>('sources');
  } catch (_) {
    /* Older bridges can still try Health Connect. */
  }
  if (!context.mounted || !steps.canEdit(scope, opened)) return;
  final system = sources?['system'] == true;
  final vivo = sources?['vivo'] == true;
  if (!watch && (vivo || system)) {
    return useRecords(
      context,
      ledger,
      vivo ? StepSource.vivo : StepSource.system,
    );
  }
  final health = sources?['health'] ?? 'unknown';
  Widget option(BuildContext ctx, String label, String value, String hint) {
    final primary = Theme.of(ctx).colorScheme.primary;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(
        label,
        style: TextStyle(color: primary, fontWeight: FontWeight.w700),
      ),
      subtitle: Text(hint),
      trailing: Icon(Icons.chevron_right, color: primary),
      onTap: () => Navigator.pop(ctx, value),
    );
  }

  final choice = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text(watch ? '外接设备' : '手机步数'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (watch) ...[
            const Text('手表或手环请先同步到配套应用，不直接连接蓝牙。总数可能含手机步数，换源不累加。'),
            if (health == 'available' || health == 'unknown')
              option(ctx, 'Health Connect', 'health', '读取健康应用写入的步数汇总')
            else if (health == 'install' || health == 'update')
              TextButton(
                onPressed: () => Navigator.pop(ctx, health),
                child: const Text('安装或更新 Health Connect'),
              )
            else
              const Text('本机未发现可用的 Health Connect。'),

            option(ctx, '选择运动通知', 'notification', '默认关闭。需华为运动健康等应用显示实时步数通知'),
          ] else
            const Text('本机未开放可读取的系统步数。可选择外接设备或补录。'),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'manual'),
            child: const Text('截图或手填'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
      ],
    ),
  );
  if (choice == null || !context.mounted || !steps.canEdit(scope, opened)) {
    return;
  }
  if (choice == 'manual') return editStepTotal(context, ledger);
  if (choice == 'notification') return chooseNotificationApp(context);
  if (choice == 'install' || choice == 'update') {
    if (!await openStepSettings(choice) && context.mounted) {
      notice(context, '未找到安装入口，可选择其他来源。');
    }
    return;
  }
  await useRecords(context, ledger, StepSource.values.byName(choice));
}

Future<void> useRecords(
  BuildContext context,
  Ledger ledger,
  StepSource target, {
  StepNotifications? app,
  bool retry = false,
}) async {
  final steps = ledger.steps;
  final scope = steps.binding;
  final opened = steps.now();
  final route = ModalRoute.of(context);
  final result = await steps.connect(
    target,
    app: app,
    valid: () => context.mounted && (route?.isCurrent ?? true),
  );
  if (!context.mounted ||
      route?.isCurrent == false ||
      result == 'ok' ||
      !steps.canEdit(scope, opened)) {
    return;
  }
  if (app != null && result == 'denied' && !retry) {
    if (await confirm(
          context,
          '尚未授权通知使用权',
          '系统授权可访问其他应用通知。开启后返回，将尝试读取${app.name}的步数。',
          '前往设置',
        ) &&
        context.mounted &&
        steps.canEdit(scope, opened)) {
      // Only resume this explicit choice once, while its settings route and
      // profile are still current. Never persist a pending notification grant.
      final returned = Completer<void>();
      var left = false;
      final lifecycle = AppLifecycleListener(
        onStateChange: (state) {
          if (state != AppLifecycleState.resumed) {
            left = true;
          } else if (left && !returned.isCompleted) {
            returned.complete();
          }
        },
      );
      try {
        if (!await StepNotifications.open()) {
          if (context.mounted) notice(context, '找不到通知使用权设置，请在系统设置中搜索。');
          return;
        }
        await returned.future.timeout(const Duration(minutes: 3));
        if (context.mounted &&
            ModalRoute.isCurrentOf(context) == true &&
            steps.canEdit(scope, opened)) {
          await useRecords(context, ledger, target, app: app, retry: true);
        }
      } on TimeoutException {
        if (context.mounted && steps.canEdit(scope, opened)) {
          notice(context, '如已授权，请重新选择运动应用。');
        }
      } finally {
        lifecycle.dispose();
      }
    }
    return;
  }
  final reason = switch (result) {
    'denied' || 'cancelled' => '未获授权，请在系统设置检查应用权限',
    'unavailable' => '此系统未开放可用记录，请选其他来源',
    'empty' => '未取得今日总数，请打开健康应用确认后重试',
    'night' => '凌晨 04:00 后再读取今日步数',
    'stale' => '通知已过期',
    _ => '暂时无法读取',
  };
  if (app != null) {
    notice(context, '$reason。请确认${app.name}正在显示实时步数通知，再到外接设备重新选择。');
    return;
  }
  notice(context, steps.active ? '$reason。已保留原设置。' : '$reason。可换来源或补录。');
}

Future<void> manageNotificationAccess(BuildContext context) async {
  if (!await StepNotifications.open() && context.mounted) {
    notice(context, '请在系统设置搜索「通知使用权」，找到轻缺口。');
  }
}

Future<void> chooseNotificationApp(BuildContext context) async {
  final ledger = context.read<Ledger>();
  final steps = ledger.steps;
  final scope = steps.binding;
  final opened = steps.now();
  Map<String, String> apps;
  try {
    apps = await StepNotifications.apps();
  } catch (_) {
    apps = {};
  }
  if (!context.mounted || !steps.canEdit(scope, opened)) return;
  final selected = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: const Text('运动通知'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '系统通知使用权范围很广，可访问其他应用的通知。轻缺口只在前台检查你选定的运动应用的计步通知，不读取聊天，不保留通知原文。',
          ),
          const SizedBox(height: 10),
          if (apps.isEmpty)
            const Text('未发现支持的运动应用。可尝试华为运动健康、vivo 健康、荣耀运动健康或三星健康，或直接补录。无需为此授权。')
          else ...[
            Text('为 ${ledger.profile!.name} 选择一个来源。读到总数后才替换本日记录并停止原计步。'),
            for (final item in apps.entries)
              TextButton.icon(
                onPressed: () => Navigator.pop(ctx, item.key),
                icon: const Icon(Icons.notifications_none),
                label: Text(item.value),
              ),
          ],
          const Text('关闭来源后不再读取。系统授权需在设置中另行撤销。'),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'settings'),
            child: const Text('管理或撤销通知使用权'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
      ],
    ),
  );
  if (!context.mounted || selected == null || !steps.canEdit(scope, opened)) {
    return;
  }
  if (selected == 'settings') return manageNotificationAccess(context);
  final app = StepNotifications(selected, apps[selected]!);
  if (!await confirm(
    context,
    '使用${app.name}的步数？',
    '仅当前角色。若已授权，将读取所选应用的今日步数通知。未授权时可自行前往系统设置。通知总数从午夜起算，可能包含凌晨活动。',
    '确认选择',
  )) {
    return;
  }
  if (!context.mounted || !steps.canEdit(scope, opened)) return;
  await useRecords(context, ledger, StepSource.notification, app: app);
}
