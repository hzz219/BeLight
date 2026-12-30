import 'dart:async';
import 'dart:typed_data';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:sqflite/sqflite.dart';
import 'dart:io';
import 'ai.dart';
import 'ai_draft.dart';
import 'daily_advice.dart';
import 'database.dart';
import 'domain.dart';
import 'food_library.dart';
import 'meal_history.dart';
import 'theme.dart';
import 'steps.dart';

part 'table_ledger.dart';

typedef _AdviceRequest = ({
  int owner,
  int session,
  String day,
  int revision,
  Style style,
  String data,
  String slot,
});

/// Snapshot of the exact meal shown in the overlap dialog.
class MealConflict {
  final TableMeal table;
  final int generation;
  final List<RowData> rows;
  final bool replace;
  const MealConflict(
    this.table,
    this.generation,
    this.rows, {
    this.replace = false,
  });

  Future<void> verify(
    Transaction tx,
    int owner,
    int session,
    String day,
    String category,
    List<RowData> incoming,
  ) async {
    const stale = FormatException('餐次记录已变化，请重新确认');
    if (owner != table.owner ||
        generation != session ||
        day != table.day ||
        category != table.meal && category != '加餐') {
      throw stale;
    }
    final current = await tx.query(
      'table_meals',
      columns: ['covered'],
      where: _tokenWhere,
      whereArgs: _key(table),
    );
    if (current.firstOrNull?['covered'] != 0) throw stale;
    const where = 'profile_id=? AND logical_date=? AND category=?';
    final args = [owner, day, table.meal];
    final saved = await tx.query('meal_logs', where: where, whereArgs: args);
    if (saved.length != rows.length ||
        saved.any(
          (r) => !rows.any(
            (old) => [
              'id',
              'created',
              'name',
              'kcal',
              'note',
            ].every((key) => old[key] == r[key]),
          ),
        )) {
      throw stale;
    }
    if (!replace) return;
    if (category != table.meal ||
        saved.isEmpty ||
        !hasMainMeal(category, incoming)) {
      throw stale;
    }
    for (final r in saved) {
      await tx.delete(
        'prefs',
        where: 'key=?',
        whereArgs: ['meal_image:$owner:${r['id']}:${r['created']}'],
      );
    }
    await tx.delete('meal_logs', where: where, whereArgs: args);
  }
}

class Ledger extends ChangeNotifier with WidgetsBindingObserver, _TableLedger {
  @override
  final LocalDb store;
  @override
  final DateTime Function() _now;
  final Future<String> Function(LocalDb, RowData) requestAdvice;
  Ledger(
    this.store, {
    DateTime Function() now = DateTime.now,
    StepRead readSteps = readAndroidSteps,
    this.requestAdvice = AiService.refreshAdvice,
  }) : _now = now,
       date = logicalDate(now()) {
    steps = StepSync(
      store,
      now,
      readSteps,
      _stepsChanged,
      (n) => walkingCredit(profile!, kg, n),
    );
  }
  late final StepSync steps;
  List<Plan> profiles = [];
  @override
  Plan? profile;
  @override
  String date;
  double kg = 0;
  Style get style => activityStyle(steps.count, forMeal('运动'));
  Style _lastStyle = Style.calm;
  List<RowData> entries = [];
  Timer? _timer;
  @override
  bool _disposed = false;
  int boardPage = 0;
  Future<void> rememberBoard(int page) async {
    boardPage = page;
    await store.setPref('board_page', page.toString());
  }

  int _session = 0;
  @override
  int get session => _session;
  int _captureDepth = 0;
  DateTime? _lastCapture;
  void beginLocalCapture() {
    _captureDepth++;
  }

  void endLocalCapture() {
    if (_captureDepth > 0) _captureDepth--;
    _lastCapture = DateTime.now();
  }

  bool get _quietResume =>
      _captureDepth > 0 ||
      (_lastCapture != null &&
          DateTime.now().difference(_lastCapture!) <
              const Duration(seconds: 3));

