import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:sqflite/sqflite.dart';
import 'dart:io';
import 'dart:typed_data';
import 'ai.dart';
import 'ai_draft.dart';
import 'daily_advice.dart';
import 'database.dart';
import 'domain.dart';
import 'food_library.dart';
import 'theme.dart';

class Ledger extends ChangeNotifier with WidgetsBindingObserver {
  final LocalDb store;
  final DateTime Function() _now;
  Ledger(this.store, {DateTime Function() now = DateTime.now})
    : _now = now,
      date = logicalDate(now());
  List<Plan> profiles = [];
  Plan? profile;
  String date;
  double kg = 0;
  Style style = Style.light;
  List<RowData> entries = [];
  Timer? _timer;
  Timer? _adviceTimer;
  bool _disposed = false;
  int boardPage = 0;
  Future<void> rememberBoard(int page) async {
    boardPage = page;
    await store.setPref('board_page', page.toString());
  }

  final _drafts = <int, PendingAiDraft>{};
  Future<void> _draftWrite = Future.value();
  PendingAiDraft? get pendingDraft => _drafts[profile?.id];
  Future<void> get draftSaved => _draftWrite;
  Future<Estimate> estimate(String mode, String note, Uint8List? photo) =>
      AiService.estimate(store, mode, snapshot(), note: note, photo: photo);

  Future<void> _setDraft(int owner, PendingAiDraft? value) {
    final previous = _drafts[owner];
    if (value == null) {
      _drafts.remove(owner);
    } else {
      _drafts[owner] = value;
    }
    // Serialize rapid edits so an older snapshot cannot overwrite a newer one.
    _draftWrite = _draftWrite.catchError((Object _) {}).then((_) async {
      try {
        await DraftStorage.write(owner, value);
      } catch (_) {
        if (value == null && previous != null && !_drafts.containsKey(owner)) {
          _drafts[owner] = previous;
          notifyListeners();
        }
        rethrow;
      }
      if (previous?.imagePath != value?.imagePath &&
          !_drafts.values.any((d) => d.imagePath == previous?.imagePath)) {
        await DraftStorage.release(previous?.imagePath);
      }
    });
    notifyListeners();
    return _draftWrite;
  }

  Future<void> keepDraft(PendingAiDraft draft) => _setDraft(draft.owner, draft);
  Future<void> discardDraft(PendingAiDraft draft) async {
    if (_drafts[draft.owner]?.id == draft.id) {
      await _setDraft(draft.owner, null);
    }
  }

  Future<void> restoreDrafts() async {
    _drafts.addAll(await DraftStorage.load());
    for (final draft in _drafts.values.toList()) {
      if (await store.pref('confirmed_ai_${draft.owner}') == draft.id) {
        await discardDraft(draft);
      }
    }
    final dir = await DraftStorage.directory();
    await for (final file in dir.list()) {
      if (file is File &&
          !_drafts.values.any((d) => d.imagePath == file.path)) {
        await DraftStorage.release(file.path);
      }
    }
  }

  Future<void> confirmDraft(PendingAiDraft draft) async {
    if (profile?.id != draft.owner) throw const FormatException('角色已切换');
    await _commit(
      draft.items,
      draft.selectedMealType,
      draft.result.comment,
      draft.result.warning,
      draftId: draft.id,
      nextMealAdvice: draft.mode == 'log' ? draft.result.advice.trim() : null,
      draftPlan: draft.advicePlan,
    );
    await discardDraft(draft);
  }

  int _revision = 0;
  static const _dayWhere = 'profile_id=? AND logical_date=?';
  DailyAdvice _dailyAdvice = const DailyAdvice();
  int _adviceRevision = 0;
  String visibleAdvice = '';
  final _inFlight = <(int, String, int)>{};
  DateTime? _lastManualTap;
  bool get adviceBusy =>
      _inFlight.contains((profile?.id, date, _dailyAdvice.planRevision));
  (int, String, int)? get pendingPlanAdvice =>
      profile != null && _dailyAdvice.planPending
      ? (profile!.id, date, _dailyAdvice.planRevision)
      : null;

