import 'dart:async';
import 'dart:io';
import 'ai_draft.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'ai.dart';
import 'domain.dart';
import 'ledger.dart';
import 'food_library.dart';
import 'quick_food_sheet.dart';

String friendly(Object e) => e is FormatException
    ? e.message
    : e.toString().replaceFirst('Exception: ', '');
void notice(BuildContext c, String text) =>
    ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(text)));
Future<bool> confirm(
  BuildContext c,
  String title,
  String text,
  String action,
) async =>
    await showDialog<bool>(
      context: c,
      builder: (d) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;
Future<RowData?> itemDialog(
  BuildContext c, {
  RowData? row,
  bool weight = false,
  bool exercise = false,
}) async {
  var name = row?['name']?.toString() ?? '',
      value = row?[weight ? 'kg' : 'kcal']?.toString() ?? '';
  var duration = row?['duration_minutes']?.toString() ?? '';
  final key = GlobalKey<FormState>();
  return showDialog<RowData>(
    context: c,
    builder: (d) => AlertDialog(
      title: Text(
        weight
            ? '更新今日体重'
            : row == null
            ? '添加明细'
            : '修改明细',
      ),
      content: Form(
        key: key,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!weight)
              TextFormField(
                initialValue: name,
                autofocus: true,
                decoration: const InputDecoration(labelText: '名称或运动时长'),
                onChanged: (v) => name = v.trim(),
                validator: (v) => (v ?? '').trim().isEmpty ? '请输入名称' : null,
              ),
            if (exercise) ...[
              const SizedBox(height: 8),
              TextFormField(
                initialValue: duration,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: '运动时长（选填）',
                  suffixText: '分钟',
                ),
                onChanged: (s) => duration = s.trim(),
                validator: (_) =>
                    duration.isNotEmpty && (int.tryParse(duration) ?? 0) <= 0
                    ? '请输入正整数'
                    : null,
              ),
            ],
            if (!weight) const SizedBox(height: 12),
            TextFormField(
              initialValue: value,
              autofocus: weight,
              keyboardType: TextInputType.numberWithOptions(decimal: weight),
              decoration: InputDecoration(
                labelText: weight ? '体重' : '热量',
                suffixText: weight ? 'kg' : 'kcal',
              ),
              onChanged: (v) => value = v.trim(),
              validator: (_) {
                final n = weight ? double.tryParse(value) : int.tryParse(value);
                return n == null ||
                        !n.isFinite ||
                        n < (weight ? 0.1 : 0) ||
                        n > (weight ? 600 : 100000)
                    ? '请输入有效数值'
                    : null;
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('取消')),
        FilledButton(
          onPressed: () {
            if (key.currentState!.validate()) {
              Navigator.pop(
                d,
                weight
                    ? {'kg': double.parse(value)}
                    : {
                        'name': name,
                        'kcal': int.parse(value),
                        if (exercise)
                          'duration_minutes': int.tryParse(duration),
                      },
              );
            }
          },
          child: const Text('保存'),
        ),
      ],
    ),
  );
}

Future<void> recordWeight(BuildContext context) async {
  final l = context.read<Ledger>();
  final data = await itemDialog(context, weight: true, row: {'kg': l.kg});
  if (data != null) {
    await l.weight(number(data, 'kg'));
  }
}

Future<List<XFile>> pickForComposer(
  Ledger ledger,
  ImageSource source,
  bool consult,
  String? lockedMealType,
) async {
  await ledger.store.setPref(
    'pending_photo',
    jsonEncode({
      'id': ledger.profile!.id,
      'consult': consult,
      'category': lockedMealType,
    }),
  );
  try {
    return await PhotoService.pick(source);
  } finally {
    await ledger.store.db.delete(
      'prefs',
      where: 'key=?',
      whereArgs: ['pending_photo'],
    );
  }
}

