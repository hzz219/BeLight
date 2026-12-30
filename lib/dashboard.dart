import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'slide_deck.dart';
import 'motion.dart';
import 'table_panel.dart';
import 'entry_sheet.dart' show itemDialog, confirm, openComposer, notice;
import 'package:provider/provider.dart';
import 'domain.dart';
import 'ledger.dart';
import 'settings.dart';

typedef OpenEntry = void Function({bool consult, bool photo, String? category});
const ink = Color(0xff171c1f);
TextStyle type(
  double size, {
  Color? color,
  FontWeight weight = FontWeight.w500,
  bool numeric = false,
}) => TextStyle(
  fontSize: size,
  color: color,
  fontWeight: weight,
  fontFamily: numeric ? 'BarlowCondensed' : null,
  fontStyle: numeric ? FontStyle.italic : null,
  height: numeric ? 1.16 : 1.4,
  fontFeatures: const [FontFeature.tabularFigures()],
);
BoxDecoration surface({
  Color color = Colors.white,
  double radius = 24,
  Color? border,
  Gradient? gradient,
  Color shadow = const Color(0x0f005da6),
}) => BoxDecoration(
  color: color,
  gradient: gradient,
  borderRadius: BorderRadius.circular(radius),
  border: border == null ? null : Border.all(color: border),
  boxShadow: [
    BoxShadow(color: shadow, blurRadius: 18, offset: const Offset(0, 5)),
  ],
);
Widget label(String s, {double size = 13, Color? color, bool bold = false}) =>
    Text(
      s,
      style: type(
        size,
        color: color,
        weight: bold ? FontWeight.w700 : FontWeight.w500,
      ),
    );
Widget pill(Widget child, Color color, {double x = 8, double y = 2}) =>
    Container(
      padding: EdgeInsets.symmetric(horizontal: x, vertical: y),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(99),
      ),
      child: child,
    );

class Dashboard extends StatelessWidget {
  final VoidCallback settings, history, weight, refresh;
  final ValueChanged<String> details;
  final OpenEntry openEntry;
  final String advice;
  final bool busy;
  const Dashboard({
    super.key,
    required this.settings,
    required this.history,
    required this.weight,
    required this.refresh,
    required this.details,
    required this.openEntry,
    required this.advice,
    required this.busy,
  });
  @override
  Widget build(BuildContext context) {
    final l = context.watch<Ledger>(), c = Theme.of(context).colorScheme;

    final large = MediaQuery.textScalerOf(context).scale(14) > 18;
    final actions = Row(
      children: [
        Expanded(child: _ActionCard(true, openEntry)),
        const SizedBox(width: 8),
        Expanded(child: _ActionCard(false, openEntry)),
      ],
    );
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 448),
            child: AmbientBackground(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
                child: LayoutBuilder(
                  builder: (context, bounds) {
                    final docked = bounds.maxHeight >= 460 && !large;
                    return Column(
                      children: [
                        Expanded(
                          child: Overscroll3DTilt(
                            axis: Axis.vertical,
                            child: _content(context, l, c, docked, actions),
                          ),
                        ),
                        if (docked) ...[const SizedBox(height: 6), actions],
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _content(
    BuildContext context,
    Ledger l,
    ColorScheme c,
    bool docked,
    Widget actions,
  ) => SingleChildScrollView(
    key: ValueKey((l.profile!.id, l.date)),
    physics: const BouncingScrollPhysics(
      parent: AlwaysScrollableScrollPhysics(),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Row(
                  children: [
                    label('今日活动', color: c.onSurfaceVariant),
                    const SizedBox(width: 8),
                    label(
                      l.style.label,
                      size: 16,
                      color: c.primary,
                      bold: true,
                    ),
                  ],
                ),
              ),
            ),
            IconButton(
              tooltip: '历史日历',
              style: IconButton.styleFrom(
                backgroundColor: c.surface.withValues(alpha: .8),
              ),
              iconSize: 18,
              constraints: const BoxConstraints.tightFor(width: 34, height: 36),
              padding: EdgeInsets.zero,
              onPressed: history,
              icon: const Icon(Icons.calendar_month_outlined),
            ),
            IconButton(
              tooltip: '设置',
              style: IconButton.styleFrom(
                backgroundColor: c.surface.withValues(alpha: .8),
              ),
              iconSize: 18,
              constraints: const BoxConstraints.tightFor(width: 34, height: 36),
              padding: EdgeInsets.zero,
              onPressed: settings,
              icon: const Icon(Icons.settings_outlined),
            ),
          ],
        ),
        if (l.pendingDraft != null) _DraftBar(l),
        const SizedBox(height: 6),
        _Board(l, weight),
        if (l.steps.count == null)
          const SizedBox(height: 12)
        else
          InkWell(
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const SettingsPage(stepsOnly: true),
              ),
            ),
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Icon(Icons.directions_walk, size: 18, color: c.primary),
                  const SizedBox(width: 6),
                  label('今日${l.steps.count}步', color: c.onSurface),
                ],
              ),
            ),
          ),
        if (!docked) ...[actions, const SizedBox(height: 10)],
        _Records(l, details, openEntry),
        const SizedBox(height: 10),
        Container(
          decoration: surface(
            color: c.surface,
            border: c.primary.withValues(alpha: .36),
          ),
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.auto_awesome, size: 16, color: c.primary),
                  const SizedBox(width: 6),
                  Expanded(child: label('AI 实时建议', size: 15, bold: true)),
                  IconButton(
                    tooltip: '刷新建议',
                    onPressed: busy ? null : refresh,
                    icon: busy
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh, size: 20),
                  ),
                ],
              ),
              Text(advice, style: type(13, color: c.onSurfaceVariant)),
            ],
          ),
        ),
        const SizedBox(height: 10),
      ],
    ),
  );
}

