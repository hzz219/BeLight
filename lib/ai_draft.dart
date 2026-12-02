import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'ai.dart';
import 'domain.dart';

class PendingAiDraft {
  final int owner;
  final DateTime createdAt;
  final String mode, noteText, selectedMealType;
  final String? imagePath, advicePlan;
  final Estimate result;
  final List<RowData> items;
  PendingAiDraft({
    required this.owner,
    required this.createdAt,
    required this.mode,
    required this.noteText,
    required this.selectedMealType,
    this.imagePath,
    this.advicePlan,
    required this.result,
    required List<RowData> items,
  }) : items = List.unmodifiable(
         items.map((r) => Map<String, Object?>.unmodifiable(r)),
       );

  int get totalKcal => sumCalories(items);
  String get id => '$owner-${createdAt.microsecondsSinceEpoch}';
  String get summary => items.map((r) => r['name']).join('、');
  Map<String, Object?> toJson() => {
    'owner': owner,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'mode': mode,
    'imagePath': imagePath,
    'noteText': noteText,
    'selectedMealType': selectedMealType,
    'items': items,
    'totalKcal': totalKcal,
    'aiComment': result.comment,
    'warning': result.warning,
    'nextMealAdvice': result.advice,
    if (advicePlan != null) 'advicePlan': advicePlan,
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
      createdAt: DateTime.parse(d['createdAt'] as String),
      mode: mode,
      noteText: d['noteText'] as String,
      selectedMealType: category,
      imagePath: d['imagePath'] as String?,
      advicePlan: d['advicePlan'] as String?,
      items: items,
      result: Estimate(
        items,
        category,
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