Future<ImageSource?> choosePhotoSource(BuildContext c) =>
    showModalBottomSheet<ImageSource>(
      context: c,
      builder: (d) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('拍摄照片'),
              onTap: () => Navigator.pop(d, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('从相册选择'),
              onTap: () => Navigator.pop(d, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );

Future<List<String>> stagePhotos(List<XFile> files, int capacity) async {
  final paths = <String>[];
  try {
    for (final file in files.take(capacity)) {
      final jpeg = await PhotoService.compress(file);
      paths.add((await DraftStorage.imageFile(jpeg)).path);
    }
    return paths;
  } catch (_) {
    await Future.wait(paths.map(DraftStorage.release));
    rethrow;
  }
}

Future<void> openComposer(
  BuildContext c, {
  bool consult = false,
  bool photo = false,
  String? category,
  List<XFile> recovered = const [],
  PendingAiDraft? restore,
}) async {
  final ledger = c.read<Ledger>();
  final lockedMealType = category ?? restore?.lockedMealType;
  var paths = [...?restore?.imagePaths];
  var truncated = false;
  if (photo || recovered.isNotEmpty) {
    try {
      var files = recovered;
      if (files.isEmpty) {
        final source = await choosePhotoSource(c);
        if (source == null || !c.mounted) return;
        files = await pickForComposer(ledger, source, consult, lockedMealType);
      }
      if (files.isEmpty) return;
      truncated = files.length > PhotoService.maxImages;
      paths = await stagePhotos(files, PhotoService.maxImages);
    } catch (e) {
      if (c.mounted) notice(c, '无法读取照片：${friendly(e)}');
      return;
    }
  }
  if (!c.mounted) {
    if (restore == null) await Future.wait(paths.map(DraftStorage.release));
    return;
  }
  final createdAt = restore?.createdAt ?? DateTime.now();
  final sessionId = '${ledger.profile!.id}-${createdAt.microsecondsSinceEpoch}';
  final tabs = restore == null && !consult && paths.isEmpty && category != '运动';
  final entry = EntrySheet(
    consult: consult,
    imagePaths: paths,
    truncated: truncated,
    lockedMealType: lockedMealType,
    restored: restore,
    createdAt: createdAt,
    embedded: tabs,
  );
  await showModalBottomSheet<void>(
    context: c,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (d) => tabs
        ? QuickFoodSheet(
            initialMeal: lockedMealType,
            ai: entry,
            editMeal: (source, target) => showModalBottomSheet<bool>(
              context: d,
              isScrollControlled: true,
              useSafeArea: true,
              builder: (_) => EntrySheet(
                consult: false,
                createdAt: DateTime.now(),
                reuseSource: source,
                lockedMealType: lockedMealType,
                initialMealType: target,
              ),
            ),
          )
        : entry,
  );
  if (ledger.pendingDraft?.id == sessionId) {
    try {
      await ledger.draftSaved;
      if (c.mounted) notice(c, '已自动暂存为草稿，随时可继续');
    } catch (e) {
      if (c.mounted) notice(c, '草稿尚未写入设备：${friendly(e)}');
    }
  }
}

Future<void> recoverComposer(BuildContext context) async {
  final ledger = context.read<Ledger>();
  final pending = await ledger.store.pref('pending_photo');
  if (pending == null) return;
  try {
    final info = jsonDecode(pending) as Map;
    final lost = await ImagePicker().retrieveLostData();
    if (lost.exception != null) throw lost.exception!;
    final files = lost.files ?? [];
    if (files.isEmpty || ledger.profile?.id != info['id']) return;
    if (context.mounted) {
      await openComposer(
        context,
        recovered: files,
        consult: info['consult'] as bool,
        category: info['category'] as String?,
      );
    }
  } catch (e) {
    if (context.mounted) notice(context, '照片恢复失败：${friendly(e)}');
  } finally {
    await ledger.store.db.delete(
      'prefs',
      where: 'key=?',
      whereArgs: ['pending_photo'],
    );
  }
}

class EntrySheet extends StatefulWidget {
  final bool consult, embedded;
  final List<String> imagePaths;
  final bool truncated;
  final String? lockedMealType, initialMealType;
  final MealLog? reuseSource;
  final PendingAiDraft? restored;
  final DateTime createdAt;
  const EntrySheet({
    super.key,
    required this.consult,
    this.imagePaths = const [],
    this.truncated = false,
    this.lockedMealType,
    this.initialMealType,
    this.restored,
    this.reuseSource,
    required this.createdAt,
    this.embedded = false,
  });
  @override
  State<EntrySheet> createState() => _EntrySheetState();
}

class _EntrySheetState extends State<EntrySheet> {
  late bool consulting = widget.restored == null
      ? widget.consult
      : widget.restored!.mode == 'consult';
  late String category =
      widget.restored?.selectedMealType ??
      widget.lockedMealType ??
      widget.initialMealType ??
      defaultMeal(DateTime.now().hour);
  late String? chosenMeal =
      widget.restored?.selectedMealType ?? widget.lockedMealType;
  late final note = TextEditingController(text: widget.restored?.noteText);
  late List<RowData> items = [
    for (final row
        in widget.reuseSource?.items ?? widget.restored?.items ?? <RowData>[])
      {...row},
  ];
  late Estimate? estimate = widget.restored?.result;
  late String? adviceContext = widget.restored?.adviceContext;
  late List<String> imagePaths = [...widget.imagePaths];
  bool busy = false;
  late String error = widget.truncated ? '最多可添加 5 张图片，已保留前 5 张' : '';
  @override
  void dispose() {
    if (estimate == null) {
      for (final path in imagePaths) {
        unawaited(DraftStorage.release(path));
      }
    }
    note.dispose();
    super.dispose();
  }

  PendingAiDraft snapshot(Ledger l) => PendingAiDraft(
    owner: l.profile!.id,
    createdAt: widget.createdAt,
    mode: consulting ? 'consult' : 'log',
    selectedMealType: category,
    noteText: note.text,
    result: estimate!,
    adviceContext: adviceContext,
    imagePaths: imagePaths,
    lockedMealType: widget.lockedMealType,
    items: items,
  );

  Future<void> checkpoint() async {
    if (estimate == null) return;
    final l = context.read<Ledger>();
    try {
      await l.keepDraft(snapshot(l));
    } catch (e) {
      if (mounted) setState(() => error = '草稿暂存失败：${friendly(e)}');
    }
  }

  Future<void> changeImages(List<String> next) async {
    final old = imagePaths;
    if (estimate != null) {
      final ledger = context.read<Ledger>();
      await ledger.discardDraft(snapshot(ledger), retained: next);
    } else {
      for (final path in old.where((p) => !next.contains(p))) {
        await DraftStorage.release(path);
      }
    }
    if (!mounted) {
      await Future.wait(next.map(DraftStorage.release));
      return;
    }
    setState(() {
      if (estimate != null) items = [];
      estimate = null;
      adviceContext = null;
      imagePaths = next;
      error = '';
    });
  }

  Future<void> pick(ImageSource source) async {
    if (busy) return;
    final capacity = PhotoService.maxImages - imagePaths.length;
    if (capacity == 0) {
      setState(() => error = '最多可添加 5 张图片');
      return;
    }
    final l = context.read<Ledger>();
    setState(() => busy = true);
    var added = <String>[];
    try {
      final files = await pickForComposer(
        l,
        source,
        consulting,
        widget.lockedMealType,
      );
      if (!mounted || files.isEmpty) return;
      added = await stagePhotos(files, capacity);
      if (!mounted) {
        await Future.wait(added.map(DraftStorage.release));
        return;
      }
      await changeImages([...imagePaths, ...added]);
      if (mounted && files.length > capacity) {
        setState(() => error = '最多可添加 5 张图片，已保留前 5 张');
      }
    } catch (e) {
      await Future.wait(added.map(DraftStorage.release));
      if (mounted) setState(() => error = '无法读取照片：${friendly(e)}');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> changePhoto() async {
    final source = await choosePhotoSource(context);
    if (mounted && source != null) await pick(source);
  }

  Future<void> analyze() async {
    if (busy) return;
    final l = context.read<Ledger>();
    if (imagePaths.isEmpty && note.text.trim().isEmpty) {
      setState(() => error = '请先选择照片或输入描述');
      return;
    }
    final old = l.pendingDraft;
    if (old != null &&
        old.createdAt != widget.createdAt &&
        !await confirm(context, '替换已有草稿？', '新结果生成后会替换上一份待确认草稿。', '继续分析')) {
      return;
    }
    if (!mounted) return;
    setState(() {
      busy = true;
      error = '';
    });
    final nav = Navigator.of(context);
    final blocker = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              SizedBox.square(
                dimension: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              SizedBox(width: 14),
              Expanded(child: Text('正在分析，请稍候…')),
            ],
          ),
        ),
      ),
    );
    unawaited(nav.push(blocker));
    try {
      final requestedContext = l.draftAdviceContext;
      final result = await l.estimate(
        consulting ? 'consult' : 'log',
        '${note.text}\n当前选择：$category',
        imagePaths,
      );
      if (!mounted) return;
      setState(() {
        estimate = result;
        adviceContext = consulting ? null : requestedContext;
        items = [
          for (final row in result.items) {...row, 'ai': true},
        ];
        category = chosenMeal ?? result.category;
      });
      await checkpoint();
    } catch (e) {
      if (mounted) setState(() => error = friendly(e));
    } finally {
      if (blocker.isActive) nav.removeRoute(blocker);
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> manual([int? index]) async {
    final item = await itemDialog(
      context,
      row: index == null ? null : items[index],
      exercise: category == '运动',
    );
    if (!mounted || item == null) {
      return;
    }
    setState(() {
      if (index == null) {
        items = [...items, item];
      } else {
        items[index] = {
          if (items[index]['note'] case final String note) 'note': note,
          ...item,
          if (items[index]['ai'] == true &&
              foodKey(items[index]['name'] as String) ==
                  foodKey(item['name'] as String))
            'ai': true,
        };
      }
      error = '';
    });
    await checkpoint();
  }

  Future<void> save() async {
    if (consulting) {
      setState(() => consulting = false);
      await checkpoint();
      return;
    }
    setState(() => busy = true);
    try {
      final l = context.read<Ledger>();
      final source = widget.reuseSource;
      if (source != null) {
        await l.reuseMealLog(
          source: source,
          targetMealType: category,
          editedItems: items,
          editedTotalKcal: sumCalories(items),
        );
        if (mounted) Navigator.pop(context, true);
        return;
      }
      if (estimate == null) {
        await l.add(items, category, '', false);
      } else {
        await l.confirmDraft(snapshot(l));
      }
      HapticFeedback.lightImpact();
      if (mounted) {
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          error = friendly(e);
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final total = sumCalories(items);
    final reusing = widget.reuseSource != null;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    reusing ? Icons.history : Icons.auto_awesome,
                    size: 19,
                    color: c.primary,
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      reusing
                          ? '微调后入账'
                          : consulting
                          ? '事前咨询'
                          : imagePaths.isNotEmpty
                          ? (estimate == null ? '拍照识别' : 'AI 拍照识别结果')
                          : '记录饮食或运动',
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  if (estimate != null)
                    TextButton(
                      onPressed: busy
                          ? null
                          : () async {
                              setState(() => busy = true);
                              try {
                                await changeImages([]);
                                if (!mounted) return;
                                note.clear();
                              } catch (e) {
                                if (mounted) {
                                  setState(() => error = friendly(e));
                                }
                                return;
                              } finally {
                                if (mounted) setState(() => busy = false);
                              }
                              if (mounted) await changePhoto();
                            },
                      child: const Text('清空重来 / 换图'),
                    ),
                  if (!widget.embedded)
                    IconButton(
                      tooltip: '关闭',
                      onPressed: busy ? null : () => Navigator.pop(context),
                      icon: const Icon(Icons.close, size: 18),
                    ),
                ],
              ),
              if (!reusing) ...[
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: busy ? null : () => pick(ImageSource.camera),
                        icon: const Icon(Icons.photo_camera_outlined, size: 18),
                        label: const Text('拍照'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: busy
                            ? null
                            : () => pick(ImageSource.gallery),
                        icon: const Icon(
                          Icons.photo_library_outlined,
                          size: 18,
                        ),
                        label: const Text('从相册选择'),
                      ),
                    ),
                  ],
                ),
                SizedBox(
                  height: 96,
                  child: ListView(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (final path in imagePaths)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: Stack(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(14),
                                child: Image.file(
                                  File(path),
                                  width: 80,
                                  height: 80,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) =>
                                      const SizedBox.square(
                                        dimension: 80,
                                        child: Icon(
                                          Icons.broken_image_outlined,
                                        ),
                                      ),
                                ),
                              ),
                              Positioned(
                                top: 0,
                                right: 0,
                                child: IconButton.filled(
                                  tooltip:
                                      '删除第${imagePaths.indexOf(path) + 1}张图片',
                                  constraints: const BoxConstraints.tightFor(
                                    width: 30,
                                    height: 30,
                                  ),
                                  padding: EdgeInsets.zero,
                                  icon: const Icon(Icons.close, size: 16),
                                  onPressed: busy
                                      ? null
                                      : () async {
                                          setState(() => busy = true);
                                          try {
                                            await changeImages(
                                              [...imagePaths]..remove(path),
                                            );
                                          } catch (e) {
                                            if (mounted) {
                                              setState(
                                                () => error = friendly(e),
                                              );
                                            }
                                          } finally {
                                            if (mounted) {
                                              setState(() => busy = false);
                                            }
                                          }
                                        },
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (imagePaths.length < PhotoService.maxImages)
                        OutlinedButton.icon(
                          onPressed: busy ? null : changePhoto,
                          icon: const Icon(Icons.add),
                          label: const Text('添加图片'),
                        ),
                    ],
                  ),
                ),
                TextField(
                  controller: note,
                  minLines: 1,
                  maxLines: 3,
                  enabled: !busy,
                  onChanged: (_) => checkpoint(),
                  decoration: InputDecoration(
                    labelText: imagePaths.isEmpty ? '文字描述' : '补充备注',
                    hintText: imagePaths.isNotEmpty
                        ? '可选：补充食用说明，如‘图1是全部、图2是吃剩的，请扣减剩余’或‘只吃了一半’'
                        : category == '运动'
                        ? '输入运动描述，如：快走 35 分钟'
                        : '输入食物描述，如：一碗牛肉面加一个卤蛋',
                    hintMaxLines: 3,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    TextButton.icon(
                      onPressed: busy ? null : analyze,
                      icon: busy
                          ? const SizedBox.square(
                              dimension: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.auto_awesome, size: 16),
                      label: Text(estimate == null ? '开始 AI 分析' : '重新估算'),
                    ),
                    TextButton.icon(
                      onPressed: busy ? null : manual,
                      icon: const Icon(Icons.add, size: 16),
                      label: Text(consulting ? '手动估算' : '手动添加明细'),
                    ),
                  ],
                ),
              ] else
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: busy ? null : manual,
                    icon: const Icon(Icons.add),
                    label: const Text('添加单品'),
                  ),
                ),
              if (error.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(error, style: TextStyle(color: c.error)),
                ),
              if (items.isNotEmpty) ...[
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        reusing ? '食物明细（点击热量可微调）' : '识别与记录明细（点击热量可微调）',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                    Text(
                      '合计 $total kcal',
                      style: TextStyle(
                        color: c.primary,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: const Color(0xffe4e9ed)),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Column(
                    children: [
                      for (var i = 0; i < items.length; i++)
                        ListTile(
                          dense: true,
                          leading: Icon(
                            category == '运动'
                                ? Icons.directions_run
                                : Icons.restaurant,
                            size: 18,
                            color: c.primary,
                          ),
                          title: Text(items[i]['name'] as String),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (reusing)
                                IconButton(
                                  tooltip: '删除单品',
                                  icon: const Icon(
                                    Icons.remove_circle_outline,
                                    size: 18,
                                  ),
                                  onPressed: busy
                                      ? null
                                      : () => setState(() => items.removeAt(i)),
                                ),
                              ActionChip(
                                onPressed: busy ? null : () => manual(i),
                                label: Text(
                                  '${items[i]['kcal']} kcal ✎',
                                  style: TextStyle(
                                    color: c.primary,
                                    fontWeight: FontWeight.w600,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                                backgroundColor: c.primaryContainer,
                                side: BorderSide.none,
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                if (estimate != null && estimate!.comment.isNotEmpty)
                  Text(estimate!.comment),
                if (!consulting &&
                    estimate != null &&
                    estimate!.advice.isNotEmpty)
                  Text(estimate!.advice),
                if (consulting && estimate != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      '${estimate!.rating} · ${estimate!.reason}\n${estimate!.advice}',
                    ),
                  ),
              ],
              if (!consulting) ...[
                const SizedBox(height: 10),
                Text(
                  reusing ? '记入餐次' : '记入餐次或运动',
                  style: const TextStyle(fontSize: 12),
                ),
                Wrap(
                  spacing: 4,
                  children: [
                    for (final m
                        in widget.lockedMealType != null
                            ? [widget.lockedMealType!]
                            : reusing
                            ? meals
                            : categories)
                      ChoiceChip(
                        label: Text(m),
                        shape: const StadiumBorder(),
                        side: BorderSide.none,
                        backgroundColor: const Color(0xfff0f4f8),
                        selectedColor: c.primary,
                        labelStyle: TextStyle(
                          fontSize: 12,
                          color: category == m ? Colors.white : c.onSurface,
                        ),
                        visualDensity: VisualDensity.compact,
                        showCheckmark: false,
                        selected: category == m,
                        onSelected: busy
                            ? null
                            : (_) {
                                setState(() {
                                  category = m;
                                  chosenMeal = m;
                                });
                                checkpoint();
                              },
                      ),
                  ],
                ),
              ],
              if (items.isNotEmpty) ...[
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: busy ? null : save,
                  icon: const Icon(Icons.check_circle_outline),
                  label: Text(consulting ? '还是决定吃 / 做了 → 转为记录' : '确认入账'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> showDetails(BuildContext context, String meal) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => MealDetailSheet(meal: meal),
    );

class MealDetailSheet extends StatelessWidget {
  final String meal;
  const MealDetailSheet({super.key, required this.meal});

  @override
  Widget build(BuildContext context) {
    final ledger = context.watch<Ledger>();
    final rows = ledger.forMeal(meal);
    final comment = latestMealComment(rows);
    if (rows.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted &&
            ModalRoute.of(context)?.isCurrent == true &&
            ledger.forMeal(meal).isEmpty) {
          Navigator.pop(context);
        }
      });
    }
    return FractionallySizedBox(
      heightFactor: .72,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('$meal明细', style: Theme.of(context).textTheme.titleLarge),
              Text(
                '${sumCalories(rows)} kcal',
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              if (comment.isNotEmpty) Text(comment),
              const SizedBox(height: 8),
              Expanded(
                child: ListView.builder(
                  itemCount: rows.length,
                  itemBuilder: (_, i) {
                    final row = rows[i],
                        time = DateTime.tryParse('${row['created']}');
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(row['name'] as String),
                      subtitle: Text(
                        [
                          if (time != null)
                            TimeOfDay.fromDateTime(
                              time.toLocal(),
                            ).format(context),
                          if ((row['note'] as String? ?? '').isNotEmpty)
                            row['note'],
                          '${row['kcal']} kcal',
                        ].join(' · '),
                      ),
                      onTap: () async {
                        final changes = await itemDialog(
                          context,
                          row: row,
                          exercise: meal == '运动',
                        );
                        if (changes != null) await ledger.edit(row, changes);
                      },
                      trailing: IconButton(
                        tooltip: '删除',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () async {
                          if (await confirm(
                            context,
                            '删除明细',
                            '删除「${row['name']}」后会重新计算今日热量。',
                            '删除',
                          )) {
                            await ledger.remove(row);
                          }
                        },
                      ),
                    );
                  },
                ),
              ),
              FilledButton.icon(
                icon: const Icon(Icons.add),
                label: Text(meal == '运动' ? '添加记录' : '追加食物'),
                onPressed: () => openComposer(context, category: meal),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