class _Board extends StatelessWidget {
  final Ledger l;
  final VoidCallback tap;
  const _Board(this.l, this.tap);
  void _showDetail(BuildContext context, String message) {
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final allowed = l.todayBudget;
    final withSteps = l.steps.active;
    final exerciseLabel = withSteps ? '手记运动' : '运动消耗';
    final preview = l.estimatedKcal > 0;
    final used = l.eaten + l.estimatedKcal;
    final remaining = l.previewRemaining;
    final scale = math.max(
      1.0,
      MediaQuery.textScalerOf(context).scale(14) / 14,
    );
    final fraction = allowed > 0
        ? used / allowed
        : used > 0
        ? 1.0
        : 0.0;
    return Container(
      decoration: surface(color: c.surface),
      padding: const EdgeInsets.all(12),
      child: SlideDeck(
        name: '顶部看板',
        height: 188 * scale,
        fitPage: true,
        initialPage: l.boardPage,
        onChanged: l.rememberBoard,
        pages: [
          Column(
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: surface(
                  color: c.primaryContainer,
                  radius: 20,
                  shadow: Colors.transparent,
                ),
                child: Column(
                  children: [
                    SizedBox(
                      height: 56 * scale,
                      child: Row(
                        children: [
                          Expanded(
                            flex: 2,
                            child: FittedBox(
                              alignment: Alignment.centerLeft,
                              fit: BoxFit.scaleDown,
                              child: label(
                                '${remaining < 0 ? '已超出' : '剩余可吃'}${preview ? '约' : ''}',
                                size: 16,
                                color: c.primary,
                                bold: true,
                              ),
                            ),
                          ),
                          if (preview)
                            IconButton(
                              tooltip: '预算与暂估明细',
                              onPressed: () => showTableBudget(context, l),
                              icon: const Icon(Icons.info_outline, size: 18),
                            ),
                          const SizedBox(width: 6),
                          Expanded(
                            flex: 3,
                            child: FittedBox(
                              alignment: Alignment.centerRight,
                              fit: BoxFit.scaleDown,
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.baseline,
                                textBaseline: TextBaseline.alphabetic,
                                children: [
                                  RollingCalories(
                                    remaining.abs(),
                                    style: type(
                                      48,
                                      numeric: true,
                                      color: c.primary,
                                      weight: FontWeight.w800,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  label('kcal', size: 12, color: c.primary),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 12),
                    Row(
                      children: [
                        for (final metric in [
                          ('今日预算', allowed),
                          ('已摄入', l.eaten),
                          (exerciseLabel, l.burned),
                        ])
                          Expanded(
                            child: _CalorieMetric(
                              metric.$1,
                              metric.$2,
                              prefix: metric.$1 == exerciseLabel ? '+' : '',
                              color: metric.$1 == exerciseLabel
                                  ? c.primary
                                  : c.onSurface,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              AnimatedCalorieBar(
                fraction: fraction,
                mode: l.style,
                warning: used > allowed,
              ),
              _CalorieScale(
                budget: allowed,
                totalBurned: l.todayTotalBurned,
                withSteps: withSteps,
                deficit: l.targetDeficit,
                showBurned: () => _showDetail(
                  context,
                  '基准消耗 ${l.baseTdee} + $exerciseLabel ${l.todayExerciseKcal}${l.stepKcal > 0 ? ' + 步数额外消耗 ${l.stepKcal}' : ''} = ${l.todayTotalBurned} kcal',
                ),
                showDeficit: () => _showDetail(
                  context,
                  '当前周期 ${l.profile!.days} 天，日均目标缺口为 ${l.targetDeficit} kcal。',
                ),
              ),
            ],
          ),
          _WeightBoard(l, tap),
        ],
      ),
    );
  }
}

class _CalorieMetric extends StatelessWidget {
  final String title, prefix;
  final int value;
  final Color color;
  const _CalorieMetric(
    this.title,
    this.value, {
    this.prefix = '',
    this.color = ink,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        label(title, size: 11),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: RollingCalories(
            value,
            prefix: prefix,
            style: type(
              22,
              numeric: true,
              weight: FontWeight.w700,
              color: color,
            ),
          ),
        ),
      ],
    );
  }
}

class _CalorieScale extends StatelessWidget {
  final bool withSteps;
  final int budget, totalBurned, deficit;
  final VoidCallback showBurned, showDeficit;
  const _CalorieScale({
    required this.withSteps,
    required this.budget,
    required this.totalBurned,
    required this.deficit,
    required this.showBurned,
    required this.showDeficit,
  });

  Widget detail(Widget caption, VoidCallback onTap) => Semantics(
    button: true,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 20),
        child: caption,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final left = '${withSteps ? '全天预计总消耗' : '今日总消耗'}  $totalBurned kcal';
      final right = '目标缺口  $deficit kcal';
      final style = DefaultTextStyle.of(context).style.merge(type(11));
      final preferred = MediaQuery.textScalerOf(context);
      final textWidth = TextPainter.computeWidth(
        text: TextSpan(text: left + right, style: style),
        textDirection: Directionality.of(context),
        textScaler: preferred,
      );
      if (preferred.scale(14) > 18.2) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('0', style: style),
                Text('$budget kcal', style: style),
              ],
            ),
            const SizedBox(height: 6),
            detail(Text(left, style: style), showBurned),
            detail(Text(right, style: style), showDeficit),
          ],
        );
      }
      // Fit the four captions as one type size, keeping the row gap in logical pixels.
      final available = math.max(0.0, bounds.maxWidth - 8);
      final scaler = textWidth > available
          ? TextScaler.linear(preferred.scale(11) / 11 * available / textWidth)
          : preferred;
      Widget caption(String text) =>
          Text(text, style: style, textScaler: scaler, maxLines: 1);
      return Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [caption('0'), caption('$budget kcal')],
          ),
          const SizedBox(height: 5),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              detail(caption(left), showBurned),
              detail(caption(right), showDeficit),
            ],
          ),
        ],
      );
    },
  );
}

