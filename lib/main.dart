import 'dart:async';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';
import 'about.dart';
import 'services/update_service.dart';
import 'dashboard.dart';
import 'database.dart';
import 'entry_sheet.dart';
import 'history.dart';
import 'ledger.dart';
import 'profiles.dart';
import 'settings.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final l = Ledger(await LocalDb.open());
  await l.init();
  runApp(PureDeficit(ledger: l));
}

class PureDeficit extends StatelessWidget {
  final Ledger ledger;
  const PureDeficit({super.key, required this.ledger});
  @override
  Widget build(BuildContext c) => MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: ledger),
      ChangeNotifierProvider(create: (_) => UpdateService()),
    ],
    child: Consumer<Ledger>(
      builder: (c, l, _) => MaterialApp(
        title: '轻缺口',
        debugShowCheckedModeBanner: false,
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: l.style.theme,
        themeAnimationDuration: const Duration(milliseconds: 300),
        home: const Landing(),
      ),
    ),
  );
}

class Landing extends StatefulWidget {
  const Landing({super.key});
  @override
  State<Landing> createState() => _LandingState();
}

class _LandingState extends State<Landing> {
  (int, String, int)? _queuedPlan;
  String? prompted;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ledger = context.watch<Ledger>();
    final updates = context.watch<UpdateService?>();
    if (updates != null &&
        updates.unread &&
        prompted != updates.latest?.version.toString() &&
        ModalRoute.isCurrentOf(context) == true) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            updates.unread &&
            prompted != updates.latest?.version.toString() &&
            ModalRoute.of(context)?.isCurrent == true) {
          prompted = updates.latest?.version.toString();
          unawaited(showUpdatePrompt(context, updates));
        }
      });
    }
    final pending = ModalRoute.isCurrentOf(context) == true
        ? ledger.pendingPlanAdvice
        : null;
    if (pending == _queuedPlan) return;
    _queuedPlan = pending;
    if (pending == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          ModalRoute.of(context)?.isCurrent == true &&
          ledger.pendingPlanAdvice == pending) {
        unawaited(ledger.refreshChangedPlan());
      }
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(context.read<UpdateService?>()?.check());
        recoverComposer(context);
      }
    });
  }

  String localAdvice(Ledger l) {
    final next = l.style == Style.calm
        ? '今天安排舒缓，可以按日常节奏用餐。'
        : l.style == Style.fire
        ? '训练前后留出用餐时间，记录运动消耗后，剩余可吃额度会相应增加。'
        : '轻量活动可按体感安排，运动后再记下时长与消耗。';
    return '本地建议 · ${l.remaining >= 0 ? '剩余 ${l.remaining} kcal' : '已超出今日预算 ${-l.remaining} kcal'}。$next';
  }

  Future<void> refresh() async {
    try {
      await context.read<Ledger>().refreshAdviceManually();
    } catch (e) {
      if (mounted) {
        notice(context, '刷新失败：${friendly(e)}');
      }
    }
  }

  Future<void> settings() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const SettingsPage()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.watch<Ledger>();
    if (l.profile == null) {
      return ProfileForm(settings: settings);
    }
    return Dashboard(
      settings: settings,
      history: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const HistoryPage()),
      ),
      weight: () => recordWeight(context),
      refresh: refresh,
      details: (m) => showDetails(context, m),
      styleChanged: (style) async {
        if (style == l.style) return;
        HapticFeedback.lightImpact();
        await l.setStyle(style);
      },
      openEntry:
          ({bool consult = false, bool photo = false, String? category}) =>
              openComposer(
                context,
                consult: consult,
                photo: photo,
                category: category,
              ),
      advice: l.visibleAdvice.isNotEmpty
          ? l.visibleAdvice
          : l.adviceBusy
          ? '正在根据当前账本更新「${l.style.label}」建议…'
          : localAdvice(l),
      busy: l.adviceRequestInFlight,
    );
  }
}
