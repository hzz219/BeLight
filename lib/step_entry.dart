import 'package:flutter/material.dart';

import 'ledger.dart';
import 'step_capture.dart';
import 'steps.dart';

Future<void> editStepTotal(BuildContext context, Ledger ledger) async {
  final sync = ledger.steps;
  final scope = sync.binding;
  final opened = sync.now();
  final person = ledger.profile?.name;
  if (person == null) return;
  ledger.beginLocalCapture();
  final answer = await showDialog<({int? value, bool track})>(
    context: context,
    builder: (_) => _StepEntry(
      person,
      sync.day,
      opened.hour < 4,
      sync.source == StepSource.sensor,
      sync.manual,
      sync.continuous,
    ),
  ).whenComplete(ledger.endLocalCapture);
  if (answer == null || !context.mounted) return;
  try {
    if (await sync.correct(answer.value, scope, opened, track: answer.track)) {
      return;
    }
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('角色、日期或来源已变化，请重新补录。')));
    }
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('保存失败，请重试。')));
    }
  }
}

class _StepEntry extends StatefulWidget {
  const _StepEntry(
    this.person,
    this.day,
    this.early,
    this.sensor,
    this.manual,
    this.continuous,
  );
  final String person, day;
  final bool early, sensor, manual, continuous;

  @override
  State<_StepEntry> createState() => _StepEntryState();
}

class _StepEntryState extends State<_StepEntry> {
  final input = TextEditingController();
  final dawn = TextEditingController();
  bool deduct = false;
  bool help = false;
  bool track = false, picking = false, candidate = false;
  String? error;

  @override
  void dispose() {
    input.dispose();
    dawn.dispose();
    super.dispose();
  }

  Future<void> pick() async {
    setState(() => picking = true);
    try {
      FocusScope.of(context).unfocus();
      final n = await pickStepCount(context);
      if (!mounted || n == null) return;
      input.text = '$n';
      candidate = true;
      dawn.clear();
      deduct = false;
      track = false;
      error = null;
    } finally {
      if (mounted) setState(() => picking = false);
    }
  }

  int? parse(String raw) {
    final text = raw.trim();
    final valid = RegExp(r'^(?:[0-9]+|[0-9]{1,3}[,，][0-9]{3})$');
    return valid.hasMatch(text)
        ? int.tryParse(text.replaceAll(RegExp('[,，]'), ''))
        : null;
  }

  int? get net {
    final n = parse(input.text);
    final minus = deduct ? parse(dawn.text) : 0;
    if (n == null || n > 200000 || minus == null || minus > n) return null;
    return n - minus;
  }

  void save() {
    final n = net;
    if (n == null || n < 0 || n > 200000) {
      setState(
        () => error = deduct ? '请核对总数与凌晨步数，扣除值不能超过总数' : '请输入 0 到 200000 之间的整数',
      );
      return;
    }
    Navigator.pop(context, (value: n, track: track));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
    title: Text(widget.manual ? '更新步数' : '补录步数'),
    content: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '${widget.person} · ${widget.day} 04:00 起',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 8),
        if (widget.early)
          const Text('仍属上一账本日。只填上面日期 04:00 至今的总数，不能填午夜归零后的“今日”步数。'),
        if (!widget.early)
          TextButton.icon(
            onPressed: picking ? null : pick,
            icon: const Icon(Icons.photo_outlined),
            label: Text(picking ? '正在本机识别…' : '从截图填入（离线）'),
          ),
        const SizedBox(height: 8),
        TextField(
          controller: input,
          onChanged: (_) => setState(() => error = null),
          enabled: !picking,
          scrollPadding: const EdgeInsets.only(bottom: 110, top: 10),
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: widget.early ? '上个账本日总步数' : '今日总步数',
            suffixText: '步',
            errorText: error,
            errorMaxLines: 2,
          ),
        ),

        if (widget.sensor)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: track,
            title: const Text('跟进这台手机的新增步数'),
            subtitle: const Text('手表或多设备别勾。'),
            onChanged: picking ? null : (v) => setState(() => track = v!),
          ),
        if (candidate) const Text('请核对本人、日期和实走步数。'),
        if (widget.continuous && !track) const Text('连续计步仍运行，本日仅用补录值。'),
        if (!widget.early) ...[
          TextButton.icon(
            onPressed: () => setState(() {
              deduct = !deduct;
              error = null;
            }),
            icon: Icon(deduct ? Icons.remove : Icons.add, size: 16),
            label: Text(deduct ? '取消扣除凌晨步数' : '凌晨 4 点前走过？'),
          ),
          if (deduct) ...[
            const Text('只扣同一来源总数里已含的凌晨步数。'),
            const SizedBox(height: 8),
            TextField(
              controller: dawn,
              keyboardType: TextInputType.number,
              onChanged: (_) => setState(() => error = null),
              decoration: const InputDecoration(labelText: '00:00 至 04:00 步数'),
            ),
            if (net != null)
              Text(
                '本次计入 ${formatSteps(net!)} 步',
                style: Theme.of(context).textTheme.titleSmall,
              ),
          ],
        ],
        const Text('覆盖本日，可撤销。次日 04:00 恢复原来源。'),
        if (!widget.early) ...[
          TextButton(
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              alignment: Alignment.centerLeft,
            ),
            onPressed: () => setState(() => help = !help),
            child: Text(
              '本机识别 · 可能发送技术诊断 ${help ? "▴" : "▾"}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          if (help)
            const Text(
              '可用 vivo 健康「每日活动」、华为运动健康或微信运动本人页。ML Kit 只在设备上处理截图，不上传图片和步数，可能发送技术诊断及使用统计。选择跟进后，从手机新基准起计算增量。',
            ),
        ],
        if (widget.manual)
          TextButton(
            onPressed: picking
                ? null
                : () => Navigator.pop(context, (
                    value: null as int?,
                    track: false,
                  )),
            child: const Text('撤销补录，恢复原设置'),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: picking ? null : save, child: const Text('确认总数')),
    ],
  );
}