class _Track extends StatelessWidget {
  final double value;
  final List<Color> colors;
  const _Track(this.value, {required this.colors});
  @override
  Widget build(BuildContext context) => Container(
    height: 8,
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: const Color(0xfff0f4f8),
      borderRadius: BorderRadius.circular(99),
    ),
    child: Align(
      alignment: Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: value.clamp(0.0, 1.0),
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(colors: colors),
            borderRadius: BorderRadius.circular(99),
          ),
          child: const SizedBox.expand(),
        ),
      ),
    ),
  );
}

class _Ends extends StatelessWidget {
  final String left, right;
  const _Ends(this.left, this.right);
  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    children: [
      Flexible(child: label(left, size: 11)),
      Flexible(child: label(right, size: 11)),
    ],
  );
}

class _WeightBoard extends StatelessWidget {
  final Ledger l;
  final VoidCallback edit;
  const _WeightBoard(this.l, this.edit);
  @override
  Widget build(BuildContext context) {
    final p = l.profile!, c = Theme.of(context).colorScheme;
    final lost = p.start - l.kg;
    final time = p.days == 1
        ? 1.0
        : ((l.dayNumber - 1) / (p.days - 1)).clamp(0.0, 1.0);
    return Column(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        InkWell(
          onTap: edit,
          borderRadius: BorderRadius.circular(20),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: surface(
              color: c.primaryContainer,
              radius: 20,
              shadow: Colors.transparent,
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: FittedBox(
                        alignment: Alignment.centerLeft,
                        fit: BoxFit.scaleDown,
                        child: Row(
                          children: [
                            label('当前体重', color: c.primary),
                            const SizedBox(width: 4),
                            Text(
                              l.kg.toStringAsFixed(1),
                              style: type(
                                32,
                                numeric: true,
                                color: c.primary,
                                weight: FontWeight.w800,
                              ),
                            ),
                            label(' kg', color: c.primary),
                            Icon(Icons.edit, size: 12, color: c.primary),
                          ],
                        ),
                      ),
                    ),
                    Flexible(
                      child: label(
                        '${lost >= 0 ? '已减' : '已增'} ${lost.abs().toStringAsFixed(1)} kg',
                        size: 11,
                        color: c.primary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 7),
                _Track(
                  lost / (p.start - p.target),
                  colors: [c.tertiary, c.secondary],
                ),
                const SizedBox(height: 4),
                _Ends(
                  '起点 ${p.start.toStringAsFixed(1)} kg',
                  '目标 ${p.target.toStringAsFixed(1)} kg',
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 14),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Align(
                  alignment: Alignment(time * 2 - 1, 0),
                  child: pill(
                    label('第 ${l.dayNumber} 天', size: 10, color: c.onPrimary),
                    c.primary,
                    x: 6,
                    y: 1,
                  ),
                ),
                const SizedBox(height: 4),
                _Track(time, colors: [c.primaryContainer, c.primary]),
                const SizedBox(height: 4),
                _Ends('第 1 天', '第 ${p.days} 天'),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _Meal extends StatelessWidget {
  final String meal;
  final Ledger l;
  final VoidCallback tap;
  const _Meal(this.meal, this.l, this.tap);
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme,
        items = l.forMeal(meal),
        empty = items.isEmpty;
    final warning =
        items.any((i) => i['warning'] == 1) ||
        sumCalories(items) > l.todayBudget;
    final muted = c.onSurfaceVariant;
    final latest = latestMealComment(items);
    final comment = latest.isEmpty
        ? '已记入今日${meal == '运动' ? '运动' : '饮食'}'
        : latest;
    final fill = empty
        ? c.brightness == Brightness.dark
              ? c.surfaceContainerHigh
              : const Color(0xfff0f4f8)
        : warning
        ? c.brightness == Brightness.dark
              ? c.errorContainer
              : const Color(0xffffeee2)
        : c.primaryContainer;
    return InkWell(
      onTap: tap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        constraints: BoxConstraints(minHeight: empty ? 80 : 96),
        decoration: surface(radius: 20, color: fill),
        child: Stack(
          children: [
            if (!empty && warning)
              Positioned(
                left: 0,
                top: 12,
                bottom: 12,
                width: 3,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: const Color(0xff8b4c00),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: empty
                  ? Center(child: label('+ 记录$meal', color: muted))
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Row(
                          children: [
                            label(meal, size: 15, bold: true),
                            Expanded(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerRight,
                                child: Text(
                                  '${sumCalories(items)}',
                                  style: type(
                                    24,
                                    numeric: true,
                                    weight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ),
                            label(' kcal', size: 11, color: muted),
                          ],
                        ),
                        Text(
                          items.map((e) => e['name']).join('、'),
                          style: type(11, color: muted),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          String.fromCharCodes(comment.runes.take(15)),
                          style: type(
                            11,
                            color: warning ? c.onErrorContainer : muted,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ActionCard extends StatelessWidget {
  final bool consult;
  final OpenEntry open;
  const _ActionCard(this.consult, this.open);
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme,
        fg = consult ? c.primary : Colors.white;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: surface(
        color: c.surface,
        gradient: consult
            ? null
            : LinearGradient(
                colors: c.brightness == Brightness.dark
                    ? [c.secondaryContainer, c.primaryContainer]
                    : [c.secondary, c.primary],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(
            builder: (context, box) {
              final style = type(
                15,
                weight: FontWeight.w700,
                color: consult ? c.onSurface : Colors.white,
              );
              final scaler = MediaQuery.textScalerOf(context);
              final width = TextPainter.computeWidth(
                text: TextSpan(
                  text: '我吃了 / 做了',
                  style: DefaultTextStyle.of(context).style.merge(style),
                ),
                textDirection: Directionality.of(context),
                textScaler: scaler,
              );
              return Text(
                consult ? '我想吃 / 做' : '我吃了 / 做了',
                style: style,
                maxLines: 1,
                textScaler: width <= box.maxWidth
                    ? scaler
                    : TextScaler.linear(
                        scaler.scale(15) / 15 * (box.maxWidth - 1) / width,
                      ),
              );
            },
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              for (final photo in [false, true]) ...[
                if (photo) const SizedBox(width: 4),
                Expanded(
                  child: Material(
                    color: consult
                        ? c.primaryContainer
                        : Colors.black.withValues(alpha: .13),
                    borderRadius: BorderRadius.circular(16),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () => open(consult: consult, photo: photo),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: 8,
                          horizontal: 2,
                        ),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                photo
                                    ? Icons.photo_camera_outlined
                                    : Icons.edit_outlined,
                                color: fg,
                                size: 15,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                photo ? '拍照' : '文字',
                                style: type(
                                  13,
                                  color: fg,
                                  weight: FontWeight.w700,
                                ),
                                semanticsLabel:
                                    '${consult ? '只咨询' : '个人记录'}，${photo ? '拍照' : '文字'}',
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _Records extends StatelessWidget {
  final Ledger l;
  final ValueChanged<String> details;
  final OpenEntry open;
  const _Records(this.l, this.details, this.open);
  @override
  Widget build(BuildContext context) {
    final exercise = l.forMeal('运动'), snacks = l.forMeal('零食');
    final c = Theme.of(context).colorScheme;
    final snackCount = snacks.map((row) => row['created']).toSet().length;
    final scale = math.max(
      1.0,
      MediaQuery.textScalerOf(context).scale(14) / 14,
    );
    if (scale > 1.3) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final m in categories)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _Meal(
                m,
                l,
                () => l.forMeal(m).isEmpty ? open(category: m) : details(m),
              ),
            ),
          TextButton(
            onPressed: () => open(category: '零食'),
            child: const Text('添加零食'),
          ),
          TextButton(
            onPressed: () => open(category: '运动'),
            child: const Text('添加运动'),
          ),
        ],
      );
    }
    return SlideDeck(
      name: '今日记录',
      height: (286 + (exercise.isEmpty ? 0 : 54)) * scale,
      pages: [
        Column(
          children: [
            for (final pair in [regularMeals.take(2), regularMeals.skip(2)])
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final m in pair) ...[
                        if (m != pair.first) const SizedBox(width: 8),
                        Expanded(
                          child: _Meal(
                            m,
                            l,
                            () => l.forMeal(m).isEmpty
                                ? open(category: m)
                                : details(m),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            Material(
              color: c.secondaryContainer,
              borderRadius: BorderRadius.circular(20),
              child: ListTile(
                contentPadding: const EdgeInsets.only(left: 14, right: 6),
                leading: Icon(
                  Icons.cookie_outlined,
                  color: c.onSecondaryContainer,
                ),
                title: label('零食', size: 15, bold: true),
                subtitle: Text(
                  snacks.isEmpty
                      ? '今天还没有记录'
                      : '$snackCount 次 · ${sumCalories(snacks)} kcal',
                ),
                onTap: snacks.isEmpty
                    ? () => open(category: '零食')
                    : () => details('零食'),
                trailing: IconButton(
                  tooltip: '添加零食',
                  icon: const Icon(Icons.add_circle_outline),
                  onPressed: () => open(category: '零食'),
                ),
              ),
            ),
            if (exercise.isNotEmpty) const SizedBox(height: 6),
            if (exercise.isNotEmpty)
              InkWell(
                onTap: () => details('运动'),
                borderRadius: BorderRadius.circular(99),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 48),
                  decoration: surface(radius: 99, color: c.surface),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.directions_run, color: c.primary, size: 16),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '${exercise.map((e) => e['name']).join('、')} · 消耗 ${l.burned} kcal',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: type(13, color: c.primary),
                        ),
                      ),
                      const Icon(Icons.chevron_right, size: 16),
                    ],
                  ),
                ),
              ),
          ],
        ),
        Container(
          decoration: surface(color: c.surface),
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              Row(
                children: [
                  Icon(Icons.directions_run, color: c.primary, size: 16),
                  const SizedBox(width: 4),
                  Expanded(child: label('今日运动 · 共消耗', size: 15, bold: true)),
                  Text(
                    '${l.burned}',
                    style: type(
                      22,
                      numeric: true,
                      color: c.primary,
                      weight: FontWeight.w800,
                    ),
                  ),
                  label(' kcal', size: 11),
                ],
              ),
              if (exercise.isEmpty)
                Expanded(
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        label('今天还没有运动记录', color: const Color(0xff717783)),
                        TextButton(
                          onPressed: () => open(category: '运动'),
                          child: const Text('+ 记录运动'),
                        ),
                      ],
                    ),
                  ),
                )
              else
                Expanded(child: _ExerciseList(l, exercise)),
            ],
          ),
        ),
      ],
    );
  }
}

class _ExerciseList extends StatelessWidget {
  final Ledger ledger;
  final List<RowData> rows;
  const _ExerciseList(this.ledger, this.rows);
  Future<void> manage(BuildContext context, RowData row) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text(row['name'] as String)),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('编辑运动'),
              onTap: () => Navigator.pop(ctx, 'edit'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('删除运动'),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!context.mounted) return;
    if (action == 'edit') {
      final updated = await itemDialog(context, row: row, exercise: true);
      if (updated != null) {
        await ledger.edit(row, updated);
      }
    }
    if (context.mounted &&
        action == 'delete' &&
        await confirm(context, '删除运动', '删除后将更新今日运动消耗。', '删除')) {
      await ledger.remove(row);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final maxKcal = rows.fold<int>(
      300,
      (max, row) => math.max(max, row['kcal'] as int),
    );
    return ListView.separated(
      primary: false,
      padding: const EdgeInsets.only(top: 8),
      itemCount: rows.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final row = rows[index],
            kcal = row['kcal'] as int,
            minutes = row['duration_minutes'];
        final original = row['name'] as String;
        final name = minutes == null
            ? original
            : original
                  .replaceFirst(
                    RegExp(
                      r'\s*\d+\s*(?:分钟|分鐘|min(?:utes?)?)\s*$',
                      caseSensitive: false,
                    ),
                    '',
                  )
                  .trim();
        return InkWell(
          onTap: () => manage(context, row),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        name.isEmpty ? original : name,
                        overflow: TextOverflow.ellipsis,
                        style: type(14, weight: FontWeight.w600),
                      ),
                    ),
                    label(minutes == null ? '时长未记' : '$minutes 分钟', size: 11),
                    const SizedBox(width: 8),
                    Text(
                      '$kcal',
                      style: type(22, numeric: true, weight: FontWeight.w700),
                    ),
                    label(' kcal', size: 11),
                  ],
                ),
                const SizedBox(height: 4),
                _Track(kcal / maxKcal, colors: [c.tertiary, c.secondary]),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _DraftBar extends StatelessWidget {
  final Ledger ledger;
  const _DraftBar(this.ledger);
  @override
  Widget build(BuildContext context) {
    final draft = ledger.pendingDraft;
    if (draft == null) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    final title = draft.mode == 'consult'
        ? '待查看AI建议'
        : '待确认草稿：${draft.selectedMealType}';
    return Container(
      padding: const EdgeInsets.only(left: 12),
      margin: const EdgeInsets.only(top: 8),
      decoration: surface(radius: 16, color: colors.primaryContainer),
      child: Row(
        children: [
          Icon(Icons.edit_note_rounded, color: colors.primary, size: 20),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '$title · ${draft.summary} · ${draft.totalKcal} kcal',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: type(12),
            ),
          ),
          TextButton(
            onPressed: () => openComposer(context, restore: draft),
            child: const Text('继续'),
          ),
          IconButton(
            tooltip: '清除草稿',

            icon: const Icon(Icons.close, size: 16),
            onPressed: () async {
              try {
                await ledger.discardDraft(draft);
              } catch (e) {
                if (context.mounted) notice(context, '草稿清除失败');
              }
            },
          ),
        ],
      ),
    );
  }
}