  Future<void> refreshChangedPlan() => _autoAdvice(AdviceTrigger.planChange);

  Future<void> _autoAdvice(AdviceTrigger trigger) async {
    try {
      await _refreshAdvice(trigger);
    } catch (_) {
      // Keep displaying the saved advice when an automatic request fails.
    }
  }

  Future<void> refreshAdviceManually() async {
    if (date != logicalDate(_now())) await reload();
    await _refreshAdvice(AdviceTrigger.manual);
  }

  Future<void> _refreshAdvice(AdviceTrigger trigger) async {
    if (_disposed || profile == null || date != logicalDate(_now())) return;
    final now = _now(), owner = profile!.id, day = date, mode = style;
    final data = adviceDataSignature(entries, profile!, kg),
        saved = _dailyAdvice;
    if (!saved.allows(trigger, mode, data, now)) return;
    if (trigger == AdviceTrigger.clock &&
        _inFlight.any((key) => key.$1 == owner)) {
      return;
    }
    if (trigger == AdviceTrigger.manual &&
        _lastManualTap != null &&
        now.difference(_lastManualTap!) < const Duration(seconds: 3)) {
      return;
    }
    final request = (owner, day, saved.planRevision);
    if (!_inFlight.add(request)) return;
    if (trigger == AdviceTrigger.manual) _lastManualTap = now;
    notifyListeners();
    try {
      final row = (await store.db.query(
        'days',
        where: _dayWhere,
        whereArgs: [owner, day],
      )).firstOrNull;
      if (row == null) return;
      final persisted = DailyAdvice.fromRow(row);
      if (persisted.planRevision != saved.planRevision ||
          !persisted.allows(trigger, mode, data, now)) {
        return;
      }
      if (trigger == AdviceTrigger.clock && persisted.lastRefresh == null) {
        // A fresh day at 04:00 can follow a request only seconds earlier.
        final recent = await store.db.query(
          'days',
          columns: ['profile_id'],
          where: 'profile_id=? AND lastAutoRefreshAt>?',
          whereArgs: [
            owner,
            now.subtract(DailyAdvice.cooldown).millisecondsSinceEpoch,
          ],
          limit: 1,
        );
        if (recent.isNotEmpty) return;
      }
      final localSnapshot = trigger == AdviceTrigger.clock
          ? await store.pref('local_reuse_clock_$owner')
          : null;
      if (_disposed ||
          profile?.id != owner ||
          date != day ||
          (style != mode && !persisted.planPending) ||
          _dailyAdvice.planRevision != saved.planRevision) {
        return;
      }
      final requestData = adviceDataSignature(entries, profile!, kg);
      // A clock tick after a local reuse must not request advice for that snapshot.
      if (localSnapshot == '$day/$requestData') return;
      final requestStyle = style;
      final String result;
      try {
        result = await AiService.refreshAdvice(store, snapshot());
      } on ApiUnavailable {
        if (persisted.planPending) {
          await _finishAdvice(owner, day, persisted, {'planAdvicePending': 0});
        }
        rethrow;
      } catch (_) {
        await _finishAdvice(owner, day, persisted, {
          'lastAutoRefreshAt': _now().millisecondsSinceEpoch,
          'planAdvicePending': 0,
        });
        rethrow;
      }
      await _finishAdvice(
        owner,
        day,
        persisted,
        persisted.updated(requestStyle, result, requestData, _now()),
      );
    } finally {
      _inFlight.remove(request);
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _finishAdvice(
    int owner,
    String day,
    DailyAdvice saved,
    RowData update,
  ) async {
    if (_disposed) return;
    final key = [owner, day];
    final latest = await store.db.transaction((tx) async {
      final row = (await tx.query(
        'days',
        where: _dayWhere,
        whereArgs: key,
      )).firstOrNull;
      if (row == null) return null;
      final current = DailyAdvice.fromRow(row);
      // A slow response for a superseded plan must never fill its replacement's cache.
      if (current.planRevision != saved.planRevision) return null;
      // A confirmed log may already have provided newer advice during the request.
      if (current.planPending != saved.planPending ||
          current.lastRefresh != saved.lastRefresh ||
          current.signature != saved.signature ||
          !mapEquals(current.byStyle, saved.byStyle)) {
        return current;
      }
      await tx.update('days', update, where: _dayWhere, whereArgs: key);
      return DailyAdvice.fromRow({...row, ...update});
    });
    if (!_disposed &&
        latest != null &&
        profile?.id == owner &&
        date == day &&
        latest.planRevision == _dailyAdvice.planRevision) {
      _adviceRevision++;
      _showAdvice(latest, style, visibleAdvice);
    }
  }

  void _showAdvice(DailyAdvice advice, Style mode, String previous) {
    _dailyAdvice = advice;
    visibleAdvice =
        advice.byStyle[mode.name] ??
        (advice.byStyle.containsValue(previous)
            ? previous
            : advice.byStyle.values.lastOrNull) ??
        '';
  }

  int get eaten => sumCalories(entries.where((e) => e['category'] != '运动'));
  int get burned => sumCalories(entries.where((e) => e['category'] == '运动'));
  int get todayIntakeKcal => eaten;
  int get todayExerciseKcal => burned;
  int get baseTdee => profile!.baseTdee(kg);
  int get todayTotalBurned => baseTdee + todayExerciseKcal;
  int get targetDeficit => profile!.deficit;
  int get todayBudget => math.max(0, todayTotalBurned - targetDeficit);
  int get remainingKcal => todayBudget - todayIntakeKcal;
  int get budget => profile!.budget(kg);
  int get remaining => remainingKcal;
  int get dayNumber => calendarDays(profile!.began, date) + 1;
  List<RowData> forMeal(String meal) =>
      entries.where((e) => e['category'] == meal).toList();
  Future<void> init() async {
    await restoreDrafts();
    await reload();
    WidgetsBinding.instance.addObserver(this);
    _scheduleBoundary();
    unawaited(_autoAdvice(AdviceTrigger.clock));
  }

  void _scheduleBoundary() {
    _timer?.cancel();
    _adviceTimer?.cancel();
    final now = _now();
    final next = DateTime(
      now.year,
      now.month,
      now.day + (now.hour >= 4 ? 1 : 0),
      4,
    );
    _timer = Timer(next.difference(now), () {
      unawaited(checkDate());
      _scheduleBoundary();
    });
    _adviceTimer = Timer.periodic(DailyAdvice.cooldown, (_) => checkDate());
  }

  Future<void> checkDate() async {
    if (date != logicalDate(_now())) {
      await reload();
    }
    await _autoAdvice(AdviceTrigger.clock);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(checkDate());
      _scheduleBoundary();
    } else {
      _timer?.cancel();
      _adviceTimer?.cancel();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _adviceTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> reload() async {
    final revision = ++_revision, adviceRevision = _adviceRevision;
    final now = logicalDate(_now());
    final people = (await store.db.query(
      'profiles',
      orderBy: 'id',
    )).map(Plan.new).toList();
    final savedPage = await store.pref('board_page');
    final active = await store.pref('active');
    final p =
        people.where((p) => p.id.toString() == active).firstOrNull ??
        people.firstOrNull;
    var weight = 0.0;
    var mode = Style.light;
    var advice = const DailyAdvice();
    List<RowData> logs = [];
    if (p != null) {
      final db = store.db;
      final key = [p.id, now];
      final w = await db.query(
        'weights',
        where: 'profile_id=? AND logical_date<=?',
        whereArgs: key,
        orderBy: 'logical_date DESC',
        limit: 1,
      );
      weight = w.isEmpty ? p.start : number(w.first, 'kg');
      if (revision != _revision) {
        return;
      }
      final budgetFields = {
        'budget': p.budget(weight),
        'base': p.baseTdee(weight),
      };
      final d = await db.transaction((tx) async {
        final updated = await tx.update(
          'days',
          budgetFields,
          where: _dayWhere,
          whereArgs: key,
        );
        if (updated == 0) {
          await tx.insert('days', {
            'profile_id': p.id,
            'logical_date': now,
            'style': Style.light.name,
            ...budgetFields,
          });
        }
        final row = (await tx.query(
          'days',
          where: _dayWhere,
          whereArgs: key,
        )).single;
        final oldSignature = row['lastAdviceDataSignature'] as String?;
        final upgraded = upgradeAdviceSignature(oldSignature, p, weight);
        if (upgraded == oldSignature) return row;
        final update = {'lastAdviceDataSignature': upgraded};
        await tx.update('days', update, where: _dayWhere, whereArgs: key);
        return {...row, ...update};
      });
      mode = Style.values.byName(d['style'] as String);
      advice = DailyAdvice.fromRow(d);
      logs = await db.query(
        'entries',
        where: 'profile_id=? AND logical_date=?',
        whereArgs: key,
        orderBy: 'id',
      );
    }
    if (_disposed || revision != _revision) {
      return;
    }
    boardPage = savedPage == '1' ? 1 : 0;
    final sameDay = p?.id == profile?.id && now == date;
    if (!sameDay) {
      ++_styleChange;
      _pendingStyle = null;
    }
    // A request can finish while this reload is reading entries.
    _showAdvice(
      sameDay &&
              adviceRevision != _adviceRevision &&
              _dailyAdvice.planRevision >= advice.planRevision
          ? _dailyAdvice
          : advice,
      mode,
      sameDay ? visibleAdvice : '',
    );
    profiles = people;
    profile = p;
    kg = weight;
    style = mode;
    entries = logs;
    date = now;
    notifyListeners();
  }

  Future<void> saveProfile(RowData values, double weight, {int? id}) async {
    final creating = id == null, day = logicalDate(_now());
    await store.db.transaction((tx) async {
      if (id == null) {
        id = await tx.insert('profiles', values);
      } else {
        final row = (await tx.query(
          'profiles',
          where: 'id=?',
          whereArgs: [id],
        )).single;
        final previous = Plan(row), next = Plan({...row, ...values});
        final weights = await tx.query(
          'weights',
          columns: ['kg'],
          where: 'profile_id=? AND logical_date<=?',
          whereArgs: [id, day],
          orderBy: 'logical_date DESC',
          limit: 1,
        );
        final oldWeight = weights.isEmpty
            ? previous.start
            : number(weights.first, 'kg');
        if (advicePlanKey(previous, oldWeight) != advicePlanKey(next, weight)) {
          final base = next.baseTdee(weight), budget = next.budget(weight);
          final updated = await tx.rawUpdate(
            '''
            UPDATE days SET budget=?, base=?, adviceByStyleJson='{}',
              lastAdviceDataSignature=NULL, planAdviceRevision=planAdviceRevision+1,
              planAdvicePending=1 WHERE $_dayWhere
          ''',
            [budget, base, id, day],
          );
          if (updated == 0) {
            await tx.insert('days', {
              'profile_id': id,
              'logical_date': day,
              'style': Style.light.name,
              'budget': budget,
              'base': base,
              'planAdviceRevision': 1,
              'planAdvicePending': 1,
            });
          }
        }
        await tx.update('profiles', values, where: 'id=?', whereArgs: [id]);
      }
      await tx.insert('weights', {
        'profile_id': id,
        'logical_date': day,
        'kg': weight,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await tx.insert('prefs', {
        'key': 'active',
        'value': '$id',
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
    await reload();
    if (creating && profile?.id == id) {
      unawaited(_autoAdvice(AdviceTrigger.profile));
    }
  }

  Future<void> select(int id) async {
    final oldId = profile?.id;
    await store.setPref('active', '$id');
    await reload();
    if (profile?.id == id && id != oldId) {
      unawaited(_autoAdvice(AdviceTrigger.profile));
    }
  }

  int _styleChange = 0;
  Style? _pendingStyle;
  Future<void> setStyle(Style value) async {
    if (date != logicalDate(_now())) await reload();
    if (profile == null || (_pendingStyle ?? style) == value) return;
    final owner = profile!.id, day = date, change = ++_styleChange;
    _pendingStyle = value;
    try {
      await store.db.update(
        'days',
        {'style': value.name},
        where: _dayWhere,
        whereArgs: [owner, day],
      );
      if (change != _styleChange) return;
      await reload();
      if (change == _styleChange &&
          profile?.id == owner &&
          date == day &&
          style == value) {
        await _autoAdvice(AdviceTrigger.style);
      }
    } finally {
      if (change == _styleChange) _pendingStyle = null;
    }
  }

  Future<void> weight(double value) async {
    await store.db.insert('weights', {
      'profile_id': profile!.id,
      'logical_date': logicalDate(_now()),
      'kg': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    await reload();
  }

  Future<void> add(
    List<RowData> items,
    String category,
    String comment,
    bool warning,
  ) async {
    await _commit(items, category, comment, warning);
  }

  Future<void> quickAdd(Map<int, double> quantities, String meal) async {
    if (!meals.contains(meal) || quantities.isEmpty) {
      throw const FormatException('请选择食物和餐次');
    }
    await _commit([], meal, '', false, picks: Map.of(quantities));
  }

  Future<List<MealLog>> getRecentReusableMeals({
    required int profileId,
    String? mealType,
    int days = 30,
  }) => store.getRecentReusableMeals(
    profileId: profileId,
    mealType: mealType,
    days: days,
    currentLogicalDate: logicalDate(_now()),
  );

  Future<MealLog?> getLatestSameMeal({
    required int profileId,
    required String mealType,
    required String currentLogicalDate,
  }) => store.getLatestSameMeal(
    profileId: profileId,
    mealType: mealType,
    currentLogicalDate: currentLogicalDate,
  );

  Future<void> reuseMealLog({
    required MealLog source,
    required String targetMealType,
    List<MealItem>? editedItems,
    int? editedTotalKcal,
  }) async {
    if (source.profileId != profile?.id ||
        !meals.contains(targetMealType) ||
        source.lastLogicalDate.compareTo(logicalDate(_now())) >= 0) {
      throw const FormatException('请选择当前角色的历史用餐记录和目标餐次');
    }
    final items = [
      for (final item in editedItems ?? source.items)
        {'name': item['name'], 'kcal': item['kcal']},
    ];
    if (items.isEmpty ||
        (editedTotalKcal != null && editedTotalKcal != sumCalories(items))) {
      throw const FormatException('请核对食物清单与合计热量');
    }
    final path = source.imagePath;
    await _commit(
      items,
      targetMealType,
      source.comment,
      source.warning,
      localReuse: true,
      imagePath: path != null && File(path).existsSync() ? path : null,
    );
    try {
      await HapticFeedback.lightImpact();
    } on Exception {
      // The meal is already committed even if the device cannot vibrate.
    }
  }

  Future<void> _commit(
    List<RowData> items,
    String category,
    String comment,
    bool warning, {
    Map<int, double>? picks,
    bool localReuse = false,
    String? imagePath,
    String? draftId,
    String? nextMealAdvice,
    String? draftPlan,
  }) async {
    final now = _now(), id = profile!.id;
    final day = logicalDate(now), key = [id, day];
    final plan = profile!, weight = kg;
    final planRevision = day == date ? _dailyAdvice.planRevision : 0;
    final dayBudget = plan.budget(weight), dayBase = plan.baseTdee(weight);
    await store.db.transaction((tx) async {
      if (draftId != null) {
        final key = 'confirmed_ai_$id';
        final receipt = await tx.query(
          'prefs',
          where: 'key=?',
          whereArgs: [key],
        );
        if (receipt.firstOrNull?['value'] == draftId) return;
        await tx.insert('prefs', {
          'key': key,
          'value': draftId,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      final logs = picks == null
          ? items
          : await FoodLibrary.use(tx, picks, now);
      final counted = <String>{};
      for (final i in logs) {
        final itemId = await tx.insert(logTable(category), {
          'name': i['name'],
          'kcal': i['kcal'],
          'profile_id': id,
          'logical_date': day,
          'created': now.toIso8601String(),
          'category': category,
          'comment': comment,
          'warning': warning ? 1 : 0,
          if (category == '运动')
            'duration_minutes':
                i['duration_minutes'] ?? minutesIn(i['name'] as String),
        });
        if (imagePath != null) {
          await tx.insert('prefs', {
            'key': 'meal_image:$id:$itemId:${now.toIso8601String()}',
            'value': imagePath,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        if (category != '运动' &&
            i['ai'] == true &&
            counted.add(foodKey(i['name'] as String))) {
          await FoodLibrary.recognized(tx, i, now);
        }
      }
      if (localReuse) {
        final records = await tx.query(
          'entries',
          columns: ['category', 'kcal', 'created'],
          where: _dayWhere,
          whereArgs: key,
        );
        await tx.insert('prefs', {
          'key': 'local_reuse_clock_$id',
          'value': '$day/${adviceDataSignature(records, plan, weight)}',
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      if (nextMealAdvice != null && nextMealAdvice.isNotEmpty) {
        // A draft can be confirmed after the 04:00 boundary.
        await tx.insert('days', {
          'profile_id': id,
          'logical_date': day,
          'style': Style.light.name,
          'budget': dayBudget,
          'base': dayBase,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        final row = (await tx.query(
          'days',
          where: _dayWhere,
          whereArgs: key,
        )).single;
        final cache = DailyAdvice.fromRow(row);
        // The entries still count when a restored draft's advice belongs to an older plan.
        final samePlan = draftPlan == null
            ? cache.planRevision == 0
            : draftPlan == advicePlanKey(plan, weight);
        if (cache.planPending ||
            cache.planRevision != planRevision ||
            !samePlan) {
          return;
        }
        final records = await tx.query(
          'entries',
          columns: ['category', 'kcal', 'created'],
          where: _dayWhere,
          whereArgs: key,
        );
        await tx.update(
          'days',
          cache.updated(
            Style.values.byName(row['style'] as String),
            nextMealAdvice,
            adviceDataSignature(records, plan, weight),
            now,
          ),
          where: _dayWhere,
          whereArgs: key,
        );
      }
    });
    await reload();
  }

  Future<void> edit(RowData original, RowData changes) async {
    final table = logTable(original['category'] as String);
    await store.db.update(
      table,
      {
        'name': changes['name'],
        'kcal': changes['kcal'],
        if (table == 'exercise_logs')
          'duration_minutes': changes['duration_minutes'],
      },
      where: 'id=? AND profile_id=?',
      whereArgs: [original['id'], profile!.id],
    );
    await reload();
  }

  Future<void> remove(RowData row) async {
    final owner = profile!.id;
    await store.db.transaction((tx) async {
      await tx.delete(
        logTable(row['category'] as String),
        where: 'id=? AND profile_id=?',
        whereArgs: [row['id'], owner],
      );
      if (row['category'] != '运动') {
        await tx.delete(
          'prefs',
          where: 'key=?',
          whereArgs: ['meal_image:$owner:${row['id']}:${row['created']}'],
        );
      }
    });
    await reload();
  }

  RowData snapshot() => {
    ...profile!.row,
    '当前体重': kg,
    '剩余天数': (profile!.days - dayNumber + 1).clamp(0, profile!.days),
    '今日风格': style.label,
    '今日基础摄入预算（千卡）': budget,
    '今日总消耗（千卡）': todayTotalBurned,
    '目标缺口（千卡）': targetDeficit,
    '今日动态预算（千卡）': todayBudget,
    '今日累计已摄入（千卡）': eaten,
    '今日明细': entries,
    '今日已记录运动消耗（千卡）': burned,
    '今日剩余可摄入（千卡）': remaining,
    '当前时间': _now().toIso8601String(),
  };
}
