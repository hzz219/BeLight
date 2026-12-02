import 'dart:math' as math;

/// A prepared query, shared by all candidates in one search.
class FoodSearchService {
  static const _groups = [
    ['鸡蛋', '水煮蛋', '煮蛋', '白煮蛋', '茶叶蛋', '煎蛋', '荷包蛋', '卤蛋', '鸡蛋白', '蛋清', '全蛋'],
    ['番茄', '西红柿'],
    ['红薯', '地瓜', '番薯', '紫薯'],
    ['青菜', '绿叶菜', '时蔬', '蔬菜', '油菜', '生菜', '菠菜'],
    ['米饭', '白米饭', '白饭', '大米饭', '杂粮饭', '糙米饭'],
    ['鸡胸', '鸡胸肉', '鸡肉', '鸡排'],
    ['牛肉', '瘦牛肉', '酱牛肉', '卤牛肉'],
    ['面包', '全麦面包', '吐司', '全麦吐司'],
    ['咖啡', '美式', '美式咖啡', '黑咖啡', '拿铁', '无糖拿铁'],
    ['牛奶', '纯牛奶', '脱脂奶', '鲜奶'],
    ['豆浆', '无糖豆浆'],
    ['玉米', '甜玉米', '糯玉米'],
    ['酸奶', '无糖酸奶', '低糖酸奶', '老酸奶'],
    ['虾', '基围虾', '水煮虾', '虾仁'],
    ['鱼', '清蒸鱼', '龙利鱼', '巴沙鱼', '三文鱼'],
    ['猪脚饭', '隆江猪脚饭'],
  ];
  static final _spaces = RegExp(r'\s+');
  static final _unit = RegExp(r'^(?:的|\d*(?:个|份|克|ml|g))$');
  final List<_Term> _terms;
  final String _phrase;

  factory FoodSearchService(String query) {
    final words = query
        .trim()
        .toLowerCase()
        .split(_spaces)
        .where((word) => word.isNotEmpty && !_unit.hasMatch(word));
    return FoodSearchService._(words.map(_Term.new).toList(), words.join(' '));
  }

  FoodSearchService._(this._terms, this._phrase);

  static int scoreMatch(String targetName, String query, {int useCount = 0}) =>
      FoodSearchService(query)._score(targetName, useCount);

  int _score(String name, int useCount) {
    final target = name.trim().toLowerCase();
    if (_terms.isEmpty || target.isEmpty) return 0;
    var base = 100;
    for (final term in _terms) {
      base = math.min(base, term.score(target));
      if (base == 0) return 0;
    }
    if (_terms.length > 1) {
      // Prefer an intact phrase when all the requested words are present.
      base = math.max(base, _literalScore(target, _phrase));
      base = math.max(base, _literalScore(target, _phrase.replaceAll(' ', '')));
    }
    return base +
        (useCount * 2).clamp(0, 15) +
        (6 - target.runes.length).clamp(0, 5);
  }

  /// A history entry can match several names. Keep its best score once and
  /// preserve the caller's existing order (e.g. recency) for ties.
  List<T> rank<T>(
    List<T> rows, {
    required Iterable<String> Function(T) namesOf,
    int Function(T)? useCountOf,
  }) {
    final hits = <({int index, int score})>[];
    for (final (index, row) in rows.indexed) {
      final count = useCountOf?.call(row) ?? 0;
      var best = 0;
      for (final name in namesOf(row)) {
        best = math.max(best, _score(name, count));
      }
      if (best > 0) hits.add((index: index, score: best));
    }
    hits.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      return byScore == 0 ? a.index.compareTo(b.index) : byScore;
    });
    return [for (final hit in hits) rows[hit.index]];
  }
}

int _literalScore(String target, String word) {
  if (target == word) return 100;
  if (target.startsWith(word)) return 85;
  return target.contains(word) ? 75 : 0;
}

class _Term {
  static final _han = RegExp(r'\p{Script=Han}', unicode: true);
  static const _noise = {'的', '个', '份', '克'};

  final String word;
  final Set<String> aliases;
  final Set<String> han;

  _Term(this.word)
    : aliases = {
        for (final group in FoodSearchService._groups)
          if (group.any(word.contains)) ...group,
      },
      han = _han.allMatches(word).map((m) => m[0]!).toSet().difference(_noise);

  int score(String target) {
    final literal = _literalScore(target, word);
    if (literal >= 85) return literal;
    if (aliases.contains(target)) return 80;
    if (literal > 0) return literal;
    if (aliases.any(target.contains)) return 70;

    if (_isSubsequenceOf(target)) return 55;
    if (word.runes.length < 2 || han.isEmpty) return 0;
    final shared = han.where(target.contains).length;
    if (shared * 2 < han.length) return 0;
    return shared == 1 ? 25 : 30;
  }

  bool _isSubsequenceOf(String target) {
    var offset = 0;
    for (final rune in word.runes) {
      final char = String.fromCharCode(rune);
      final position = target.indexOf(char, offset);
      if (position < 0) return false;
      offset = position + char.length;
    }
    return true;
  }
}
