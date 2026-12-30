import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'domain.dart';
import 'entry_sheet.dart';
import 'ledger.dart';

class ProfileForm extends StatefulWidget {
  final Plan? plan;
  final double? weight;
  final VoidCallback? settings;
  const ProfileForm({super.key, this.plan, this.weight, this.settings});
  @override
  State<ProfileForm> createState() => _ProfileFormState();
}

class _ProfileFormState extends State<ProfileForm> {
  final form = GlobalKey<FormState>();
  final fields = <String, TextEditingController>{};
  late String sex;
  late double activity;
  bool busy = false;
  bool startEdited = false;
  @override
  void initState() {
    super.initState();
    final row = widget.plan?.row ?? {};
    for (final k in [
      'name',
      'age',
      'height',
      'start',
      'current',
      'target',
      'days',
      'diet',
      'limits',
    ]) {
      fields[k] = TextEditingController(
        text: k == 'current' || (widget.plan == null && k == 'start')
            ? (widget.weight?.toString() ?? '')
            : row[k]?.toString() ?? '',
      );
    }
    sex = row['sex'] as String? ?? '女';
    activity = (row['activity'] as num?)?.toDouble() ?? 1.2;
  }

  @override
  void dispose() {
    for (final c in fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  String val(String k) => fields[k]!.text.trim();
  double kg(String k) => double.parse(val(k));
  Future<void> save() async {
    if (!form.currentState!.validate()) {
      return;
    }
    final l = context.read<Ledger>(), days = int.tryParse(val('days'));
    if (days != null &&
        dailyTargetDeficit(kg('start'), kg('target'), days) > 800) {
      if (!await confirm(
        context,
        '这个周期比较紧',
        '按目前计划，日均目标缺口超过 800 kcal。可以延长周期，让饮食和运动安排更从容。',
        '保留周期',
      )) {
        return;
      }
    }
    if (!mounted) {
      return;
    }
    setState(() => busy = true);
    try {
      await l.saveProfile(
        {
          'name': val('name'),
          'sex': sex,
          'age': int.parse(val('age')),
          'height': kg('height'),
          'start': kg('start'),
          'target': kg('target'),
          'days': days,
          'activity': activity,
          'diet': val('diet'),
          'limits': val('limits'),
          'began': widget.plan?.began ?? logicalDate(),
        },
        kg('current'),
        id: widget.plan?.id,
      );
      if (mounted && Navigator.canPop(context)) {
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        notice(context, '保存失败：${friendly(e)}');
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
      }
    }
  }

  Widget field(
    String key,
    String label, {
    String? suffix,
    bool optional = false,
    bool numeric = false,
    bool integer = false,
    String? hint,
  }) {
    return TextFormField(
      controller: fields[key],
      onChanged: widget.plan != null
          ? null
          : (value) {
              if (key == 'start') startEdited = true;
              if (key == 'current' && !startEdited) {
                fields['start']!.text = value;
              }
            },
      keyboardType: numeric
          ? TextInputType.numberWithOptions(decimal: !integer)
          : TextInputType.text,
      textInputAction: TextInputAction.next,
      decoration: InputDecoration(
        labelText: label,
        suffixText: suffix,
        hintText: hint,
      ),
      validator: (v) {
        final s = v?.trim() ?? '';
        if (s.isEmpty) {
          return optional ? null : '请填写$label';
        }
        if (numeric) {
          final n = integer ? int.tryParse(s) : double.tryParse(s);
          if (n == null || !n.isFinite || n <= 0) {
            return '请输入正${integer ? '整数' : '数'}';
          }
          if (key == 'age' && n > 120 ||
              key == 'height' && n > 300 ||
              ['start', 'current', 'target'].contains(key) && n > 600 ||
              key == 'days' && n > 36500) {
            return '数值超出范围';
          }
          if (key == 'target' &&
              n >= (double.tryParse(val('start')) ?? double.infinity)) {
            return '目标应低于起点';
          }
        }
        return null;
      },
    );
  }

  Widget group(String title, IconData icon, List<Widget> children) {
    final color = Theme.of(context).colorScheme.primary;
    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 12),
      color: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: color),
                const SizedBox(width: 6),
                Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 16,
                  ),
                ),
              ],
            ),
            for (final child in children) ...[
              const SizedBox(height: 12),
              child,
            ],
          ],
        ),
      ),
    );
  }

  Widget pair(Widget a, Widget b) => LayoutBuilder(
    builder: (context, box) =>
        box.maxWidth < MediaQuery.textScalerOf(context).scale(270)
        ? Column(children: [a, const SizedBox(height: 12), b])
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: a),
              const SizedBox(width: 8),
              Expanded(child: b),
            ],
          ),
  );
  @override
  Widget build(BuildContext context) {
    final first = widget.settings != null;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          first
              ? '轻缺口'
              : widget.plan == null
              ? '创建角色'
              : '编辑角色',
        ),
        actions: [
          if (first)
            IconButton(
              tooltip: '设置与恢复备份',
              onPressed: widget.settings,
              icon: const Icon(Icons.settings_outlined),
            ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Form(
              key: form,
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (first) ...[
                      Text(
                        '建立你的减脂计划',
                        style: Theme.of(context).textTheme.headlineSmall
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 4),
                      const Text('从起点体重出发，记录每天的饮食与运动。'),
                      const SizedBox(height: 20),
                    ],
                    group('基本资料', Icons.person_outline, [
                      field('name', '姓名'),
                      SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(value: '女', label: Text('女')),
                          ButtonSegment(value: '男', label: Text('男')),
                        ],
                        selected: {sex},
                        onSelectionChanged: (s) =>
                            setState(() => sex = s.first),
                      ),
                      pair(
                        field(
                          'age',
                          '年龄',
                          numeric: true,
                          integer: true,
                          suffix: '岁',
                        ),
                        field('height', '身高', numeric: true, suffix: 'cm'),
                      ),
                    ]),
                    group('体重与周期', Icons.monitor_weight_outlined, [
                      pair(
                        field('current', '当前体重', numeric: true, suffix: 'kg'),
                        field('start', '起点体重', numeric: true, suffix: 'kg'),
                      ),
                      if (widget.plan == null)
                        const Text(
                          '起点默认跟随当前体重，也可以单独修改。',
                          style: TextStyle(fontSize: 12),
                        ),
                      pair(
                        field('target', '目标体重', numeric: true, suffix: 'kg'),
                        field(
                          'days',
                          '周期（选填）',
                          numeric: true,
                          integer: true,
                          optional: true,
                          suffix: '天',
                        ),
                      ),
                      const Text(
                        '留空按日均 450 kcal 的目标缺口推算周期。',
                        style: TextStyle(fontSize: 12),
                      ),
                    ]),
                    group('日常习惯', Icons.eco_outlined, [
                      DropdownButtonFormField<double>(
                        value: activity,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: '日常活动水平'),
                        items: const [
                          DropdownMenuItem(value: 1.2, child: Text('久坐 · 1.2')),
                          DropdownMenuItem(
                            value: 1.35,
                            child: Text('轻度走动 · 1.35'),
                          ),
                          DropdownMenuItem(
                            value: 1.5,
                            child: Text('中体力 · 1.5'),
                          ),
                        ],
                        onChanged: (v) => setState(() => activity = v!),
                      ),
                      field('diet', '饮食习惯 / 忌口（选填）', optional: true),
                      field('limits', '身体限制（选填）', optional: true),
                    ]),
                    FilledButton(
                      onPressed: busy ? null : save,
                      child: Text(first ? '创建角色，开始记录' : '保存角色'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class ProfileList extends StatelessWidget {
  const ProfileList({super.key});
  @override
  Widget build(BuildContext c) {
    final l = c.watch<Ledger>();
    Future<void> edit(Plan p) async {
      final rows = await l.store.db.query(
        'weights',
        where: 'profile_id=? AND logical_date<=?',
        whereArgs: [p.id, logicalDate()],
        orderBy: 'logical_date DESC',
        limit: 1,
      );
      if (c.mounted) {
        await Navigator.push(
          c,
          MaterialPageRoute(
            builder: (_) => ProfileForm(
              plan: p,
              weight: rows.isEmpty ? p.start : number(rows.first, 'kg'),
            ),
          ),
        );
      }
    }

    return Scaffold(
      appBar: AppBar(title: const Text('角色管理')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          for (final p in l.profiles)
            Card(
              child: ListTile(
                leading: CircleAvatar(
                  child: Text(String.fromCharCodes(p.name.runes.take(1))),
                ),
                title: Text(p.name),
                subtitle: Text(p.id == l.profile?.id ? '当前角色' : '点击切换角色'),
                onTap: () async {
                  await l.select(p.id);
                  if (c.mounted) {
                    Navigator.pop(c);
                  }
                },
                trailing: IconButton(
                  tooltip: '编辑角色',
                  onPressed: () => edit(p),
                  icon: const Icon(Icons.edit_outlined),
                ),
              ),
            ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: () => Navigator.push(
              c,
              MaterialPageRoute(builder: (_) => const ProfileForm()),
            ),
            icon: const Icon(Icons.add),
            label: const Text('创建角色'),
          ),
        ],
      ),
    );
  }
}
