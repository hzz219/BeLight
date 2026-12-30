import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'ai.dart';
import 'domain.dart';

class PendingAiDraft {
  final int owner, session;
  final DateTime createdAt;
  final String mode, noteText, selectedMealType;
  final String? adviceContext, lockedMealType;
  final List<String> imagePaths;
  final Estimate result;
  final List<RowData> items;
  PendingAiDraft({
    required this.owner,
    this.session = 0,
    required this.createdAt,
    required this.mode,
    required this.noteText,
    required this.selectedMealType,
    List<String> imagePaths = const [],
    this.lockedMealType,
    this.adviceContext,
    required this.result,
    required List<RowData> items,
  }) : imagePaths = List.unmodifiable(imagePaths),
       items = List.unmodifiable(
         items.map((r) => Map<String, Object?>.unmodifiable(r)),
       );

  bool get canReuseAdvice {
    if (mode != 'log' ||
        result.advice.trim().isEmpty ||
        selectedMealType != result.category ||
        items.length != result.items.length) {
      return false;
    }
    for (var i = 0; i < items.length; i++) {
      for (final field in ['name', 'kcal', 'duration_minutes']) {
        if (items[i][field] != result.items[i][field]) return false;
      }
    }
    return true;
  }

  int get totalKcal => sumCalories(items);
  String get id => '$owner-${createdAt.microsecondsSinceEpoch}';
  String get summary => items.map((r) => r['name']).join('、');
  Map<String, Object?> toJson() => {
    'owner': owner,
    'session': session,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'mode': mode,
    'imagePaths': imagePaths,
    if (lockedMealType != null) 'lockedMealType': lockedMealType,
    'noteText': noteText,
    'selectedMealType': selectedMealType,
    'items': items,
    'totalKcal': totalKcal,
    'aiComment': result.comment,
    'warning': result.warning,
    'nextMealAdvice': result.advice,
    if (adviceContext != null) 'adviceContext': adviceContext,
    'originalItems': result.items,
    'originalCategory': result.category,
    'consultResult': {'rating': result.rating, 'reason': result.reason},
  };
  factory PendingAiDraft.decode(String raw) {
    final d = jsonDecode(raw) as Map;
    final items = (d['items'] as List)
        .map((r) => Map<String, Object?>.from(r as Map))
        .toList();
    final category = d['selectedMealType'] as String,
        mode = d['mode'] as String;
    if (!categories.contains(category) ||
        !['log', 'consult'].contains(mode) ||
        items.isEmpty ||
        items.any((r) => r['name'] is! String || r['kcal'] is! int)) {
      throw const FormatException('草稿数据无效');
    }
    final consult = d['consultResult'] as Map;
    return PendingAiDraft(
      owner: d['owner'] as int,
      session: d['session'] as int? ?? 0,
      createdAt: DateTime.parse(d['createdAt'] as String),
      mode: mode,
      noteText: d['noteText'] as String,
      selectedMealType: category,
      imagePaths: d['imagePaths'] is List
          ? (d['imagePaths'] as List)
                .whereType<String>()
                .take(PhotoService.maxImages)
                .toList()
          : [if (d['imagePath'] case final String path) path],
      lockedMealType: d['lockedMealType'] as String?,
      adviceContext: d['adviceContext'] as String?,
      items: items,
      result: Estimate(
        (d['originalItems'] as List?)
                ?.map((r) => RowData.from(r as Map))
                .toList() ??
            items,
        d['originalCategory'] as String? ?? category,
        d['aiComment'] as String,
        d['warning'] as bool,
        consult['rating'] as String,
        consult['reason'] as String,
        d['nextMealAdvice'] as String,
      ),
    );
  }
}

// The Android channel commits to private SharedPreferences on a background queue.
// Image files belong to the app for the lifetime of the draft, independent of the picker cache.
class DraftStorage {
  static const channel = MethodChannel('pure_deficit/ai_drafts');
  static Future<Directory> directory() async {
    final path = (await channel.invokeMethod<String>('directory'))!;
    return Directory(path).create(recursive: true);
  }

  static Future<File> imageFile(Uint8List bytes) async {
    final dir = await directory();
    final file = File(
      p.join(dir.path, '${DateTime.now().microsecondsSinceEpoch}.jpg'),
    );
    return file.writeAsBytes(bytes, flush: true);
  }

  static Future<void> release(String? path) async {
    if (path == null) return;
    final dir = await directory();
    if (!p.equals(p.dirname(path), dir.path)) return;
    try {
      await File(path).delete();
    } on PathNotFoundException {
      /* already released */
    }
  }

  static Future<Map<int, PendingAiDraft>> load() async {
    final values = await channel.invokeMapMethod<String, String>('read') ?? {};
    final drafts = <int, PendingAiDraft>{};
    for (final entry in values.entries) {
      try {
        final draft = PendingAiDraft.decode(entry.value);
        if (entry.key == '${draft.owner}') drafts[draft.owner] = draft;
      } on Object {
        continue;
      }
    }
    return drafts;
  }

  static Future<void> write(int owner, PendingAiDraft? draft) =>
      channel.invokeMethod<void>('write', {
        'key': '$owner',
        'value': draft == null ? null : jsonEncode(draft.toJson()),
      });
}