  final _drafts = <int, PendingAiDraft>{};
  Future<void> _draftWrite = Future.value();
  PendingAiDraft? get pendingDraft {
    final value = _drafts[profile?.id];
    return value?.session == session ? value : null;
  }

  Future<void> get draftSaved => _draftWrite;
  Future<Estimate> estimate(
    String mode,
    String note,
    List<String> imagePaths,
  ) => AiService.estimate(
    store,
    mode,
    snapshot(),
    note: note,
    imagePaths: imagePaths,
  );

  Future<void> _setDraft(
    int owner,
    PendingAiDraft? value, {
    List<String> retained = const [],
  }) {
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
      for (final path in previous?.imagePaths ?? const <String>[]) {
        if (!retained.contains(path) &&
            !_drafts.values.any((d) => d.imagePaths.contains(path))) {
          await DraftStorage.release(path);
        }
      }
    });
    notifyListeners();
    return _draftWrite;
  }

  Future<void> keepDraft(PendingAiDraft draft) async {
    if (draft.owner != profile?.id || draft.session != session) return;
    await _setDraft(draft.owner, draft);
  }

  Future<void> discardDraft(
    PendingAiDraft draft, {
    List<String> retained = const [],
  }) async {
    if (_drafts[draft.owner]?.id == draft.id) {
      await _setDraft(draft.owner, null, retained: retained);
    }
  }

  Future<void> restoreDrafts() async {
    _drafts.addAll(await DraftStorage.load());
    for (final draft in _drafts.values.toList()) {
      if (draft.session != await LocalDb.sessionFor(store.db, draft.owner) ||
          await store.pref('confirmed_ai_${draft.owner}') == draft.id) {
        await discardDraft(draft);
      }
    }
    final dir = await DraftStorage.directory();
    await for (final file in dir.list()) {
      if (file is File &&
          !_drafts.values.any((d) => d.imagePaths.contains(file.path))) {
        await DraftStorage.release(file.path);
      }
    }
  }

  Future<void> confirmDraft(
    PendingAiDraft draft, {
    MealConflict? conflict,
  }) async {
    if (profile?.id != draft.owner || draft.session != session) {
      throw const FormatException('角色已切换');
    }
    await _commit(
      draft.items,
      draft.selectedMealType,
      draft.result.comment,
      draft.result.warning,
      draftId: draft.id,
      conflict: conflict,
      draft: draft,
    );
    await discardDraft(draft);
  }

  int _revision = 0;
  static const _dayWhere = 'profile_id=? AND logical_date=?';
  DailyAdvice _dailyAdvice = const DailyAdvice();
  int _adviceRevision = 0;
  final _inFlight = <_AdviceRequest>{};
  DateTime? _lastManualTap;
  String get _signature => adviceDataSignature(entries, profile!, kg);
  _AdviceRequest get _currentRequest => (
    owner: profile!.id,
    session: session,
    day: date,
    revision: _dailyAdvice.planRevision,
    style: style,
    data: _signature,
    slot: getTimeSlot(_now()),
  );
  String _draftContext(_AdviceRequest r) =>
      jsonEncode([r.owner, r.day, r.revision, r.style.name, r.data, r.slot]);
  String get draftAdviceContext => _draftContext(_currentRequest);
  String get visibleAdvice => profile == null
      ? ''
      : _dailyAdvice.textFor(style, _signature, getTimeSlot(_now()));
  bool get adviceRequestInFlight =>
      profile != null && _inFlight.contains(_currentRequest);
  bool get adviceBusy => adviceRequestInFlight;
  (int, String, int)? get pendingPlanAdvice =>
      profile != null &&
          _dailyAdvice.planPending &&
          (profile!.id, date, _dailyAdvice.planRevision) != _releasedPlan
      ? (profile!.id, date, _dailyAdvice.planRevision)
      : null;

  (int, String, int)? _releasedPlan;

  Future<void> refreshChangedPlan() async {
    _releasedPlan = pendingPlanAdvice;
    await _autoAdvice();
  }

  Future<void> _autoAdvice({bool force = false}) async {
    if (_captureDepth > 0) return;
    try {
      await _refreshAdvice(force: force);
    } catch (e) {
      // A failed request leaves the cache invalid for the next eligible event.
      debugPrint('自动建议更新失败：${e.runtimeType}');
    }
  }

  Future<void> refreshAdviceManually() async {
    if (date != logicalDate(_now())) await reload();
    final now = _now();
    if (_lastManualTap != null &&
        now.difference(_lastManualTap!) < const Duration(seconds: 3)) {
      return;
    }
    _lastManualTap = now;
    await _refreshAdvice(force: true);
  }

  Future<void> _refreshAdvice({bool force = false}) async {
    if (_disposed || profile == null || date != logicalDate(_now())) return;
    if (pendingPlanAdvice != null && !force) return;
    final request = _currentRequest;
    if (!force && visibleAdvice.isNotEmpty) return;
    if (!_inFlight.add(request)) return;
    final plan = profile!, weight = kg;
    final previous = _dailyAdvice.byStyle[style]?.toJson();
    notifyListeners();
    try {
      final result = await requestAdvice(store, snapshot());
      if (_disposed) return;
      // Merge against the persisted row: different styles may finish out of order.
      final latest = await store.db.transaction((tx) async {
        if (await LocalDb.sessionFor(tx, request.owner) != request.session) {
          return null;
        }
        final key = [request.owner, request.day];
        final row = (await tx.query(
          'days',
          where: _dayWhere,
          whereArgs: key,
        )).firstOrNull;
        if (row == null) return null;
        final cache = DailyAdvice.fromRow(row);
        if (cache.planRevision != request.revision ||
            logicalDate(_now()) != request.day ||
            getTimeSlot(_now()) != request.slot ||
            !mapEquals(cache.byStyle[request.style]?.toJson(), previous)) {
          return null;
        }
        final data = await _storedSignature(tx, key, plan, weight);
        if (data != request.data) return null;
        final update = cache.updated(
          request.style,
          CachedAdvice(result, data, request.slot),
        );
        await tx.update('days', update, where: _dayWhere, whereArgs: key);
        return DailyAdvice.fromRow({...row, ...update});
      });
      if (!_disposed &&
          latest != null &&
          profile?.id == request.owner &&
          session == request.session &&
          date == request.day &&
          _dailyAdvice.planRevision == latest.planRevision) {
        _adviceRevision++;
        _dailyAdvice = latest;
      }
    } finally {
      _inFlight.remove(request);
      if (!_disposed) notifyListeners();
    }
  }

  Future<String> _storedSignature(
    DatabaseExecutor tx,
    List<Object> key,
    Plan plan,
    double weight,
  ) async {
    final records = await tx.query(
      'entries',
      columns: ['category', 'name', 'kcal', 'created'],
      where: _dayWhere,
      whereArgs: key,
    );
    return adviceDataSignature(records, plan, weight);
  }

  int get eaten => sumCalories(entries.where((e) => e['category'] != '运动'));
  int get burned => sumCalories(entries.where((e) => e['category'] == '运动'));
  int get todayIntakeKcal => eaten;
  int get todayExerciseKcal => burned;
  int get baseTdee => profile!.baseTdee(kg);
  int get stepKcal => steps.count == null
      ? 0
      : netWalking(steps.credit(steps.count!), forMeal('运动'));
  int get manualTotal => baseTdee + todayExerciseKcal;
  int get todayTotalBurned => manualTotal + stepKcal;
  int get targetDeficit => profile!.deficit;
  int _allowed(int total) => math.max(0, total - targetDeficit);
  int get todayBudget => _allowed(todayTotalBurned);
  @override
  int get remainingKcal => todayBudget - todayIntakeKcal;
  int get budget => profile!.budget(kg);
  int get remaining => remainingKcal;
  int get dayNumber => calendarDays(profile!.began, date) + 1;
  List<RowData> forMeal(String meal) =>
      entries.where((e) => e['category'] == meal).toList();
  Future<void> init() async {
    final recovering = (await store.pref('table_capture'))?.isNotEmpty == true;
    await store.db.update('table_meals', {
      'status': 'failed',
    }, where: "status='pending'");
    await restoreDrafts();
    if (_disposed) return;
    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    steps.setForeground(binding.lifecycleState == AppLifecycleState.resumed);
    await reload();
    if (_disposed) return;
    _scheduleBoundary();
    if (!recovering) unawaited(_autoAdvice());
  }

  void _scheduleBoundary() {
    _timer?.cancel();
    final now = _now();
    final next = DateTime(
      now.year,
      now.month,
      now.day + (now.hour >= 4 ? 1 : 0),
      4,
    );
    _timer = Timer(next.difference(now), () {
      unawaited(checkDate(refreshAdvice: !_quietResume));
      _scheduleBoundary();
    });
  }

  Future<void> checkDate({bool refreshAdvice = true}) async {
    if (date != logicalDate(_now())) {
      await reload();
    } else {
      unawaited(steps.refresh(automatic: true));
    }
    if (refreshAdvice) await _autoAdvice();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    steps.setForeground(state == AppLifecycleState.resumed);
    if (state == AppLifecycleState.resumed) {
      unawaited(checkDate(refreshAdvice: !_quietResume));
      _scheduleBoundary();
    } else {
      _timer?.cancel();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    steps.reset();
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  late Future<void> _latestReload;
  @override
  Future<void> reload() async {
    var loading = _latestReload = _load();
    // A concurrent write or profile switch can supersede this read. Its caller
    // must see the final ledger before deciding whether to request advice.
    while (true) {
      await loading;
      if (identical(loading, _latestReload)) return;
      loading = _latestReload;
    }
  }

  Future<void> _load() async {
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
    final generation = p == null ? 0 : await LocalDb.sessionFor(store.db, p.id);
    final savedSteps = p == null ? null : await store.pref('steps:${p.id}');
    final service = savedSteps == 'sensor'
        ? await store.pref('continuous:${p!.id}')
        : null;
    final poll = savedSteps == null
        ? null
        : await store.pref('stepPoll:${p!.id}');
    final savedWalk = p == null ? null : await store.pref('walk:${p.id}:$now');
    List<TableMeal> todayTables = const [];
    var weight = 0.0;
    String? storedStyle;
    var advice = const DailyAdvice();
    List<RowData> logs = [];
    if (p != null) {
      final db = store.db;
      final key = [p.id, now];
      if (profile == null || date != now) {
        final cutoff = dayKey(
          DateTime.parse('${now}T00:00:00Z').subtract(const Duration(days: 6)),
        );
        await db.update(
          'table_meals',
          {'photo': null},
          where: 'photo IS NOT NULL AND logical_date<?',
          whereArgs: [cutoff],
        );
      }
      todayTables = await _tables(db, p.id, day: now);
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
            'style': Style.calm.name,
            ...budgetFields,
          });
        }
        final row = (await tx.query(
          'days',
          where: _dayWhere,
          whereArgs: key,
        )).single;
        return row;
      });
      storedStyle = d['style'] as String;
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
    final sameDay =
        p?.id == profile?.id && now == date && generation == session;
    if (generation != session) {
      _releasedPlan = null;
      _lastManualTap = null;
      if (p?.id == profile?.id) steps.reset();
      _session = generation;
    }
    final obsolete = _drafts[p?.id];
    if (obsolete != null && obsolete.session != generation) {
      _drafts.remove(obsolete.owner);
      _draftWrite = _draftWrite
          .catchError((Object _) {})
          .then((_) async {
            await DraftStorage.write(obsolete.owner, null);
            for (final path in obsolete.imagePaths) {
              await DraftStorage.release(path);
            }
          })
          .catchError((Object _) {});
    }
    if (!sameDay ||
        adviceRevision == _adviceRevision ||
        advice.planRevision > _dailyAdvice.planRevision) {
      _dailyAdvice = advice;
    }
    final changedPlan =
        sameDay &&
        (kg != weight ||
            profile?.row['activity'] != p?.row['activity'] ||
            profile?.row['height'] != p?.row['height']);
    profiles = people;
    profile = p;
    kg = weight;
    _todayTables = todayTables;
    entries = logs;
    date = now;
    final refreshSteps = steps.bind(
      p?.id,
      now,
      savedSteps,
      savedWalk,
      service,
      poll,
    );
    _lastStyle = style;
    if (refreshSteps) {
      unawaited(steps.refresh(automatic: true));
    } else if (changedPlan) {
      await steps.updateCredit();
      if (_disposed || revision != _revision) return;
    }
    if (p != null && storedStyle != style.name) {
      await _storeStyle(p.id, date, style);
      if (_disposed || revision != _revision) return;
    }
    notifyListeners();
  }

  Future<void> saveProfile(RowData values, double weight, {int? id}) async {
    final creating = id == null, day = logicalDate(_now());
    if (id != profile?.id) await steps.leaveRole();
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
              'style': Style.calm.name,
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
      unawaited(_autoAdvice());
    }
  }

  Future<void> select(int id) async {
    final oldId = profile?.id;
    if (oldId != id) await steps.leaveRole();
    await store.setPref('active', '$id');
    await reload();
    if (profile?.id == id && id != oldId) {
      unawaited(_autoAdvice());
    }
  }

  Future<void> _storeStyle(int owner, String day, Style value) async {
    await store.db.update(
      'days',
      {'style': value.name},
      where: _dayWhere,
      whereArgs: [owner, day],
    );
  }

  // Step changes may select another cache, but never initiate an AI request.
  void _stepsChanged() {
    if (_disposed) return;
    final value = style;
    if (profile != null && value != _lastStyle) {
      _lastStyle = value;
      final owner = profile!.id, day = date;
      unawaited(
        _storeStyle(owner, day, value).catchError((Object e) {
          debugPrint('活动状态保存失败：${e.runtimeType}');
        }),
      );
    }
    notifyListeners();
  }

  Future<void> weight(double value) async {
    final before = _signature, owner = profile!.id;
    await store.db.insert('weights', {
      'profile_id': profile!.id,
      'logical_date': logicalDate(_now()),
      'kg': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    await _reloadAfterWrite(owner, logicalDate(_now()), before: before);
  }

  Future<void> add(
    List<RowData> items,
    String category,
    String comment,
    bool warning, {
    MealConflict? conflict,
  }) async {
    await _commit(items, category, comment, warning, conflict: conflict);
  }

  Future<void> quickAdd(
    Map<int, double> quantities,
    String meal, {
    MealConflict? conflict,
  }) async {
    if (!meals.contains(meal) || quantities.isEmpty) {
      throw const FormatException('请选择食物和餐次');
    }
    await _commit(
      [],
      meal,
      '',
      false,
      conflict: conflict,
      picks: Map.of(quantities),
    );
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
    MealConflict? conflict,
  }) async {
    if (source.profileId != profile?.id ||
        !meals.contains(targetMealType) ||
        source.lastLogicalDate.compareTo(logicalDate(_now())) >= 0) {
      throw const FormatException('请选择当前角色的历史用餐记录和目标餐次');
    }
    final items = [
      for (final item in editedItems ?? source.items)
        {
          'name': item['name'],
          'kcal': item['kcal'],
          if (item['note'] != null) 'note': item['note'],
        },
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
      conflict: conflict,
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
    MealConflict? conflict,
    Map<int, double>? picks,
    String? imagePath,
    String? draftId,
    PendingAiDraft? draft,
  }) async {
    final now = _now(), id = profile!.id;
    final day = logicalDate(now), key = [id, day];
    final plan = profile!, weight = kg;
    final generation = session;
    final reusedAdvice = await store.db.transaction((tx) async {
      if (await LocalDb.sessionFor(tx, id) != generation) {
        throw const FormatException('账本已更换，请重新记录');
      }
      if (draftId != null) {
        final key = 'confirmed_ai_$id';
        final receipt = await tx.query(
          'prefs',
          where: 'key=?',
          whereArgs: [key],
        );
        if (receipt.firstOrNull?['value'] == draftId) return null;
        await tx.insert('prefs', {
          'key': key,
          'value': draftId,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      final logs = picks == null
          ? items
          : await FoodLibrary.use(tx, picks, now, owner: id);
      await conflict?.verify(tx, id, generation, day, category, logs);
      // Verify the AI estimate against the persisted pre-commit snapshot, including
      // restored drafts, changes made while estimating, and the 04:00 boundary.
      RowData? reusableDay;
      if (conflict?.replace != true &&
          draft != null &&
          draft.canReuseAdvice &&
          draft.adviceContext != null) {
        final row = (await tx.query(
          'days',
          where: _dayWhere,
          whereArgs: key,
        )).firstOrNull;
        if (row != null && row['style'] == style.name) {
          final cache = DailyAdvice.fromRow(row);
          final context = _draftContext((
            owner: id,
            session: session,
            day: day,
            revision: cache.planRevision,
            style: Style.values.byName(row['style'] as String),
            data: await _storedSignature(tx, key, plan, weight),
            slot: getTimeSlot(now),
          ));
          if (!cache.planPending && draft.adviceContext == context) {
            reusableDay = row;
          }
        }
      }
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
          if (category != '运动')
            'note': i['note'] ?? draft?.noteText.trim() ?? '',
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
          await FoodLibrary.recognized(tx, i, now, owner: id);
        }
      }
      // Only a complete formal meal retires the estimate permanently.
      if (logs.isNotEmpty) await LocalDb.coverIfComplete(tx, id, day, category);
      if (reusableDay != null) {
        final cache = DailyAdvice.fromRow(reusableDay);
        final data = await _storedSignature(tx, key, plan, weight);
        final update = cache.updated(
          Style.values.byName(reusableDay['style'] as String),
          CachedAdvice(draft!.result.advice.trim(), data, getTimeSlot(now)),
        );
        await tx.update('days', update, where: _dayWhere, whereArgs: key);
      }
      return logs.isEmpty ? null : reusableDay != null;
    });
    if (reusedAdvice != null) {
      await _reloadAfterWrite(id, day, reusedAdvice: reusedAdvice);
    }
  }

  Future<void> _reloadAfterWrite(
    int owner,
    String day, {
    String? before,
    bool reusedAdvice = false,
  }) async {
    await reload();
    if (!_disposed &&
        profile?.id == owner &&
        date == day &&
        (before == null || _signature != before)) {
      unawaited(_autoAdvice(force: !reusedAdvice));
    }
  }

  Future<void> edit(RowData original, RowData changes) async {
    final before = _signature, owner = profile!.id;
    final table = logTable(original['category'] as String);
    await store.db.transaction((tx) async {
      await tx.update(
        table,
        {
          'name': changes['name'],
          'kcal': changes['kcal'],
          if (table == 'exercise_logs')
            'duration_minutes': changes['duration_minutes'],
        },
        where: 'id=? AND profile_id=?',
        whereArgs: [original['id'], owner],
      );
      await LocalDb.coverIfComplete(
        tx,
        owner,
        original['logical_date'] as String,
        original['category'] as String,
      );
    });
    await _reloadAfterWrite(
      owner,
      original['logical_date'] as String,
      before: before,
    );
  }

  Future<void> remove(RowData row) async {
    final owner = profile!.id, before = _signature;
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
    await _reloadAfterWrite(
      owner,
      row['logical_date'] as String,
      before: before,
    );
  }

  // Keep device-derived measurements and adjustments out of AI requests.
  RowData snapshot() => {
    ...profile!.row,
    '当前体重': kg,
    '剩余天数': (profile!.days - dayNumber + 1).clamp(0, profile!.days),
    '今日风格': style.label,
    '今日基础摄入预算（千卡）': budget,
    '今日总消耗（千卡）': manualTotal,
    '目标缺口（千卡）': targetDeficit,
    '今日动态预算（千卡）': _allowed(manualTotal),
    '今日累计已摄入（千卡）': eaten,
    '今日明细': entries,
    '今日已记录运动消耗（千卡）': burned,
    '今日剩余可摄入（千卡）': _allowed(manualTotal) - eaten,
    '当前时间': _now().toIso8601String(),
  };
}
